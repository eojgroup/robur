import type { AccountEvent, HealthDashboard } from "@robur/core";
import type { AccountProfile } from "./db.js";

export interface BriefingSettings { enabled:boolean; email:string|null; verified:boolean; timeZone:string }
export function verifiedAddress(email:unknown, verified:unknown):string|null {
  return verified===true && typeof email==="string" && email.length<=320 && /^[^\s<>@]+@[^\s<>@]+\.[^\s<>@]+$/.test(email) ? email : null;
}
export function localDay(date:Date, timeZone:string):string {
  const parts=new Intl.DateTimeFormat("en-CA",{timeZone,year:"numeric",month:"2-digit",day:"2-digit"}).formatToParts(date);
  const part=(type:string)=>parts.find(p=>p.type===type)!.value;
  return `${part("year")}-${part("month")}-${part("day")}`;
}
export function briefingDue(date:Date,timeZone:string):boolean {
  return new Intl.DateTimeFormat("en-GB",{timeZone,hour:"2-digit",hourCycle:"h23"}).format(date)==="08";
}
const numeric=(value:unknown)=>typeof value==="number"&&Number.isFinite(value)&&value>=0?value:undefined;
const readable=(value:unknown)=>String(value??"Training").replace(/([a-z])([A-Z])/g,"$1 $2").replace(/[\r\n]/g," ").slice(0,100);
const escape=(s:string)=>s.replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]!));

export function makeBriefing(profile:AccountProfile, dashboard:HealthDashboard, events:AccountEvent[], now=new Date(), unsubscribeURL?:string) {
  const day=localDay(now,profile.timeZone), dateFormat=new Intl.DateTimeFormat("en-GB",{timeZone:profile.timeZone,dateStyle:"medium",timeStyle:"short"});
  const lines=[`Good morning${profile.displayName?", "+readable(profile.displayName):""}.`,`${day} · ${profile.timeZone}`,""];
  const plans=events.filter(e=>e.kind==="plan"&&!e.deleted&&e.data.state!=="completed"&&typeof e.data.startDate==="string"&&Number.isFinite(Date.parse(e.data.startDate))&&localDay(new Date(e.data.startDate),profile.timeZone)===day).sort((a,b)=>String(a.data.startDate).localeCompare(String(b.data.startDate)));
  lines.push("TODAY'S PLAN",...(plans.length?plans.slice(0,8).map(e=>`${dateFormat.format(new Date(String(e.data.startDate)))} · ${readable(e.data.activity)} · ${numeric(e.data.durationMinutes)??"—"} min`):["No sessions planned today. Open Robur to choose your next session."]),"");
  if(dashboard.consent) {
    const records=dashboard.records.filter(r=>Date.parse(r.observedAt)<=now.getTime());
    const week=records.filter(r=>r.kind==="workout"&&Date.parse(r.observedAt)>now.getTime()-7*86400000);
    const previous=records.filter(r=>r.kind==="workout"&&Date.parse(r.observedAt)>now.getTime()-14*86400000&&Date.parse(r.observedAt)<=now.getTime()-7*86400000);
    const minutes=(items:typeof week)=>items.reduce((sum,r)=>sum+(numeric(r.data.minutes)??0),0);
    const total=minutes(week), prior=minutes(previous);
    lines.push("TRAINING · LAST 7 DAYS",`${week.length} synced workouts · ${Math.round(total)} min`,`${Math.round(total-prior)>=0?"+":""}${Math.round(total-prior)} min versus the preceding 7 days (synced records only).`);
    const types=new Map<string,number>();
    for(const r of week) { const type=readable(r.data.activityType??r.data.activity??"Workout");types.set(type,(types.get(type)??0)+(numeric(r.data.minutes)??0)); }
    for(const [type,minutes] of [...types].sort((a,b)=>b[1]-a[1]).slice(0,5))lines.push(`${type}: ${Math.round(minutes)} min`);
    const yesterday=localDay(new Date(now.getTime()-24*3600000),profile.timeZone);
    const daily=records.filter(r=>r.kind==="daily"&&localDay(new Date(r.observedAt),profile.timeZone)<=yesterday).sort((a,b)=>b.observedAt.localeCompare(a.observedAt))[0];
    lines.push("","LATEST RECOVERY SIGNALS");
    if(daily) {
      lines.push(`Observed ${localDay(new Date(daily.observedAt),profile.timeZone)}`);
      for(const [key,label,unit] of [["sleepMinutes","Sleep","min"],["hrv","HRV","ms"],["restingHR","Resting heart rate","bpm"],["steps","Steps",""]] as const) {
        const value=numeric(daily.data[key]);if(value!==undefined)lines.push(`${label}: ${Math.round(value)} ${unit}`.trim());
      }
      lines.push("Compare these signals with your personal trend in Robur before choosing today's load.");
    } else lines.push("No recent daily recovery signals have been synced.");
    if(dashboard.truncated)lines.push("This summary uses a limited set of your synced records; open Robur for the full history.");
  } else lines.push("Health sharing is off. This briefing includes your account plan only.");
  const stale=!dashboard.lastSyncedAt||now.getTime()-Date.parse(dashboard.lastSyncedAt)>36*3600000;
  lines.push("",`Last cloud sync: ${dashboard.lastSyncedAt?dateFormat.format(new Date(dashboard.lastSyncedAt)):"not yet synced"}.${stale?" Open Robur on your Apple device to refresh shared data.":""}`,"","Open your dashboard: https://app.robur.fit", "Change email settings: https://app.robur.fit/?account=briefing");
  if(unsubscribeURL)lines.push(`Unsubscribe: ${unsubscribeURL}`);
  const text=lines.join("\n");
  return {subject:"Your Robur daily briefing",text,html:`<!doctype html><html><body style="margin:0;background:#0e192c;color:#f2e8d4;font:16px/1.6 system-ui,sans-serif"><main style="max-width:620px;margin:auto;padding:28px"><h1 style="color:#ffa65b">ROBUR / DAILY BRIEFING</h1><div style="white-space:pre-wrap">${escape(text)}</div><p><a style="color:#ffa65b" href="https://app.robur.fit">Open Robur →</a></p>${unsubscribeURL?`<p><a style="color:#f2e8d4" href="${escape(unsubscribeURL)}">Unsubscribe from daily briefings</a></p>`:""}</main></body></html>`};
}
