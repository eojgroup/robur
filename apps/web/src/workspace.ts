import type { HealthRecord } from "@robur/core";
import { number, type Point, type Series } from "./data";
import { analyticsSeries, comparePoints, relativePoints } from "./analytics";
import { muscleSpecs, overviewProjection, visibleRecords } from "./overview";

export type SignalGroup="All"|"Recovery"|"Fitness"|"Health"|"Training"|"Muscles"|"Nutrition";
export type ChartScale="range"|"raw"|"baseline";
export function signalGroup(key:string):SignalGroup {
 if(["dietaryEnergyKcal","proteinGrams","carbohydrateGrams","fatGrams"].includes(key))return "Nutrition";
 if(key.startsWith("muscle"))return "Muscles";
 if(["recovery","sleepMinutes","hrv","restingHR","respiratoryRate"].includes(key))return "Recovery";
 if(["fitness","vo2Max","chronicLoad","acuteLoad"].includes(key))return "Fitness";
 if(["sessionLoad","trainingMinutes","appleEffort","personalFeeling","enduranceMinutes","strengthMinutes","mobilityMinutes","sportMinutes"].includes(key))return "Training";
 return "Health";
}
export function workspaceSeries(records:HealthRecord[],now=new Date()):Series[] {
 const overview=overviewProjection(records,now),clean=visibleRecords(records,now).filter(r=>(r.kind!=="score"||r.data.methodologyVersion===overview.latestScore?.data.methodologyVersion)&&(r.kind!=="workout"||(number(r.data.minutes)??0)>0));
 const validated=new Map([overview.recovery,overview.fitness,...overview.health].map(metric=>[metric.key,metric]));
 return analyticsSeries(clean).map(series=>{
   const metric=validated.get(series.key),sources=new Map(series.points.map(point=>[point.date,point.record]));
   return {...series,title:series.key.startsWith("muscle")?muscleSpecs.find(m=>`muscle${m.key}`===series.key)?.latin??series.title:series.title,
     points:metric?metric.values.map(point=>({...point,record:sources.get(point.date)??clean[0]})):series.points.filter(point=>["appleEffort","personalFeeling"].includes(series.key)?point.value>=1&&point.value<=10:point.value>=0)};
 });
}
export function signalSummary(points:Point[],date?:string) {
 const index=date?points.findIndex(point=>point.date===date):points.length-1,current=index>=0?points[index]:undefined,previous=index>0?points[index-1]:undefined;
 const prior=current?points.filter(point=>point.date<current.date&&Date.parse(point.date)>=Date.parse(current.date)-30*86400000):[];
 const mean=prior.length>=7?prior.reduce((sum,point)=>sum+point.value,0)/prior.length:undefined;
 const deviation=mean===undefined?undefined:Math.sqrt(prior.reduce((sum,point)=>sum+(point.value-mean)**2,0)/prior.length);
 return {current,previous,change:current&&previous?current.value-previous.value:undefined,baseline:mean,baselineChange:current&&mean!==undefined?current.value-mean:undefined,variation:mean!==undefined&&mean!==0&&deviation!==undefined?Math.abs(deviation/mean)*100:undefined,observations:prior.length};
}
export function scaledPoints(points:Point[],scale:ChartScale):Point[] {
 return scale==="raw"?points:scale==="range"?relativePoints(points):comparePoints(points,"percent");
}
