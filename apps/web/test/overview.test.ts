import { describe, expect, it } from "vitest";
import type { HealthRecord, JsonValue } from "@robur/core";
import { overviewProjection, plotObservations, visibleRecords } from "../src/overview";

const now=new Date("2026-12-06T20:00:00Z");
function record(id:string,date:string,data:Record<string,JsonValue>,kind:HealthRecord["kind"]="daily"):HealthRecord {
  return {id,kind,observedAt:`${date}T12:00:00Z`,data:{date,...data}};
}
function workout(id:string,date:string,muscles:string[]|undefined,activityType="traditionalStrength"):HealthRecord {
  return record(id,date,{minutes:40,activityType,...(muscles?{review:{muscles}}:{})},"workout");
}

describe("overview evidence projection",()=>{
  it("keeps missing measurements, effort and muscle coverage unknown",()=>{
    const empty=overviewProjection([],now);
    expect(empty.signalCount).toBe(0);
    expect(empty.recovery.current).toBeUndefined();
    expect(empty.health.every(metric=>!metric.current&&!metric.baseline)).toBe(true);
    expect(empty.muscles.every(muscle=>muscle.state==="unknown")).toBe(true);
    expect(empty.focus).toEqual([]);
    const data=overviewProjection([workout("one","2026-12-05",undefined,"running")],now);
    expect(data.weeklyMinutes).toBe(40);
    expect(data.rated).toBe(0);
    expect(data.reviewed).toBe(0);
    expect(data.muscles.every(muscle=>muscle.state==="unknown")).toBe(true);
  });

  it("deduplicates records and tags, rejects future/invalid dates and does not classify unknown sports as endurance",()=>{
    const first=workout("one","2026-12-05",["Chest","Chest","unsupported"],"curling");
    const data=overviewProjection([first,first,workout("future","2026-12-07",["Back"]),workout("invalid","2026-02-30",["Back"])],now);
    expect(data.workouts).toHaveLength(1);
    expect(data.weeklyMinutes).toBe(40);
    expect(data.categories.find(category=>category.key==="other")?.minutes).toBe(40);
    expect(data.categories.find(category=>category.key==="endurance")?.minutes).toBe(0);
    expect(data.muscles.find(muscle=>muscle.key==="Chest")).toMatchObject({recent:1,month:1,state:"recent"});
    expect(data.muscles.find(muscle=>muscle.key==="Back")?.state).toBe("unknown");
    expect(visibleRecords([{...first,id:"malformed",observedAt:"not-a-date"}],now)).toEqual([]);
  });

  it("uses observed distinct dates for personal baselines, excludes the current reading and preserves zero counts",()=>{
    // Explicit consecutive dates avoid making seven readings on one date look like seven days.
    const days=["2026-11-29","2026-11-30","2026-12-01","2026-12-02","2026-12-03","2026-12-04","2026-12-05"];
    const records=days.map((date,i)=>record(String(i),date,{hrv:40}));
    records.push(record("today","2026-12-06",{hrv:80,steps:0,weightKg:-5,oxygenSaturation:101}));
    const data=overviewProjection([...records,records[0]],now),hrv=data.health.find(metric=>metric.key==="hrv")!;
    expect(hrv.baseline).toBe(40);
    expect(hrv.change).toBe(40);
    expect(hrv.observations).toBe(7);
    expect(data.health.find(metric=>metric.key==="steps")?.current?.value).toBe(0);
    expect(data.health.find(metric=>metric.key==="weightKg")?.current).toBeUndefined();
    expect(data.health.find(metric=>metric.key==="oxygenSaturation")?.current).toBeUndefined();
    expect(overviewProjection(records.slice(1),now).health.find(metric=>metric.key==="hrv")?.baseline).toBeUndefined();
  });

  it("separates scoring methodologies and selects the newest clinical date when old history arrives later",()=>{
    const old=record("old","2026-12-04",{recovery:90,fitness:70,methodologyVersion:"v1"},"score");
    const current=record("new","2026-12-06",{recovery:55,fitness:52,methodologyVersion:"v2"},"score");
    const backfill={...record("backfill","2026-12-03",{recovery:95,fitness:80,methodologyVersion:"v1"},"score"),observedAt:"2026-12-06T15:00:00Z"};
    const data=overviewProjection([old,current,backfill],now);
    expect(data.version).toBe("v2");
    expect(data.recovery.values).toEqual([{date:"2026-12-06",value:55}]);
    expect(data.fitness.values).toEqual([{date:"2026-12-06",value:52}]);
  });

  it("only suggests rotating previously reviewed regions when review coverage is sufficient",()=>{
    const chest=workout("chest","2026-11-20",["Chest"]),legs=workout("legs","2026-12-05",["Quads"]);
    const data=overviewProjection([chest,legs],now);
    expect(data.muscles.find(muscle=>muscle.key==="Chest")).toMatchObject({recent:0,month:1,state:"recorded",daysAgo:16});
    expect(data.focus[0]?.key).toBe("Chest");
    expect(data.focus.some(muscle=>muscle.key==="Back")).toBe(false);
    expect(overviewProjection([workout("chest-recent","2026-12-05",["Chest"]),legs],now).focus).toEqual([]);
    const unreviewed=Array.from({length:4},(_,index)=>workout(`unreviewed${index}`,"2026-12-05",undefined,"running"));
    expect(overviewProjection([chest,legs,...unreviewed],now).focus).toEqual([]);
    const laterUploadedOlder={...workout("older","2026-11-25",["Quads"]),observedAt:"2026-12-06T16:00:00Z"};
    expect(overviewProjection([legs,laterUploadedOlder],now).muscles.find(muscle=>muscle.key==="Quads")?.lastDate).toBe("2026-12-05");
  });
});

describe("bounded overview geometry",()=>{
  it("bounds long histories, retains endpoints and does not manufacture gaps through sampling",()=>{
    const values=Array.from({length:10000},(_,index)=>({date:new Date(Date.UTC(1990,0,1+index)).toISOString().slice(0,10),value:index%100}));
    const plotted=plotObservations(values);
    expect(plotted).toHaveLength(180);
    expect(plotted[0]).toMatchObject(values[0]);
    expect(plotted.at(-1)).toMatchObject(values.at(-1)!);
    expect(new Set(plotted.map(point=>point.segment)).size).toBe(1);
    expect(values[0]).not.toHaveProperty("segment");
  });
  it("preserves a real missing interval and leaves sparse measurements as separate observations",()=>{
    const plotted=plotObservations([{date:"2026-01-01",value:10},{date:"2026-01-02",value:12},{date:"2026-02-01",value:11}]);
    expect(plotted.map(point=>point.segment)).toEqual([0,0,1]);
    expect(plotObservations([],0)).toEqual([]);
  });
});

it("ranks reviewed muscle exposure by associated duration without allocating multi-tag sessions",()=>{
 const data=overviewProjection([
  record("long","2026-12-05",{activityType:"traditionalStrength",minutes:90,review:{muscles:["Chest","Back","Chest"]}},"workout"),
  record("short1","2026-12-04",{activityType:"traditionalStrength",minutes:10,review:{muscles:["Quads"]}},"workout"),
  record("short2","2026-12-03",{activityType:"traditionalStrength",minutes:10,review:{muscles:["Quads"]}},"workout")
 ],now);
 expect(data.muscles.find(muscle=>muscle.key==="Chest")).toMatchObject({recent:1,minutes7d:90,minutes28d:90});
 expect(data.muscles.find(muscle=>muscle.key==="Back")?.minutes7d).toBe(90);
 expect(data.muscles.find(muscle=>muscle.key==="Quads")).toMatchObject({recent:2,minutes7d:20});
 expect(data.focus[0]?.key).toBe("Quads");
 expect(data.weeklyMinutes).toBe(110);
});

it("retains a one-day spike in a long geometry sample",()=>{
 const values=Array.from({length:10000},(_,index)=>({date:new Date(Date.UTC(1990,0,1+index)).toISOString().slice(0,10),value:index===8001?999:10}));
 const plotted=plotObservations(values,180);
 expect(plotted.length).toBeLessThanOrEqual(180);
 expect(plotted.some(point=>point.value===999)).toBe(true);
});
