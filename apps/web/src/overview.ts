import type { HealthRecord, JsonValue } from "@robur/core";
import { day, number } from "./data";

export const muscleSpecs = [
  {key:"Chest",latin:"Pectoralis major",region:"Thorax"},
  {key:"Back",latin:"Latissimus dorsi",region:"Dorsum"},
  {key:"Shoulders",latin:"Deltoideus",region:"Shoulder"},
  {key:"Arms",latin:"Biceps / triceps brachii",region:"Upper arm"},
  {key:"Core",latin:"Rectus abdominis / obliqui",region:"Trunk"},
  {key:"Quads",latin:"Quadriceps femoris",region:"Anterior thigh"},
  {key:"Hamstrings",latin:"Ischiocrurales",region:"Posterior thigh"},
  {key:"Glutes",latin:"Glutei",region:"Hip"},
  {key:"Calves",latin:"Triceps surae",region:"Lower leg"}
] as const;
export type MuscleName = typeof muscleSpecs[number]["key"];
export interface Observation {date:string;value:number}
export interface PlotObservation extends Observation {segment:number}
export interface OverviewMetric {key:string;title:string;unit:string;values:Observation[];current?:Observation;baseline?:number;change?:number;observations:number;stale:boolean}
export interface MuscleExposure {key:MuscleName;latin:string;region:string;recent:number;month:number;minutes7d:number;minutes28d:number;lastDate?:string;daysAgo?:number;state:"recent"|"recorded"|"unknown"}
const dayTime=(value:string)=>Date.parse(`${value}T12:00:00Z`);
const obj=(value:JsonValue|undefined):Record<string,JsonValue>=>value&&typeof value==="object"&&!Array.isArray(value)?value:{};
export function trainingCategory(value:JsonValue|undefined):string {
  const type=String(value??"other");
  return ["traditionalStrength","functionalStrength"].includes(type)?"strength":type==="mobility"?"mobility":["tennis","racketSports"].includes(type)?"sport":["running","cycling","walking","swimming","hiit","hiking","rowing"].includes(type)?"endurance":"other";
}
/** Deduplicate before totals; future and malformed records never affect the overview. */
export function visibleRecords(records:HealthRecord[],now:Date):HealthRecord[] {
  const end=now.getTime(),today=now.toISOString().slice(0,10),unique=new Map<string,HealthRecord>();
  for(const record of records){
    const time=Date.parse(record.observedAt),date=day(record);
    if(!Number.isFinite(time)||time>end||!/^\d{4}-\d\d-\d\d$/.test(date)||!Number.isFinite(dayTime(date))||new Date(dayTime(date)).toISOString().slice(0,10)!==date||date>today)continue;
    const key=`${record.kind}:${record.id}`,prior=unique.get(key);
    if(!prior||record.observedAt>=prior.observedAt)unique.set(key,record);
  }
  return [...unique.values()].sort((a,b)=>a.observedAt.localeCompare(b.observedAt));
}
export function overviewProjection(records:HealthRecord[],now=new Date()) {
  const clean=visibleRecords(records,now),today=now.toISOString().slice(0,10),end=dayTime(today),week=end-6*86400000,month=end-27*86400000;
  const scored=clean.filter(r=>r.kind==="score").sort((a,b)=>day(a).localeCompare(day(b))||a.observedAt.localeCompare(b.observedAt)),latestScore=scored.at(-1),version=latestScore?.data.methodologyVersion;
  // Different methodologies must never create a false progress curve.
  const compatible=clean.filter(r=>r.kind!=="score"||r.data.methodologyVersion===version);
  const metric=(key:string,title:string,unit:string,kind="daily",valid:(n:number)=>boolean=n=>n>=0):OverviewMetric=>{
    const dates=new Map<string,number>();
    for(const r of compatible)if(r.kind===kind){const value=number(r.data[key]);if(value!==undefined&&valid(value))dates.set(day(r),value);}
    const values=[...dates].sort(([a],[b])=>a.localeCompare(b)).map(([date,value])=>({date,value})),current=values.at(-1);
    const previous=current?values.filter(p=>p.date<current.date&&dayTime(p.date)>=dayTime(current.date)-30*86400000):[];
    const baseline=previous.length>=7?previous.reduce((sum,p)=>sum+p.value,0)/previous.length:undefined;
    return {key,title,unit,values,current,baseline,change:current&&baseline!==undefined?current.value-baseline:undefined,observations:previous.length,stale:!current||end-dayTime(current.date)>2*86400000};
  };
  const recovery=metric("recovery","Recovery","/100","score",n=>n>=0&&n<=100),fitness=metric("fitness","Fitness trend","/100","score",n=>n>=0&&n<=100);
  const health=[metric("dietaryEnergyKcal","Energy intake","kcal"),metric("proteinGrams","Protein","g"),metric("carbohydrateGrams","Carbohydrates","g"),metric("fatGrams","Fat","g"),metric("sleepMinutes","Sleep","min"),metric("hrv","HRV · SDNN","ms"),metric("restingHR","Resting heart rate","bpm"),metric("respiratoryRate","Respiratory rate","breaths/min"),metric("oxygenSaturation","Blood oxygen","%", "daily",n=>n>0&&n<=100),metric("steps","Steps","steps"),metric("exerciseMinutes","Exercise","min"),metric("standMinutes","Stand time","min"),metric("activeEnergyKcal","Active energy","kcal"),metric("vo2Max","Cardio fitness · VO₂ max","mL/kg/min", "daily",n=>n>0),metric("weightKg","Body mass","kg", "daily",n=>n>0),metric("bodyFatPercent","Body fat","%", "daily",n=>n>0&&n<=100),metric("bmi","BMI","kg/m²", "daily",n=>n>0)];
  const workouts=clean.filter(r=>r.kind==="workout"&&(number(r.data.minutes)??0)>0),recent=workouts.filter(r=>dayTime(day(r))>=week),monthly=workouts.filter(r=>dayTime(day(r))>=month);
  const categories=["endurance","strength","mobility","sport","other"].map(key=>({key,minutes:recent.filter(r=>trainingCategory(r.data.activityType)===key).reduce((sum,r)=>sum+(number(r.data.minutes)??0),0)}));
  const tags=(r:HealthRecord)=>{const value=obj(r.data.review).muscles;return Array.isArray(value)?[...new Set(value.filter((v):v is string=>typeof v==="string"))]:[];};
  const reviewed=monthly.filter(r=>tags(r).some(tag=>muscleSpecs.some(m=>m.key===tag)));
  const muscles:MuscleExposure[]=muscleSpecs.map(spec=>{
    const tagged=reviewed.filter(r=>tags(r).includes(spec.key)),lastDate=tagged.map(day).sort().at(-1);
    const count=tagged.filter(r=>dayTime(day(r))>=week).length;
    const minutes7d=tagged.filter(r=>dayTime(day(r))>=week).reduce((sum,r)=>sum+(number(r.data.minutes)??0),0),minutes28d=tagged.reduce((sum,r)=>sum+(number(r.data.minutes)??0),0);
    return {...spec,recent:count,month:tagged.length,minutes7d,minutes28d,lastDate,daysAgo:lastDate?Math.round((end-dayTime(lastDate))/86400000):undefined,state:count?"recent":tagged.length?"recorded":"unknown"};
  });
  const mostRecentExposure=Math.max(0,...muscles.map(m=>m.minutes7d));
  const focus=reviewed.length>=2&&reviewed.length/Math.max(1,monthly.length)>=.5?muscles.filter(m=>m.month>0&&m.minutes7d<mostRecentExposure).sort((a,b)=>a.minutes7d-b.minutes7d||a.minutes28d-b.minutes28d).slice(0,2):[];
  const rated=recent.filter(r=>{const effort=number(r.data.appleEffort);return effort!==undefined&&effort>=1&&effort<=10;});
  return {recovery,fitness,health,version:typeof version==="string"?version:undefined,latestScore,workouts,recent,categories,muscles,focus,reviewed:reviewed.length,monthly:monthly.length,rated:rated.length,weeklyMinutes:recent.reduce((s,r)=>s+(number(r.data.minutes)??0),0),signalCount:health.filter(m=>m.current).length,dayCount:new Set(clean.filter(r=>r.kind==="daily").map(day)).size,newestDate:clean.map(day).sort().at(-1),today};
}

/** Geometry is bounded, while full observations stay available for inspection. */
export function plotObservations(values:Observation[],limit=180):PlotObservation[] {
  let segment=0;
  const segmented=values.map((point,i)=>{
    if(i&&dayTime(point.date)-dayTime(values[i-1].date)>2*86400000)segment++;
    return {...point,segment};
  });
  const bound=Math.max(2,Number.isFinite(limit)?Math.floor(limit):180);
  if(segmented.length<=bound)return segmented;
  // Segments are assigned before sampling, so thinning a long daily history does
  // not create false gaps or join readings across a missing original interval.
  if(bound<4)return [segmented[0],segmented.at(-1)!];
  // Preserve local extrema, including short spikes, instead of uniform thinning.
  const bucketCount=Math.floor((bound-2)/2),width=(segmented.length-2)/bucketCount,selected=[segmented[0]];
  for(let bucket=0;bucket<bucketCount;bucket++){
    const first=1+Math.floor(bucket*width),last=1+Math.floor((bucket+1)*width);let low=first,high=first;
    for(let index=first+1;index<last;index++){if(segmented[index].value<segmented[low].value)low=index;if(segmented[index].value>segmented[high].value)high=index;}
    for(const index of [...new Set([low,high])].sort((a,b)=>a-b))selected.push(segmented[index]);
  }
  selected.push(segmented.at(-1)!);return selected;
}
