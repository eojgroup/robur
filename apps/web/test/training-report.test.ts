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
