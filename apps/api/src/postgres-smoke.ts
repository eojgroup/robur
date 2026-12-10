import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import pg from "pg";
import { PostgresFitnessStore } from "./db.js";
import { tokenHash } from "./auth.js";
import { HttpError } from "./health-cloud.js";
import type { HealthSyncBatch } from "@robur/core";

// Run explicitly in an isolated job, with the runtime role. Uses synthetic data
// only, never reads another account's records, and deletes its fixtures on exit.
const url = process.env.DATABASE_URL;
if (!url) throw new Error("DATABASE_URL is required.");
const pool = new pg.Pool({ connectionString: url, max: 1 });
const store = new PostgresFitnessStore(url);
const owner = `deployment-smoke:${randomUUID()}`, other = `deployment-smoke:${randomUUID()}`;
const capturedAt = new Date().toISOString();
const batch: HealthSyncBatch = { schemaVersion: 1, sourceDeviceId: "synthetic-smoke", capturedAt, records: [
  { kind: "daily", id: "day", observedAt: capturedAt, data: { steps: 9000 } },
  { kind: "score", id: "score", observedAt: capturedAt, data: { methodologyVersion: "synthetic-smoke", recovery: 70 } },
  { kind: "workout", id: "workout", observedAt: capturedAt, data: { minutes: 30, appleEffort: 5, heartRateSamples: [{ bpm: 120 }] } },
  { kind: "quantity", id: "quantity", observedAt: capturedAt, data: { value: 120 } },
  { kind: "fitness", id: "fitness", observedAt: capturedAt, data: { value: 45 } }
] };
try {
  const result = await pool.query<{ admin: boolean; createdb: boolean; createrole: boolean; ddl: boolean; dml: boolean }>(
    `select pg_has_role(current_user,'cloudsqlsuperuser','MEMBER') as admin,
     rolcreatedb as createdb, rolcreaterole as createrole,
     has_schema_privilege(current_user,'public','CREATE') as ddl,
     has_table_privilege(current_user,'health_record','INSERT,SELECT,UPDATE,DELETE') as dml
     from pg_roles where rolname=current_user`);
  assert.deepEqual(result.rows[0], { admin: false, createdb: false, createrole: false, ddl: false, dml: true });
  await store.ping();
  const { code } = await store.createPairing(owner);
  const device = await store.redeemPairing(code, batch.sourceDeviceId, "Synthetic smoke test");
  assert.equal((await store.authenticateDevice(tokenHash(device.deviceToken)))?.ownerId, owner);
  await assert.rejects(store.redeemPairing(code, "other", "Replay"), e => e instanceof HttpError && e.status === 400);
  await assert.rejects(store.saveBatch(owner, batch), e => e instanceof HttpError && e.status === 403);
  await store.setConsent(owner, { version: "health-sync-v1", detailedSamples: true, workoutReviews: false });
  await store.saveBatch(owner, batch); await store.saveBatch(owner, batch);
  await store.saveBatch(owner, { ...batch, capturedAt: new Date(Date.now() - 60_000).toISOString(), records: [{ ...batch.records[0], data: { steps: 1 } }] });
  const dashboard = await store.dashboard(owner, "1970-01-01T00:00:00Z");
  assert.equal(dashboard.counts.daily, 1); assert.equal(dashboard.counts.quantity, 1); assert.equal(dashboard.counts.fitness, 1);
  assert.equal(dashboard.records.length, 3);
  assert.equal(dashboard.records.find(r => r.kind === "daily")?.data.steps, 9000);
  // Match the runtime SQL path: a second device cannot erase categories it lacks.
  await store.saveBatch(owner, { ...batch, sourceDeviceId: "synthetic-second-device", capturedAt: new Date().toISOString(),
    records: [{ ...batch.records[0], data: { steps: null, exerciseMinutes: 30 } }] });
  assert.deepEqual((await store.dashboard(owner, "1970-01-01T00:00:00Z")).records.find(r => r.kind === "daily")?.data,
    { steps: 9000, exerciseMinutes: 30 });
  assert.equal(dashboard.records.find(r => r.kind === "workout")?.data.heartRateSamples, undefined);
  assert.deepEqual((await store.dashboard(other, "1970-01-01T00:00:00Z")).records, []);
  const event = {id:randomUUID().toUpperCase(),kind:"plan" as const,updatedAt:capturedAt,deleted:false,data:{activity:"running",startDate:capturedAt,durationMinutes:30,muscles:[],state:"confirmed"}};
  await store.accountEvents(owner,[event]);
  assert.equal((await store.accountEvents(owner)).length,1);
  assert.deepEqual(await store.accountEvents(other),[]);
  await store.accountEvents(owner,[{...event,deleted:true,data:{}}]);
  await store.accountEvents(owner,[{...event,updatedAt:new Date(Date.now()-60000).toISOString()}]);
  assert.equal((await store.accountEvents(owner))[0].deleted,true);
  const challenge=await store.appleChallenge();
  const appleSession=await store.appleSession(`synthetic-${owner}`,tokenHash(challenge.nonce),"apple-web","Synthetic Apple link",owner);
  assert.equal(appleSession.userId,owner);
  await store.saveFlow("synthetic-flow-"+owner,{kind:"test",linkOwner:owner},60);
  assert.equal((await store.takeFlow("synthetic-flow-"+owner))?.kind,"test");
  assert.equal(await store.takeFlow("synthetic-flow-"+owner),null);
  await store.profile(owner,{displayName:"Synthetic smoke",timeZone:"UTC"});
  assert.equal((await store.profile(owner)).displayName,"Synthetic smoke");
  assert.equal((await store.profile(other)).displayName,"");
  await store.trustedEmail(owner,"synthetic@example.invalid",true);
  assert.equal((await store.briefing(owner,true)).enabled,true);
  assert.equal((await store.briefing(other)).enabled,false);
  const claims=await Promise.all([1,2].map(()=>pool.query("insert into briefing_delivery(owner_id,local_day,status) values($1,current_date,'claimed') on conflict do nothing returning owner_id",[owner])));
  assert.equal(claims.reduce((sum,result)=>sum+(result.rowCount??0),0),1);
  await pool.query("insert into briefing_unsubscribe(token_hash,owner_id) values($1,$2)",[tokenHash("synthetic-unsubscribe-"+owner),owner]);
  await store.unsubscribeBriefing(tokenHash("synthetic-unsubscribe-"+owner));
  assert.equal((await store.briefing(owner)).enabled,false);
  const managed=await store.oidcSession("synthetic-oidc:"+owner,"synthetic-sid:"+owner,"oidc-web","Synthetic managed account",owner);
  assert.equal(managed.userId,owner);
  await store.revokeOidcSession("synthetic-sid:"+owner);
  assert.equal(await store.authenticateDevice(tokenHash(managed.deviceToken)),null);
  await store.revokeConsent(owner);
  await assert.rejects(store.saveBatch(owner, batch), e => e instanceof HttpError && e.status === 403);
  await store.deleteHealthData(owner);
  assert.equal(await store.authenticateDevice(tokenHash(device.deviceToken)), null);
  assert.equal(await store.getConsent(owner), null);
  assert.deepEqual((await store.dashboard(owner, "1970-01-01T00:00:00Z")).records, []);
  assert.deepEqual(await store.accountEvents(owner),[]);
  assert.equal((await store.briefing(owner)).email,null);
  assert.equal((await pool.query("select count(*)::int as count from briefing_delivery where owner_id=$1",[owner])).rows[0].count,0);
  assert.equal(await store.authenticateDevice(tokenHash(appleSession.deviceToken)),null);
  console.log("PostgreSQL smoke passed: account event persistence, tombstones, Apple linking, runtime privileges, pairing, consent, idempotency, owner isolation, compact analytics and cascading deletion.");
} finally {
  await store.deleteHealthData(owner);
  await store.deleteHealthData(other);
  await store.close(); await pool.end();
}
