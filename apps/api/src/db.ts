import pg from "pg";
import { randomBytes, randomInt } from "node:crypto";
import { type AccountEvent, type HealthConsent, type HealthDashboard, type HealthRecord, type HealthRecordKind, type HealthSyncBatch } from "@robur/core";
import { type Principal, tokenHash } from "./auth.js";
import { containsDetailedSamples, containsWorkoutReviews, HttpError } from "./health-cloud.js";

import { eventWins } from "./account-events.js";
import { verifiedAddress, type BriefingSettings } from "./briefing.js";
const { Pool } = pg;
interface Pairing { code: string; expiresAt: string }
interface PairedDevice { deviceToken: string; expiresAt: string; userId: string }
export interface AccountProfile { displayName:string; timeZone:string }
export interface AccountSession { id:string; deviceName:string; createdAt:string; expiresAt:string; sourceDeviceId:string }
export interface FitnessStore {
  trustedEmail(owner:string,email:unknown,verified:unknown):Promise<void>;
  briefing(owner:string,enabled?:boolean):Promise<BriefingSettings>;
  unsubscribeBriefing(tokenHash:string):Promise<void>;
  saveFlow(id:string,payload:Record<string,unknown>,ttlSeconds:number):Promise<void>;
  takeFlow(id:string):Promise<Record<string,unknown>|null>;
  oidcSession(subject:string,sid:string,sourceId:string,deviceName:string,linkOwner?:string):Promise<PairedDevice>;
  revokeOidcSession(sid:string):Promise<void>;
  profile(owner:string,value?:AccountProfile):Promise<AccountProfile>;
  sessions(owner:string):Promise<AccountSession[]>;
  revokeSessions(owner:string,id?:string):Promise<void>;
  identities(owner:string):Promise<string[]>;
  appleChallenge(): Promise<{nonce:string}>;
  appleSession(subject:string,nonceHash:string,sourceId:string,deviceName:string,linkOwner?:string):Promise<PairedDevice>;
  accountEvents(owner: string, events?: AccountEvent[]): Promise<AccountEvent[]>;
  ping(): Promise<void>;
  authenticateDevice(hash: string): Promise<Principal | null>;
  revokeDevice(owner: string, hash: string): Promise<void>;
  createPairing(owner: string): Promise<Pairing>;
  redeemPairing(code: string, sourceDeviceId: string, deviceName: string): Promise<PairedDevice>;
  getConsent(owner: string): Promise<HealthConsent | null>;
  setConsent(owner: string, value: Omit<HealthConsent, "grantedAt">): Promise<HealthConsent>;
  revokeConsent(owner: string): Promise<void>;
  deleteHealthData(owner: string): Promise<void>;
  saveBatch(owner: string, batch: HealthSyncBatch): Promise<void>;
  dashboard(owner: string, since: string): Promise<HealthDashboard>;
}
const pairCode = () => Array.from({ length: 10 }, () => "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"[randomInt(32)]).join("");
const tenMinutes = () => new Date(Date.now() + 10 * 60_000).toISOString();
const deviceExpiry = () => new Date(Date.now() + 90 * 86_400_000).toISOString();
function assertConsent(consent: HealthConsent | null, batch: HealthSyncBatch) {
  if (!consent) throw new HttpError(403, "Health sync consent is required. Review the sync settings on your device.");
  if (!consent.detailedSamples && containsDetailedSamples(batch)) throw new HttpError(403, "Detailed Health samples require separate consent.");
  if (!consent.workoutReviews && containsWorkoutReviews(batch)) throw new HttpError(403, "Workout notes and muscle tags require separate consent.");
}
function compactRecord(record: HealthRecord): HealthRecord {
  const { heartRateSamples: _hr, rawSamples: _raw, samples: _samples, ...data } = record.data;
  return { ...record, data };
}

/** Explicit local/test adapter; production startup rejects a missing database URL. */
export class InMemoryFitnessStore implements FitnessStore {
  private readonly briefings=new Map<string,{email:string|null;verified:boolean;enabled:boolean}>();
  async trustedEmail(owner:string,email:unknown,verified:unknown) {
    const address=verifiedAddress(email,verified),prior=this.briefings.get(owner);
    this.briefings.set(owner,{email:address,verified:!!address,enabled:!!address&&prior?.email===address&&prior.enabled});
  }
  async briefing(owner:string,enabled?:boolean):Promise<BriefingSettings> {
    const value=this.briefings.get(owner)??{email:null,verified:false,enabled:false};
    if(enabled!==undefined) { if(enabled&&!value.verified)throw new HttpError(409,"Sign in with a verified Robur account email before enabling briefings.");value.enabled=enabled;this.briefings.set(owner,value); }
    return {...value,timeZone:(await this.profile(owner)).timeZone};
  }
  async unsubscribeBriefing(_tokenHash:string) {} // Real unsubscribe tokens exist only in PostgreSQL delivery jobs.
  private readonly flows = new Map<string,{payload:Record<string,unknown>;expires:number}>();
  private readonly profiles = new Map<string,AccountProfile>();
  private readonly oidcIdentities = new Map<string,string>();
  async saveFlow(id:string,payload:Record<string,unknown>,ttlSeconds:number) {
    for(const [key,value] of this.flows)if(value.expires<Date.now())this.flows.delete(key);
    this.flows.set(tokenHash(id),{payload:structuredClone(payload),expires:Date.now()+ttlSeconds*1000});
  }
  async takeFlow(id:string) { const key=tokenHash(id),flow=this.flows.get(key);this.flows.delete(key);return flow&&flow.expires>Date.now()?flow.payload:null; }
  async oidcSession(subject:string,sid:string,sourceId:string,deviceName:string,linkOwner?:string) {
    const prior=this.oidcIdentities.get(subject);if(prior&&linkOwner&&prior!==linkOwner)throw new HttpError(409,"This identity is linked to another Robur account.");
    const owner=prior??linkOwner??`oidc:${tokenHash(subject)}`;this.oidcIdentities.set(subject,owner);
    const deviceToken=`rbr_${randomBytes(32).toString("base64url")}`,expiresAt=new Date(Date.now()+30*86400000).toISOString();
    this.devices.set(tokenHash(deviceToken),{ownerId:owner,kind:sourceId==="oidc-web"?"oidc":"device",sourceDeviceId:sourceId,expiresAt,deviceName,createdAt:new Date().toISOString(),oidcSessionId:sid});
    return {deviceToken,expiresAt,userId:owner};
  }
  async revokeOidcSession(sid:string){for(const [id,value] of this.devices)if(value.oidcSessionId===sid)this.devices.delete(id);for(const[id,flow]of this.flows)if(flow.payload.sid===sid)this.flows.delete(id);}
  async profile(owner:string,value?:AccountProfile) { if(value)this.profiles.set(owner,structuredClone(value));return this.profiles.get(owner)??{displayName:"",timeZone:"UTC"}; }
  async sessions(owner:string){return [...this.devices].filter(([,v])=>v.ownerId===owner&&Date.parse(v.expiresAt)>Date.now()).map(([id,v])=>({id,deviceName:v.deviceName??"Robur device",createdAt:v.createdAt??"",expiresAt:v.expiresAt,sourceDeviceId:v.sourceDeviceId??""}));}
  async revokeSessions(owner:string,id?:string){
    for(const[key,v]of this.devices)if(v.ownerId===owner&&(!id||id===key))this.devices.delete(key);
    if(!id)for(const[key,flow]of this.flows)if(flow.payload.linkOwner===owner||this.oidcIdentities.get(String(flow.payload.subject))===owner)this.flows.delete(key);
  }
  async identities(owner:string){return [...(owner.startsWith("google:")?["Google"]:[]),...([...this.appleIdentities.values()].includes(owner)?["Apple"]:[]),...([...this.oidcIdentities.values()].includes(owner)?["Robur account"]:[])];}
  private readonly appleIdentities = new Map<string,string>();
  private readonly challenges = new Map<string,number>();
  async appleChallenge() {
    for(const [key,expires] of this.challenges) if(expires<Date.now())this.challenges.delete(key);
    const nonce=randomBytes(32).toString("base64url");this.challenges.set(tokenHash(nonce),Date.now()+600000);return {nonce};
  }
  async appleSession(subject:string,nonceHash:string,sourceId:string,_deviceName:string,linkOwner?:string) {
    const expiry=this.challenges.get(nonceHash);if(!expiry||expiry<Date.now())throw new HttpError(401,"Apple sign-in challenge expired or already used.");
    const existing=this.appleIdentities.get(subject);
    if(existing&&linkOwner&&existing!==linkOwner)throw new HttpError(409,"This Apple ID is already linked to a different Robur account.");
    this.challenges.delete(nonceHash);
    const owner=existing??linkOwner??`apple:${subject}`;this.appleIdentities.set(subject,owner);
    const deviceToken=`rbr_${randomBytes(32).toString("base64url")}`,expiresAt=deviceExpiry();
    this.devices.set(tokenHash(deviceToken),{ownerId:owner,kind:sourceId==="apple-web"?"apple":"device",sourceDeviceId:sourceId,expiresAt,deviceName:_deviceName,createdAt:new Date().toISOString()});
    return {deviceToken,expiresAt,userId:owner};
  }
  private readonly events = new Map<string, Map<string, AccountEvent>>();
  async accountEvents(owner: string, incoming: AccountEvent[] = []) {
    const events = this.events.get(owner) ?? new Map<string, AccountEvent>();
    for (const event of incoming) { const key = `${event.kind}:${event.id}`; if(eventWins(event,events.get(key))) events.set(key,structuredClone(event)); }
    this.events.set(owner,events); return [...events.values()];
  }
  private readonly consents = new Map<string, HealthConsent>();
  private readonly data = new Map<string, Map<string, { record: HealthRecord; capturedAt: string }>>();
  private readonly pairings = new Map<string, { owner: string; expiresAt: string }>();
  private readonly devices = new Map<string, Principal & { expiresAt: string; deviceName?:string; createdAt?:string; oidcSessionId?:string }>();
  private readonly lastSync = new Map<string, string>();
  async ping() {}
  async authenticateDevice(hash: string) {
    const device = this.devices.get(hash);
    return device && device.expiresAt > new Date().toISOString() ? device : null;
  }
  async createPairing(owner: string) {
    const code = pairCode(), expiresAt = tenMinutes();
    this.pairings.set(tokenHash(code), { owner, expiresAt });
    return { code, expiresAt };
  }
  async revokeDevice(owner: string, hash: string) {
    if (this.devices.get(hash)?.ownerId === owner) this.devices.delete(hash);
  }
  async redeemPairing(code: string, sourceDeviceId: string, _deviceName: string) {
    const hash = tokenHash(code), pairing = this.pairings.get(hash);
    if (!pairing || pairing.expiresAt <= new Date().toISOString()) throw new HttpError(400, "Pairing code is invalid, expired or already used.");
    this.pairings.delete(hash);
    const deviceToken = `rbr_${randomBytes(32).toString("base64url")}`, expiresAt = deviceExpiry();
    this.devices.set(tokenHash(deviceToken), { ownerId: pairing.owner, kind: "device", sourceDeviceId, expiresAt, deviceName:_deviceName, createdAt:new Date().toISOString() });
    return { deviceToken, expiresAt, userId: pairing.owner };
  }
  async getConsent(owner: string) { return this.consents.get(owner) ?? null; }
  async setConsent(owner: string, value: Omit<HealthConsent, "grantedAt">) {
    const consent = { ...value, grantedAt: new Date().toISOString() };
    this.consents.set(owner, consent); return consent;
  }
  async revokeConsent(owner: string) { this.consents.delete(owner); }
  async deleteHealthData(owner: string) {
    await this.revokeSessions(owner);
    for(const [key,value] of this.appleIdentities)if(value===owner)this.appleIdentities.delete(key);
    for(const [key,value] of this.oidcIdentities)if(value===owner)this.oidcIdentities.delete(key);
    this.briefings.delete(owner); this.profiles.delete(owner); this.events.delete(owner); this.consents.delete(owner); this.data.delete(owner); this.lastSync.delete(owner);
    for (const [key, device] of this.devices) if (device.ownerId === owner) this.devices.delete(key);
    for (const [key, pairing] of this.pairings) if (pairing.owner === owner) this.pairings.delete(key);
  }
  async saveBatch(owner: string, batch: HealthSyncBatch) {
    assertConsent(this.consents.get(owner) ?? null, batch);
    const data = this.data.get(owner) ?? new Map<string, { record: HealthRecord; capturedAt: string }>();
    for (const record of batch.records) {
      const key = `${record.kind}:${record.id}`, prior = data.get(key);
      if (!prior || prior.capturedAt <= batch.capturedAt) {
        // A second device may only share some Health categories. Missing/null
        // daily fields mean unavailable here; explicit record deletion erases data.
        const summary = record.kind === "daily" && prior ? { ...record, data: {
          ...prior.record.data, ...Object.fromEntries(Object.entries(record.data).filter(([, value]) => value !== null))
        } } : record;
        data.set(key, { record: structuredClone(summary), capturedAt: batch.capturedAt });
      }
    }
    for (const deleted of batch.deleted ?? []) {
      const key = `${deleted.kind}:${deleted.id}`, prior = data.get(key);
      if (!prior || prior.capturedAt <= batch.capturedAt) data.delete(key);
    }
    this.data.set(owner, data); this.lastSync.set(owner, new Date().toISOString());
  }
  async dashboard(owner: string, since: string): Promise<HealthDashboard> {
    const all = [...(this.data.get(owner)?.values() ?? [])].map(item => item.record);
    const counts: HealthDashboard["counts"] = {};
    for (const record of all) counts[record.kind] = (counts[record.kind] ?? 0) + 1;
    const visible = all.filter(record => record.observedAt >= since && !["quantity", "sleep", "fitness"].includes(record.kind))
      .sort((a, b) => a.observedAt.localeCompare(b.observedAt) || a.id.localeCompare(b.id));
    return { records: visible.slice(-10000).map(compactRecord), counts, consent: await this.getConsent(owner),
      lastSyncedAt: this.lastSync.get(owner) ?? null, truncated: visible.length > 10000 };
  }
}

export class PostgresFitnessStore implements FitnessStore {
  private readonly pool: pg.Pool;
  constructor(databaseUrl: string) {
    this.pool = new Pool({ connectionString: databaseUrl, max: 4, idleTimeoutMillis: 30000,
      connectionTimeoutMillis: 10000, statement_timeout: 20000 });
  }
  async trustedEmail(owner:string,email:unknown,verified:unknown) {
    const address=verifiedAddress(email,verified);
    await this.pool.query(`insert into account_briefing(owner_id,email,verified) values($1,$2,$3)
      on conflict(owner_id) do update set email=$2,verified=$3,enabled=account_briefing.enabled and account_briefing.email is not distinct from $2 and $3`,[owner,address,!!address]);
  }
  async briefing(owner:string,enabled?:boolean):Promise<BriefingSettings> {
    if(enabled!==undefined) {
      const updated=await this.pool.query("update account_briefing set enabled=$2 where owner_id=$1 and (not $2 or verified) returning owner_id",[owner,enabled]);
      if(enabled&&!updated.rowCount)throw new HttpError(409,"Sign in with a verified Robur account email before enabling briefings.");
    }
    const result=await this.pool.query<{email:string|null;verified:boolean;enabled:boolean}>("select email,verified,enabled from account_briefing where owner_id=$1",[owner]);
    return {...(result.rows[0]??{email:null,verified:false,enabled:false}),timeZone:(await this.profile(owner)).timeZone};
  }
  async unsubscribeBriefing(hash:string) {
    await this.pool.query("update account_briefing set enabled=false where owner_id in (select owner_id from briefing_unsubscribe where token_hash=$1)",[hash]);
  }
  async saveFlow(id:string,payload:Record<string,unknown>,ttlSeconds:number) {
    await this.pool.query("delete from auth_flow where expires_at<now()");
    await this.pool.query("insert into auth_flow(id_hash,payload,expires_at) values($1,$2,now()+$3*interval '1 second')",[tokenHash(id),payload,ttlSeconds]);
  }
  async takeFlow(id:string) {
    const result=await this.pool.query<{payload:Record<string,unknown>}>("delete from auth_flow where id_hash=$1 and expires_at>now() returning payload",[tokenHash(id)]);return result.rows[0]?.payload??null;
  }
  async oidcSession(subject:string,sid:string,sourceId:string,deviceName:string,linkOwner?:string) {
    const client=await this.pool.connect();
    try {
      await client.query("begin");
      await client.query("select pg_advisory_xact_lock(hashtextextended($1,0))",[`oidc:${subject}`]);
      const identity=await client.query<{owner_id:string}>("select owner_id from account_identity where provider='oidc' and subject=$1",[subject]);
      const prior=identity.rows[0]?.owner_id;
      if(prior&&linkOwner&&prior!==linkOwner)throw new HttpError(409,"This identity is linked to another Robur account.");
      const owner=prior??linkOwner??`oidc:${tokenHash(subject)}`;
      await client.query("insert into health_account(owner_id) values($1) on conflict do nothing",[owner]);
      await client.query("insert into account_identity(provider,subject,owner_id) values('oidc',$1,$2) on conflict do nothing",[subject,owner]);
      const deviceToken=`rbr_${randomBytes(32).toString("base64url")}`,expiresAt=new Date(Date.now()+30*86400000).toISOString();
      await client.query("insert into health_sync_device(token_hash,owner_id,source_device_id,device_name,expires_at,oidc_session_id) values($1,$2,$3,$4,$5,$6)",[tokenHash(deviceToken),owner,sourceId,deviceName,expiresAt,sid]);
      await client.query("commit");return {deviceToken,expiresAt,userId:owner};
    } catch(error) {await client.query("rollback");throw error;}finally{client.release();}
  }
  async revokeOidcSession(sid:string){await this.pool.query("delete from health_sync_device where oidc_session_id=$1",[sid]);await this.pool.query("delete from auth_flow where payload->>'sid'=$1",[sid]);}
  async profile(owner:string,value?:AccountProfile) {
    if(value){
      await this.pool.query("insert into health_account(owner_id) values($1) on conflict do nothing",[owner]);
      await this.pool.query("insert into account_profile(owner_id,display_name,time_zone) values($1,$2,$3) on conflict(owner_id) do update set display_name=$2,time_zone=$3",[owner,value.displayName,value.timeZone]);
    }
    const result=await this.pool.query<{display_name:string;time_zone:string}>("select display_name,time_zone from account_profile where owner_id=$1",[owner]);
    return {displayName:result.rows[0]?.display_name??"",timeZone:result.rows[0]?.time_zone??"UTC"};
  }
  async sessions(owner:string) {
    const result=await this.pool.query<{token_hash:string;device_name:string;source_device_id:string;created_at:Date;expires_at:Date}>("select token_hash,device_name,source_device_id,created_at,expires_at from health_sync_device where owner_id=$1 and expires_at>now() order by created_at desc",[owner]);
    return result.rows.map(r=>({id:r.token_hash,deviceName:r.device_name,sourceDeviceId:r.source_device_id,createdAt:r.created_at.toISOString(),expiresAt:r.expires_at.toISOString()}));
  }
  async revokeSessions(owner:string,id?:string){
    await this.pool.query("delete from health_sync_device where owner_id=$1 and ($2::text is null or token_hash=$2)",[owner,id??null]);
    if(!id)await this.pool.query("delete from auth_flow where payload->>'linkOwner'=$1 or payload->>'subject' in (select subject from account_identity where owner_id=$1 and provider='oidc')",[owner]);
  }
  async identities(owner:string) {
    const result=await this.pool.query<{provider:string}>("select distinct provider from account_identity where owner_id=$1",[owner]);
    return [...(owner.startsWith("google:")?["Google"]:[]),...result.rows.map(r=>r.provider==="apple"?"Apple":"Robur account")];
  }
  async appleChallenge() {
    const nonce=randomBytes(32).toString("base64url");
    await this.pool.query("delete from auth_challenge where expires_at < now()");
    await this.pool.query("insert into auth_challenge(nonce_hash,expires_at) values($1,now()+interval '10 minutes')",[tokenHash(nonce)]);
    return {nonce};
  }
  async appleSession(subject:string,nonceHash:string,sourceId:string,deviceName:string,linkOwner?:string) {
    const client=await this.pool.connect();
    try {
      await client.query("begin");
      const challenge=await client.query("delete from auth_challenge where nonce_hash=$1 and expires_at>now() returning nonce_hash",[nonceHash]);
      if(!challenge.rows.length)throw new HttpError(401,"Apple sign-in challenge expired or already used.");
      // Serialize first sign-in/linking for one Apple subject, across all instances.
      await client.query("select pg_advisory_xact_lock(hashtextextended($1,0))",[`apple:${subject}`]);
      const identity=await client.query<{owner_id:string}>("select owner_id from account_identity where provider='apple' and subject=$1",[subject]);
      const prior=identity.rows[0]?.owner_id;
      if(prior&&linkOwner&&prior!==linkOwner)throw new HttpError(409,"This Apple ID is already linked to a different Robur account.");
      const owner=prior??linkOwner??`apple:${subject}`;
      await client.query("insert into health_account(owner_id) values($1) on conflict do nothing",[owner]);
      await client.query("insert into account_identity(provider,subject,owner_id) values('apple',$1,$2) on conflict do nothing",[subject,owner]);
      const deviceToken=`rbr_${randomBytes(32).toString("base64url")}`,expiresAt=deviceExpiry();
      await client.query("insert into health_sync_device(token_hash,owner_id,source_device_id,device_name,expires_at) values($1,$2,$3,$4,$5)",[tokenHash(deviceToken),owner,sourceId,deviceName,expiresAt]);
      await client.query("commit");return {deviceToken,expiresAt,userId:owner};
    } catch(error) { await client.query("rollback");throw error; } finally { client.release(); }
  }
  async accountEvents(owner: string, incoming: AccountEvent[] = []) {
    const client = await this.pool.connect();
    try {
      await client.query("begin");
      await client.query("insert into health_account(owner_id) values($1) on conflict do nothing",[owner]);
      // Serialize account edits and account deletion with the same row lock as Health ingestion.
      await client.query("select owner_id from health_account where owner_id=$1 for update",[owner]);
      for(const event of incoming) await client.query(`insert into account_event(owner_id,event_kind,event_id,edited_at,deleted,payload)
        values($1,$2,$3,$4,$5,$6) on conflict(owner_id,event_kind,event_id) do update set
        edited_at=excluded.edited_at,deleted=excluded.deleted,payload=excluded.payload
        where excluded.edited_at > account_event.edited_at or
        (excluded.edited_at = account_event.edited_at and (excluded.deleted::text,excluded.payload::text) > (account_event.deleted::text,account_event.payload::text))`,
        [owner,event.kind,event.id,event.updatedAt,event.deleted,event.data]);
      const result=await client.query<{event_kind:AccountEvent["kind"];event_id:string;edited_at:Date;deleted:boolean;payload:AccountEvent["data"]}>(
        "select event_kind,event_id,edited_at,deleted,payload from account_event where owner_id=$1 order by event_kind,event_id limit 10001",[owner]);
      if(result.rows.length>10000) throw new HttpError(409,"Account event limit reached. Contact support before syncing more events.");
      await client.query("commit");
      return result.rows.map(r=>({id:r.event_id,kind:r.event_kind,updatedAt:r.edited_at.toISOString(),deleted:r.deleted,data:r.payload}));
    } catch(error) { await client.query("rollback"); throw error; } finally { client.release(); }
  }
  async ping() { await this.pool.query("select 1"); }
  async close() { await this.pool.end(); }
  async authenticateDevice(hash: string): Promise<Principal | null> {
    const result = await this.pool.query<{ owner_id: string; source_device_id: string }>(
      "select owner_id, source_device_id from health_sync_device where token_hash = $1 and expires_at > now()", [hash]);
    const row = result.rows[0];
    return row ? { ownerId: row.owner_id, sourceDeviceId: row.source_device_id, kind: row.source_device_id === "apple-web" ? "apple" : row.source_device_id === "oidc-web" ? "oidc" : "device" } : null;
  }
  async createPairing(owner: string): Promise<Pairing> {
    await this.pool.query("insert into health_account (owner_id) values ($1) on conflict do nothing", [owner]);
    const code = pairCode(), expiresAt = tenMinutes();
    await this.pool.query("delete from health_pairing where expires_at < now()");
    await this.pool.query("insert into health_pairing(code_hash,owner_id,expires_at) values($1,$2,$3)", [tokenHash(code), owner, expiresAt]);
    return { code, expiresAt };
  }
  async revokeDevice(owner: string, hash: string) {
    await this.pool.query("delete from health_sync_device where owner_id=$1 and token_hash=$2", [owner, hash]);
  }
  async redeemPairing(code: string, sourceDeviceId: string, deviceName: string): Promise<PairedDevice> {
    const client = await this.pool.connect();
    try {
      await client.query("begin");
      const result = await client.query<{ owner_id: string }>("delete from health_pairing where code_hash=$1 and expires_at > now() returning owner_id", [tokenHash(code)]);
      const owner = result.rows[0]?.owner_id;
      if (!owner) throw new HttpError(400, "Pairing code is invalid, expired or already used.");
      const deviceToken = `rbr_${randomBytes(32).toString("base64url")}`, expiresAt = deviceExpiry();
      await client.query("insert into health_sync_device(token_hash,owner_id,source_device_id,device_name,expires_at) values($1,$2,$3,$4,$5)",
        [tokenHash(deviceToken), owner, sourceDeviceId, deviceName, expiresAt]);
      await client.query("commit");
      return { deviceToken, expiresAt, userId: owner };
    } catch (error) { await client.query("rollback"); throw error; } finally { client.release(); }
  }
  async getConsent(owner: string): Promise<HealthConsent | null> {
    const result = await this.pool.query<{ consent_version: string | null; detailed_samples: boolean; workout_reviews: boolean; consent_granted_at: Date | null }>(
      "select consent_version,detailed_samples,workout_reviews,consent_granted_at from health_account where owner_id=$1", [owner]);
    const row = result.rows[0];
    return row?.consent_version && row.consent_granted_at ? { version: row.consent_version, detailedSamples: row.detailed_samples, workoutReviews: row.workout_reviews, grantedAt: row.consent_granted_at.toISOString() } : null;
  }
  async setConsent(owner: string, value: Omit<HealthConsent, "grantedAt">): Promise<HealthConsent> {
    const result = await this.pool.query<{ consent_granted_at: Date }>(
      `insert into health_account(owner_id,consent_version,detailed_samples,workout_reviews,consent_granted_at) values($1,$2,$3,$4,now())
       on conflict(owner_id) do update set consent_version=$2,detailed_samples=$3,workout_reviews=$4,consent_granted_at=now() returning consent_granted_at`,
      [owner, value.version, value.detailedSamples, value.workoutReviews]);
    return { ...value, grantedAt: result.rows[0].consent_granted_at.toISOString() };
  }
  async revokeConsent(owner: string) {
    await this.pool.query("update health_account set consent_version=null,detailed_samples=false,workout_reviews=false,consent_granted_at=null where owner_id=$1", [owner]);
  }
  async deleteHealthData(owner: string) {
    // Revoke pending account-link/native handoffs as well as persisted sessions.
    await this.revokeSessions(owner);
    // Foreign-key cascades erase records, profile, identities and unused pairings.
    await this.pool.query("delete from health_account where owner_id=$1", [owner]);
  }
  async saveBatch(owner: string, batch: HealthSyncBatch) {
    const client = await this.pool.connect();
    try {
      await client.query("begin");
      const result = await client.query<{ consent_version: string | null; detailed_samples: boolean; workout_reviews: boolean; consent_granted_at: Date | null }>(
        "select consent_version,detailed_samples,workout_reviews,consent_granted_at from health_account where owner_id=$1 for update", [owner]);
      const row = result.rows[0];
      assertConsent(row?.consent_version && row.consent_granted_at ? { version: row.consent_version, detailedSamples: row.detailed_samples, workoutReviews: row.workout_reviews, grantedAt: row.consent_granted_at.toISOString() } : null, batch);
      for (const record of batch.records) {
        await client.query(`insert into health_record(owner_id,record_kind,record_id,observed_at,source_device_id,captured_at,payload)
          values($1,$2,$3,$4,$5,$6,$7) on conflict(owner_id,record_kind,record_id) do update set
          observed_at=excluded.observed_at,source_device_id=excluded.source_device_id,captured_at=excluded.captured_at,
          payload=case when excluded.record_kind='daily' then health_record.payload ||
            coalesce((select jsonb_object_agg(key,value) from jsonb_each(excluded.payload) where value <> 'null'::jsonb),'{}'::jsonb)
            else excluded.payload end,updated_at=now()
          where excluded.captured_at >= health_record.captured_at`,
        [owner, record.kind, record.id, record.observedAt, batch.sourceDeviceId, batch.capturedAt, record.data]);
      }
      for (const record of batch.deleted ?? []) await client.query(
        "delete from health_record where owner_id=$1 and record_kind=$2 and record_id=$3 and captured_at <= $4", [owner, record.kind, record.id, batch.capturedAt]);
      await client.query("update health_account set last_synced_at=now() where owner_id=$1", [owner]);
      await client.query("commit");
    } catch (error) { await client.query("rollback"); throw error; } finally { client.release(); }
  }
  async dashboard(owner: string, since: string): Promise<HealthDashboard> {
    const [records, counts, account, consent] = await Promise.all([
      this.pool.query<{ record_kind: HealthRecordKind; record_id: string; observed_at: Date; payload: HealthRecord["data"] }>(
        `select record_kind,record_id,observed_at,payload - 'heartRateSamples' - 'rawSamples' - 'samples' as payload from health_record
         where owner_id=$1 and observed_at >= $2 and record_kind not in ('quantity','sleep','fitness') order by observed_at desc,record_id limit 10001`, [owner, since]),
      this.pool.query<{ record_kind: HealthRecordKind; count: string }>("select record_kind,count(*) from health_record where owner_id=$1 group by record_kind", [owner]),
      this.pool.query<{ last_synced_at: Date | null }>("select last_synced_at from health_account where owner_id=$1", [owner]), this.getConsent(owner)
    ]);
    return { records: records.rows.slice(0,10000).map(row => ({ kind: row.record_kind, id: row.record_id, observedAt: row.observed_at.toISOString(), data: row.payload })).reverse(),
      counts: Object.fromEntries(counts.rows.map(row => [row.record_kind, Number(row.count)])), lastSyncedAt: account.rows[0]?.last_synced_at?.toISOString() ?? null,
      consent, truncated: records.rows.length > 10000 };
  }
}
export function createFitnessStore(databaseUrl?: string): FitnessStore {
  if (!databaseUrl && process.env.NODE_ENV === "production") throw new Error("DATABASE_URL is required in production; in-memory health storage is disabled.");
  return databaseUrl ? new PostgresFitnessStore(databaseUrl) : new InMemoryFitnessStore();
}
