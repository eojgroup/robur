import { describe, expect, it } from "vitest";
import type { HealthRecord } from "@robur/core";
import type { Point } from "../src/data";
import { scaledPoints, signalGroup, signalSummary, workspaceSeries } from "../src/workspace";
const record:HealthRecord={id:"sample",kind:"daily",observedAt:"2026-12-06T12:00:00Z",data:{hrv:50}};
const points:Point[]=Array.from({length:8},(_,index)=>({date:`2026-12-0${index+1}`,value:index===7?80:40,record}));
describe("technical analysis workspace",()=>{
 it("adds nutrition to the same chart without filling missing dates or confusing intake with expenditure",()=>{
  const records:HealthRecord[]=[{...record,id:"food-1",data:{dietaryEnergyKcal:2000,proteinGrams:100,activeEnergyKcal:500}},
    {...record,id:"food-2",observedAt:"2026-12-08T12:00:00Z",data:{proteinGrams:0}}];
  const result=workspaceSeries(records,new Date("2026-12-08T20:00:00Z"));
  expect(signalGroup("proteinGrams")).toBe("Nutrition");
  expect(result.find(s=>s.key==="proteinGrams")?.points.map(p=>[p.date,p.value])).toEqual([["2026-12-06",100],["2026-12-08",0]]);
  expect(result.find(s=>s.key==="dietaryEnergyKcal")?.points.map(p=>p.value)).toEqual([2000]);
  expect(result.find(s=>s.key==="activeEnergyKcal")?.points.map(p=>p.value)).toEqual([500]);
 });
 it("compares actual recorded readings and never carries values into an unobserved date",()=>{
  expect(signalSummary(points,"2026-12-08")).toMatchObject({change:40,baseline:40,baselineChange:40,variation:0,observations:7});
  expect(signalSummary(points,"2026-12-09").current).toBeUndefined();
  expect(signalSummary(points.slice(0,7)).baseline).toBeUndefined();
 });
 it("keeps zero-baseline percent change unavailable and preserves original units",()=>{
  const zero=points.map(point=>({...point,value:0}));
  expect(scaledPoints(zero,"baseline")).toEqual([]);
  expect(scaledPoints(points,"raw")).toBe(points);
  expect(scaledPoints(points,"range").map(point=>point.value)).toEqual([0,0,0,0,0,0,0,100]);
  expect(points.at(-1)?.value).toBe(80);
 });
 it("deduplicates sources, isolates score methods and exposes muscle duration under Latin region names",()=>{
  const data:HealthRecord[]=[record,record,{...record,id:"v1",kind:"score",data:{recovery:90,methodologyVersion:"v1"},observedAt:"2026-12-05T12:00:00Z"},{...record,id:"v2",kind:"score",data:{recovery:55,methodologyVersion:"v2"}},{...record,id:"workout",kind:"workout",data:{minutes:90,activityType:"traditionalStrength",review:{muscles:["Chest","Back"]}}}];
  const result=workspaceSeries(data,new Date("2026-12-06T20:00:00Z"));
  expect(result.find(series=>series.key==="hrv")?.points).toHaveLength(1);
  expect(result.find(series=>series.key==="recovery")?.points.map(point=>point.value)).toEqual([55]);
  expect(result.find(series=>series.key==="muscleChest")).toMatchObject({title:"Pectoralis major",unit:"min"});
  expect(result.find(series=>series.key==="muscleChest")?.points[0].value).toBe(90);
  expect(result.find(series=>series.key==="muscleBack")?.points[0].value).toBe(90);
  expect(signalGroup("muscleChest")).toBe("Muscles");
 });
 it("keeps invalid measurement domains and negative workout durations out of plotted signals",()=>{
  const data:HealthRecord[]=[{...record,data:{weightKg:-3,oxygenSaturation:150,steps:0}},{...record,id:"invalid",kind:"workout",data:{minutes:-10,appleEffort:5}},{...record,id:"invalid-effort",kind:"workout",data:{minutes:40,appleEffort:50}}];
  const result=workspaceSeries(data,new Date("2026-12-06T20:00:00Z"));
  expect(result.find(series=>series.key==="weightKg")?.points).toEqual([]);
  expect(result.find(series=>series.key==="oxygenSaturation")?.points).toEqual([]);
  expect(result.find(series=>series.key==="steps")?.points[0].value).toBe(0);
  expect(result.find(series=>series.key==="trainingMinutes")?.points[0].value).toBe(40);
  expect(result.find(series=>series.key==="appleEffort")?.points).toEqual([]);
 });
});
