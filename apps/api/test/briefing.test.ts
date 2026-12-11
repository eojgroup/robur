import { describe,expect,it } from "vitest";
import { briefingDue,localDay,makeBriefing,verifiedAddress } from "../src/briefing";
import { InMemoryFitnessStore } from "../src/db";
import { createServer } from "../src/server";
import type { HealthDashboard } from "@robur/core";

describe("daily briefing",()=>{
  it("follows local 08:00 across DST, half-hour and quarter-hour zones",()=>{
    expect(briefingDue(new Date("2026-03-29T06:00:00Z"),"Europe/Berlin")).toBe(true);
    expect(briefingDue(new Date("2026-10-25T07:00:00Z"),"Europe/Berlin")).toBe(true);
    expect(briefingDue(new Date("2026-12-10T02:15:00Z"),"Asia/Kathmandu")).toBe(true);
    expect(briefingDue(new Date("2026-12-10T02:30:00Z"),"Asia/Kolkata")).toBe(true);
    expect(briefingDue(new Date("2026-12-10T09:00:00Z"),"UTC")).toBe(false);
    expect(localDay(new Date("2026-12-10T23:30:00Z"),"Europe/Berlin")).toBe("2026-12-11");
  });
  it("requires a verified email, keeps opt-in explicit, and disables after an address change",async()=>{
    const store=new InMemoryFitnessStore();
    expect(verifiedAddress("test@example.com\r\nBcc: other@example.com",true)).toBeNull();
    await store.trustedEmail("a","test@example.com",false);
    await expect(store.briefing("a",true)).rejects.toThrow("verified");
    await store.trustedEmail("a","test@example.com",true);
    expect((await store.briefing("a")).enabled).toBe(false);
    await store.briefing("a",true);
    await store.trustedEmail("a","test@example.com",true);
    expect((await store.briefing("a")).enabled).toBe(true);
    await store.trustedEmail("a","new@example.com",true);
    expect((await store.briefing("a")).enabled).toBe(false);
    expect((await store.briefing("b")).email).toBeNull();
    await store.deleteHealthData("a");expect((await store.briefing("a")).email).toBeNull();
  });
  it("uses bounded synced observations, flags stale data and escapes HTML",()=>{
    const now=new Date("2026-12-10T07:00:00Z"),profile={displayName:"<img src=x>",timeZone:"Europe/Berlin"};
    const dashboard:HealthDashboard={records:[{kind:"workout",id:"w",observedAt:"2026-12-09T12:00:00Z",data:{minutes:45,activityType:"running"}},{kind:"daily",id:"d",observedAt:"2026-12-09T00:00:00Z",data:{sleepMinutes:420,hrv:55}},{kind:"workout",id:"future",observedAt:"2026-12-11T12:00:00Z",data:{minutes:99}}],counts:{},lastSyncedAt:"2026-12-07T00:00:00Z",consent:{version:"v",detailedSamples:false,workoutReviews:false,grantedAt:now.toISOString()},truncated:false};
    const result=makeBriefing(profile,dashboard,[],now,"https://app.robur.fit/unsubscribe");
    expect(result.text).toContain("1 synced workouts · 45 min");expect(result.text).toContain("Sleep: 420 min");expect(result.text).toContain("refresh shared data");
    expect(result.html).not.toContain("<img");expect(result.html).toContain("&lt;img");
    expect(makeBriefing(profile,{...dashboard,consent:null},[],now).text).not.toContain("420");
  });
  it("isolates authenticated preferences and previews and never unsubscribes on GET",async()=>{
    const store=new InMemoryFitnessStore();await store.trustedEmail("a","a@example.com",true);
    const server=createServer({port:0,corsOrigin:""},store,async token=>({ownerId:token,kind:"device"})).listen(0);
    await new Promise<void>(r=>server.once("listening",r));const address=server.address();if(!address||typeof address==="string")throw Error("No port");
    const url=`http://127.0.0.1:${address.port}`;
    try {
      expect((await fetch(url+"/api/account/briefing")).status).toBe(401);
      expect((await fetch(url+"/api/account/briefing",{method:"POST",headers:{Authorization:"Bearer a","Content-Type":"application/json"},body:'{"enabled":true}'})).status).toBe(503);
      expect((await (await fetch(url+"/api/account/briefing",{headers:{Authorization:"Bearer b"}})).json()).enabled).toBe(false);
      expect((await fetch(url+"/api/account/briefing/preview",{headers:{Authorization:"Bearer a"}})).status).toBe(200);
      await store.briefing("a",true);await fetch(url+"/api/briefing/unsubscribe?token="+"a".repeat(43));expect((await store.briefing("a")).enabled).toBe(true);
    } finally {await new Promise<void>(r=>server.close(()=>r()));}
  });
});
