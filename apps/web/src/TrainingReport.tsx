import { useMemo, useState } from "react";
import { metricColor, type AccountEvent, type HealthRecord, type JsonValue } from "@robur/core";
import { number, day } from "./data";

export const activityTitles: Record<string,string> = {running:"Running",cycling:"Cycling",walking:"Walking",swimming:"Swimming",tennis:"Tennis",racketSports:"Racket sports",traditionalStrength:"Strength",functionalStrength:"Functional strength",hiit:"HIIT",mobility:"Mobility",hiking:"Hiking",rowing:"Rowing",other:"Other"};
const category = (type:string) => ["traditionalStrength","functionalStrength"].includes(type)?"strength":type==="mobility"?"mobility":["tennis","racketSports"].includes(type)?"sport":"endurance";
const object = (value:JsonValue|undefined):Record<string,JsonValue> => value && typeof value === "object" && !Array.isArray(value)?value:{};
export function trainingSummary(records:HealthRecord[],events:AccountEvent[],type="all",muscle="all") {
  const reviews = new Map(events.filter(e=>e.kind==="review"&&!e.deleted).map(e=>[e.id.toUpperCase(),e.data]));
  const workouts = records.filter(r=>r.kind==="workout").map(r=>{
    const review=reviews.get(r.id.toUpperCase())??object(r.data.review), quick=object(review.quickReview);
    return {record:r,type:String(r.data.activityType??"other"),minutes:number(r.data.minutes)??0,
      apple:number(r.data.appleEffort),personal:number(quick.feltEffort)??number(review.effort),
      muscles:Array.isArray(review.muscles)?review.muscles.map(String):[]};
  }).filter(w=>(type==="all"||w.type===type)&&(muscle==="all"||w.muscles.includes(muscle)));
  const totals=new Map<string,number>(),coverage=new Map<string,number>(),timeline=new Map<string,number>();
  for(const w of workouts){totals.set(w.type,(totals.get(w.type)??0)+w.minutes); timeline.set(day(w.record),(timeline.get(day(w.record))??0)+w.minutes);for(const m of w.muscles)coverage.set(m,(coverage.get(m)??0)+1);}
  const apple=workouts.flatMap(w=>w.apple===undefined?[]:[w.apple]),personal=workouts.flatMap(w=>w.personal===undefined?[]:[w.personal]);
  return {workouts,totals,coverage,timeline,minutes:workouts.reduce((s,w)=>s+w.minutes,0),apple:apple.length?apple.reduce((a,b)=>a+b,0)/apple.length:undefined,personal:personal.length?personal.reduce((a,b)=>a+b,0)/personal.length:undefined,appleCount:apple.length,reviewed:workouts.filter(w=>w.muscles.length||w.personal!==undefined).length};
}
export function TrainingReport({records,events=[]}:{records:HealthRecord[];events?:AccountEvent[]}) {
  const [type,setType]=useState("all"),[muscle,setMuscle]=useState("all");
  const summary=useMemo(()=>trainingSummary(records,events,type,muscle),[records,events,type,muscle]);
  const max=Math.max(1,...summary.totals.values());
  return <section className="panel trainingReport" aria-label="Training report"><div className="panelHeading"><div><p className="eyebrow">Training at a glance</p><h2>Your mix, effort & muscle coverage</h2></div><div className="controls"><label>Training type<select value={type} onChange={e=>setType(e.target.value)}><option value="all">All types</option>{Object.entries(activityTitles).map(([key,title])=><option key={key} value={key}>{title}</option>)}</select></label><label>Muscle group<select value={muscle} onChange={e=>setMuscle(e.target.value)}><option value="all">All muscles</option>{["Chest","Back","Shoulders","Arms","Core","Quads","Hamstrings","Glutes","Calves"].map(m=><option key={m}>{m}</option>)}</select></label></div></div>
    <div className="metricReadings"><div><span>Recorded sessions</span><strong>{summary.workouts.length}</strong><small>{Math.round(summary.minutes)} minutes in selected range</small></div><div><span>Apple effort</span><strong>{summary.apple?.toFixed(1)??"—"}<small> /10</small></strong><small>{summary.appleCount} rated sessions</small></div><div><span>Your feeling</span><strong>{summary.personal?.toFixed(1)??"—"}<small> /10</small></strong><small>Personal ratings, shown separately</small></div><div><span>Review coverage</span><strong>{summary.reviewed}/{summary.workouts.length}</strong><small>Sessions with muscle tags or ratings</small></div></div>
    <div className="trainingBreakdowns"><div><h3>Minutes by training type</h3>{[...summary.totals].sort((a,b)=>b[1]-a[1]).map(([key,value])=><div className="reportBar" key={key}><span>{activityTitles[key]??key}</span><meter min={0} max={max} value={value} style={{accentColor:metricColor(category(key))}}/ ><strong>{Math.round(value)} min</strong></div>)}{!summary.workouts.length&&<p className="muted">No recorded training matches these filters.</p>}</div><div><h3>Muscle coverage · sessions</h3><div className="muscleCoverage">{[...summary.coverage].sort((a,b)=>b[1]-a[1]).map(([m,count])=><span key={m}>{m}<strong>{count}</strong></span>)}</div><p className="chartFootnote">A session can train several muscles. Untagged sessions are excluded from muscle counts. Apple effort and personal feeling use separate session averages.</p></div></div>
    <details><summary>Daily training volume</summary><div className="volumeChart" role="img" aria-label="Recorded training minutes per day">{[...summary.timeline].sort().slice(-90).map(([date,minutes])=><div key={date} title={`${date}: ${Math.round(minutes)} min`}><span style={{height:`${Math.max(2,minutes/Math.max(1,...summary.timeline.values())*100)}%`}}/><small>{date.slice(5)}</small></div>)}</div></details>
  </section>;
}
