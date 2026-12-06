import { describe, expect, it } from "vitest";
import type { HealthRecord, AccountEvent } from "@robur/core";
import { trainingSummary } from "../src/TrainingReport";
import { analyticsSeries } from "../src/analytics";
const records:HealthRecord[]=[{id:"abc",kind:"workout",observedAt:"2026-11-01T12:00:00Z",data:{activityType:"running",minutes:60,appleEffort:8}},{id:"def",kind:"workout",observedAt:"2026-11-01T13:00:00Z",data:{activityType:"traditionalStrength",minutes:30,review:{muscles:["Core","Arms"],quickReview:{feltEffort:3}}}}];
describe("training reporting",()=>{
 it("keeps missing effort absent and personal ratings distinct from Apple effort",()=>{
  const summary=trainingSummary(records,[]);expect(summary.minutes).toBe(90);expect(summary.apple).toBe(8);expect(summary.personal).toBe(3);expect(summary.appleCount).toBe(1);expect(summary.coverage.get("Core")).toBe(1);
  expect(trainingSummary(records,[],"running").personal).toBeUndefined();expect(trainingSummary(records,[],"all","Arms").minutes).toBe(30);
  const series=analyticsSeries(records);expect(series.find(s=>s.key==="trainingMinutes")?.points[0].value).toBe(90);expect(series.find(s=>s.key==="appleEffort")?.points[0].value).toBe(8);expect(series.find(s=>s.key==="personalFeeling")?.points[0].value).toBe(3);
 });
 it("uses the latest account review over the uploaded snapshot",()=>{
  const events:AccountEvent[]=[{id:"ABC",kind:"review",updatedAt:new Date().toISOString(),deleted:false,data:{muscles:["Calves"],notes:"",quickReview:{feltEffort:6}}}];
  const summary=trainingSummary(records,events,"all","Calves");expect(summary.workouts).toHaveLength(1);expect(summary.personal).toBe(6);
 });
});

import { relativePoints,trainingContextSeries } from "../src/analytics";
describe("unified graph data",()=>{
 it("compares independent units without requiring a personal baseline or inventing missing dates",()=>{
  const points=[{date:"2026-01-01",value:10,record:records[0]},{date:"2026-01-03",value:20,record:records[0]}];
  expect(relativePoints(points).map(p=>p.value)).toEqual([0,100]);
  expect(relativePoints(points).map(p=>p.date)).toEqual(["2026-01-01","2026-01-03"]);
  expect(relativePoints([points[0]]).map(p=>p.value)).toEqual([50]);
  expect(points.map(p=>p.value)).toEqual([10,20]);
 });
 it("puts training categories and muscle reviews on the shared daily timeline",()=>{
  const context=trainingContextSeries(records);
  expect(context.find(s=>s.key==="enduranceMinutes")?.points[0].value).toBe(60);
  expect(context.find(s=>s.key==="strengthMinutes")?.points[0].value).toBe(30);
  expect(context.find(s=>s.key==="muscleCore")?.points[0].value).toBe(30);
  expect(context.find(s=>s.key==="muscleChest")?.points).toEqual([]);
 });
});

import { trainingGuidance } from "../src/TrainingReport";
it("does not invent effort or infer load from an empty or short history",()=>{
 expect(trainingGuidance([],new Date("2026-11-02"))[0]).toContain("No recent");
 const advice=trainingGuidance(records,new Date("2026-11-02"));
 expect(advice[0]).toContain("consistent recorded history");
 expect(advice.some(s=>s.includes("recovery session next"))).toBe(false);
});
it("uses previous weeks as the baseline, deduplicates sessions and flags recorded imbalance",()=>{
 const now=new Date("2026-12-01T12:00:00Z");
 const data:HealthRecord[]=[1,2,3,8,11,14,17,20,23,29].map((days,i)=>({kind:"workout",id:String(i),observedAt:new Date(+now-days*86400000).toISOString(),data:{minutes:days<7?90:30,activityType:"running",appleEffort:8}}));
 const advice=trainingGuidance([...data,data[0]],now).join(" ");
 expect(advice).toContain("270 min");expect(advice).toContain("60 min/week");expect(advice).toContain("easier session");expect(advice).toContain("No strength");
});
