import { useMemo, useState } from "react";
import { metricColor, type AccountEvent, type HealthRecord, type JsonValue } from "@robur/core";
import { number, day } from "./data";

export const activityTitles: Record<string,string> = {running:"Running",cycling:"Cycling",walking:"Walking",swimming:"Swimming",tennis:"Tennis",racketSports:"Racket sports",traditionalStrength:"Strength",functionalStrength:"Functional strength",hiit:"HIIT",mobility:"Mobility",hiking:"Hiking",rowing:"Rowing",other:"Other"};
const category = (type:string) => ["traditionalStrength","functionalStrength"].includes(type)?"strength":type==="mobility"?"mobility":["tennis","racketSports"].includes(type)?"sport":["running","cycling","walking","swimming","hiit","hiking","rowing"].includes(type)?"endurance":"other";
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
export function trainingGuidance(records:HealthRecord[],now=new Date()):string[] {
 const end=now.getTime(),week=end-7*86400000,month=end-28*86400000;
 const all=[...new Map(records.filter(r=>r.kind==="workout"&&Date.parse(r.observedAt)<=end&&(number(r.data.minutes)??0)>0).map(r=>[r.id,r])).values()];
 const recent=all.filter(r=>Date.parse(r.observedAt)>=week),prior=all.filter(r=>Date.parse(r.observedAt)>=month&&Date.parse(r.observedAt)<week);
 if(!recent.length)return ["No recent workouts recorded. Check data coverage before choosing your next session."];
 const minutes=recent.reduce((s,r)=>s+(number(r.data.minutes)??0),0),baseline=prior.reduce((s,r)=>s+(number(r.data.minutes)??0),0)/3,advice:string[]=[];
 if(prior.length>=6&&all.some(r=>Date.parse(r.observedAt)<=month)&&baseline>0){const change=(minutes/baseline-1)*100;advice.push(`Recorded volume: ${Math.round(minutes)} min in 7 days versus ${Math.round(baseline)} min/week in the preceding 21 days (${change>=0?"+":""}${Math.round(change)}%).`);advice.push(change>25?"Consider an easier session before adding volume, especially if tired. This is a review prompt, not a safety threshold.":"Keep changes gradual and adjust the next session to how recovered you feel.");}
 else advice.push("Build a consistent recorded history before comparing weekly load. Missing workouts can change the picture.");
 const hard=recent.filter(r=>(number(r.data.appleEffort)??0)>=7).length;
 if(hard>=3)advice.push(`${hard} recorded sessions had Apple effort of at least 7/10 this week. Consider an easy or recovery session next; unrated workouts are unknown.`);
 if(recent.length>=3&&!recent.some(r=>category(String(r.data.activityType))==="strength"))advice.push("No strength session recorded this week. Consider adding one if it fits your goals and recovery.");
 if(recent.length>=3&&!recent.some(r=>category(String(r.data.activityType))==="endurance"))advice.push("No endurance session recorded this week. Consider an easy aerobic session if it fits your goals.");
 return advice;
}
export function TrainingRecommendations({records}:{records:HealthRecord[]}) {
 const advice=useMemo(()=>trainingGuidance(records),[records]);
 return <section className="panel"><p className="eyebrow">Training load & balance</p><h2>Plan your next session</h2>{advice.map(text=><p key={text}>{text}</p>)}<small>Based on recorded training, not injury prediction. Missing data, your goals and how recovered you feel matter.</small></section>;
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
