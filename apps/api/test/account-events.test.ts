import { afterEach, describe, expect, it } from "vitest";
import type { Server } from "node:http";
import { createServer } from "../src/server";
import { InMemoryFitnessStore } from "../src/db";
import { HttpError } from "../src/health-cloud";
import { tokenHash } from "../src/auth";
import { parseAccountEvents } from "../src/account-events";
const servers:Server[]=[];
afterEach(async()=>{await Promise.all(servers.splice(0).map(s=>new Promise<void>(r=>s.close(()=>r()))));});
const id="12345678-1234-1234-1234-123456789ABC";
const plan=(updatedAt=new Date().toISOString(),deleted=false)=>({id,kind:"plan",updatedAt,deleted,data:deleted?{}:{activity:"running",startDate:new Date().toISOString(),durationMinutes:45,muscles:["Core"],state:"confirmed"}});
async function fixture(){
 const store=new InMemoryFitnessStore();
 const app=createServer({port:0,corsOrigin:""},store,async token=>{
  if(["a","b"].includes(token))return {ownerId:token,kind:"google"};
  const principal=await store.authenticateDevice(tokenHash(token));if(!principal)throw new HttpError(401,"Invalid token");return principal;
 });
 const server=app.listen(0);servers.push(server);await new Promise<void>(r=>server.once("listening",r));
 const address=server.address();if(!address||typeof address==="string")throw Error("No address");
 const request=(token?:string,events?:unknown)=>fetch(`http://127.0.0.1:${address.port}/api/account/events`,{method:events?"POST":"GET",headers:{...(token?{Authorization:`Bearer ${token}`}:{ }),"Content-Type":"application/json"},body:events?JSON.stringify({events}):undefined});
 return {store,request};
}
describe("account event sync",()=>{
 it("shares events between the web and paired devices, isolates owners, and retains tombstones against stale offline edits",async()=>{
  const {store,request}=await fixture();
  expect((await request()).status).toBe(401);
  const {code}=await store.createPairing("a"),device=await store.redeemPairing(code,"ipad","iPad");
  const old=plan(new Date(Date.now()-60000).toISOString());
  expect((await request("a",[old])).status).toBe(200);
  expect((await (await request(device.deviceToken)).json()).events).toHaveLength(1);
  expect((await (await request("b")).json()).events).toEqual([]);
  const deleted=plan(new Date(Date.now()-10000).toISOString(),true);
  await request(device.deviceToken,[deleted]);await request("a",[old]);
  expect((await (await request("a")).json()).events[0].deleted).toBe(true);
  await store.deleteHealthData("a");
  expect((await (await request("a")).json()).events).toEqual([]);
  expect((await request(device.deviceToken)).status).toBe(401);
 });
 it("requires review consent separately and rejects malformed/future edits",async()=>{
  const {store,request}=await fixture();
  const review={...plan(),kind:"review",data:{muscles:["Core"],notes:"Review",quickReview:{feltEffort:7}}};
  expect((await request("a",[review])).status).toBe(403);
  await store.setConsent("a",{version:"health-sync-v1",workoutReviews:true,detailedSamples:false});
  expect((await request("a",[review])).status).toBe(200);
  await store.revokeConsent("a");expect((await request("a",[review])).status).toBe(403);
  for(const event of [{...plan(),id:"-".repeat(36)},{...plan(),updatedAt:"2099-01-01T00:00:00Z"},{...plan(),data:{...plan().data,durationMinutes:-1}},{...review,data:{muscles:[],notes:"x",quickReview:{feltEffort:11}}}])expect(()=>parseAccountEvents({events:[event]})).toThrow();
 });
});
