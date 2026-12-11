import { useMemo, useState } from "react";
import { metricColor, type HealthRecord } from "@robur/core";
import { analyticsSeries, relativePoints, comparePoints, contributionHistory, aggregateContributions, nearestDate, correlation, downloadableRows, interestingPeriods, scoreVersions, type Highlight } from "./analytics";
import { day, groupPoints, type Point } from "./data";

type Mode="overlay"|"components"|"relationship";
const dateTime=(date:string)=>Date.parse(`${date}T12:00:00Z`);
const format=(n:number|undefined,digits=1)=>n===undefined?"—":n.toLocaleString(undefined,{maximumFractionDigits:digits});
const presets:Record<string,string[]>={Nutrition:["dietaryEnergyKcal","proteinGrams","carbohydrateGrams","fatGrams"],Balanced:["recovery","trainingMinutes","sleepMinutes","hrv"],Training:["trainingMinutes","strengthMinutes","appleEffort","personalFeeling"],Recovery:["recovery","sleepMinutes","hrv","restingHR"],Health:["steps","vo2Max","weightKg","restingHR"]};
const group=(key:string)=>["dietaryEnergyKcal","proteinGrams","carbohydrateGrams","fatGrams"].includes(key)?"Nutrition":key.startsWith("muscle")?"Muscle groups":["trainingMinutes","appleEffort","personalFeeling","sessionLoad","enduranceMinutes","strengthMinutes","mobilityMinutes","sportMinutes"].includes(key)?"Training":["recovery","fitness","acuteLoad","chronicLoad","sleepMinutes","hrv","restingHR"].includes(key)?"Recovery & fitness":"Health & activity";
export function AnalyticsWorkspace({records,selectedDate,onSelect,grain="day"}:{records:HealthRecord[];selectedDate?:string;onSelect(date:string):void;grain?:"day"|"week"|"month"}) {
 const versions=useMemo(()=>scoreVersions(records),[records]);
 const [version,setVersion]=useState(""); const activeVersion=versions.includes(version)?version:versions[0];
 const filtered=useMemo(()=>records.filter(r=>r.kind!=="score"||r.data.methodologyVersion===activeVersion),[records,activeVersion]);
 const metrics=useMemo(()=>analyticsSeries(filtered),[filtered]);
 const [keys,setKeys]=useState(presets.Balanced),[mode,setMode]=useState<Mode>("overlay");
 const [scale,setScale]=useState<"relative"|"percent"|"zscore"|"raw">("relative");
 const [fitness,setFitness]=useState(false),[mark,setMark]=useState(true),[metricPicker,setMetricPicker]=useState(false);
 const [xKey,setXKey]=useState("trainingMinutes"),[yKey,setYKey]=useState("recovery"),[lag,setLag]=useState(1);
 const chosen=useMemo(()=>keys.flatMap(key=>{const metric=metrics.find(m=>m.key===key);return metric?[metric]:[];}),[metrics,keys]);
 const rawAllowed=new Set(chosen.map(s=>s.unit)).size<=1,effectiveScale=scale==="raw"&&!rawAllowed?"relative":scale;
 const longest=Math.max(0,...chosen.map(s=>s.points.length));
 const period=grain==="day"&&longest>240?(longest>1500?"month":"week"):grain;
 const overlays=useMemo(()=>chosen.map(s=>({...s,points:groupPoints(effectiveScale==="raw"?s.points:effectiveScale==="relative"?relativePoints(s.points):comparePoints(s.points,effectiveScale),period)})),[chosen,effectiveScale,period]);
 const highlights=useMemo(()=>interestingPeriods(filtered),[filtered]);
 const dailyContributions=useMemo(()=>contributionHistory(filtered,fitness),[filtered,fitness]);
 const contributions=useMemo(()=>aggregateContributions(dailyContributions,period),[dailyContributions,period]);
 const dates=useMemo(()=>[...new Set(chosen.flatMap(s=>s.points.map(p=>p.date)))].sort(),[chosen]);
 const selected=selectedDate??dates.at(-1), dateIndex=selected?dates.indexOf(selected):-1;
 const xMetric=metrics.find(s=>s.key===xKey),yMetric=metrics.find(s=>s.key===yKey);
 const relationship=useMemo(()=>correlation(xMetric?.points??[],yMetric?.points??[],lag),[xMetric,yMetric,lag]);
 const workouts=filtered.filter(r=>r.kind==="workout"&&day(r)===selected);
 function toggle(key:string){setKeys(current=>current.includes(key)?current.filter(k=>k!==key):current.length<6?[...current,key]:current);}
 function download(){const url=URL.createObjectURL(new Blob([downloadableRows(filtered)],{type:"text/csv;charset=utf-8"}));const a=document.createElement("a");a.href=url;a.download="robur-health-history.csv";a.click();URL.revokeObjectURL(url);}
 return <section className="chartStudio" aria-label="Unified health and training chart">
  <div className="chartPresetBar"><div className="chartPresets" role="group" aria-label="Chart presets">{Object.entries(presets).map(([title,preset])=><button key={title} aria-pressed={JSON.stringify(keys)===JSON.stringify(preset)} onClick={()=>{setKeys(preset);setMode("overlay");}}>{title}</button>)}</div><button className="chartCustomize" aria-expanded={metricPicker} onClick={()=>setMetricPicker(v=>!v)}>＋ Metrics <small>{chosen.length}/6</small></button></div>
  <div className="chartCanvas">
   {mode==="overlay"&&<OverlayPlot series={overlays} highlights={mark?highlights:[]} dates={dates} selected={selected} onSelect={onSelect} unit={effectiveScale==="relative"?"Relative range · 0–100":effectiveScale==="raw"?chosen[0]?.unit??"":effectiveScale==="percent"?"% from your baseline":"Standard deviations"} period={period}/>}
   {mode==="components"&&<ContributionPlot points={contributions} highlights={mark?highlights:[]} selected={selected} onSelect={onSelect}/>}
   {mode==="relationship"&&<ScatterPlot a={xMetric?.points??[]} b={yMetric?.points??[]} lag={lag} onSelect={onSelect} aTitle={`${xMetric?.title} (${xMetric?.unit})`} bTitle={`${yMetric?.title} (${yMetric?.unit})`}/>}
  </div>
  <div className="chartInspectBar"><div><span className="eyebrow">{selectedDate?"Selected day":"Latest recorded day"}</span><strong>{selected?new Date(`${selected}T12:00:00`).toLocaleDateString(undefined,{weekday:"short",day:"numeric",month:"short",year:"numeric"}):"Your history starts here"}</strong></div><div className="inspectionNavigation"><button aria-label="Previous recorded date" disabled={dateIndex<=0} onClick={()=>onSelect(dates[dateIndex-1])}>←</button><label className="srOnly" htmlFor="chart-inspect-date">Inspect date</label><input id="chart-inspect-date" type="date" value={selected??""} onChange={e=>{if(e.target.value)onSelect(e.target.value);}}/><button aria-label="Next recorded date" disabled={dateIndex<0||dateIndex>=dates.length-1} onClick={()=>onSelect(dates[dateIndex+1])}>→</button></div></div>
  <div className="chartLegend">{chosen.map(series=>{const value=series.points.find(p=>p.date===selected)?.value;return <button key={series.key} title={`Remove ${series.title} from chart`} onClick={()=>toggle(series.key)} style={{borderTopColor:series.color}}><span><i style={{background:series.color}}/>{series.title}</span><strong>{format(value)} <small>{series.unit}</small></strong><small>{value===undefined?"No reading on this date":"Recorded value · tap to remove"}</small></button>;})}</div>
  <p className="chartHint">{effectiveScale==="relative"?"Each line shows its own low-to-high range in this period. Compare timing and patterns; the values above keep their original units. Higher does not always mean better.":effectiveScale==="raw"?"All visible lines share a unit. Values are shown as recorded.":"Compared with each metric’s previous 30 days; at least 7 recorded dates are needed."} Hover or drag across the chart to inspect a day. Gaps stay empty.</p>
  {metricPicker&&<div className="metricLibrary"><div className="panelHeading"><h3>Build your view</h3><button onClick={()=>setMetricPicker(false)}>Done</button></div><p className="muted">Everything uses this same timeline. Choose up to six lines so each remains readable.</p>{["Recovery & fitness","Training","Muscle groups","Health & activity","Nutrition"].map(section=><fieldset key={section}><legend>{section}</legend><div className="metricChips">{metrics.filter(m=>group(m.key)===section).map(m=><button key={m.key} aria-pressed={keys.includes(m.key)} disabled={!keys.includes(m.key)&&keys.length>=6} onClick={()=>toggle(m.key)}><i style={{background:m.color}}/>{m.title}<small>{m.points.length?`${m.points.length} days`:"No data"}</small></button>)}</div></fieldset>)}</div>}
  {highlights.filter(h=>selected&&h.start<=selected&&h.end>=selected).map(h=><p className="activeHighlight" key={h.id}><strong>{h.title}</strong> · {h.detail}</p>)}
  <details className="chartProperties"><summary>Chart settings & analysis</summary><div className="chartSettingsGrid"><label>View<select value={mode} onChange={e=>setMode(e.target.value as Mode)}><option value="overlay">Combined timeline</option><option value="components">Score contributions</option><option value="relationship">Relationships</option></select></label><label>Comparison<select value={effectiveScale} onChange={e=>setScale(e.target.value as typeof scale)}><option value="relative">Relative range · easiest to compare</option><option value="percent">Change from personal baseline</option><option value="zscore">Standard deviations</option>{rawAllowed&&<option value="raw">Recorded units</option>}</select></label>{versions.length>0&&<label>Scoring version<select value={activeVersion} onChange={e=>setVersion(e.target.value)}>{versions.map(v=><option key={v}>{v}</option>)}</select></label>}<label className="checkRow"><input type="checkbox" checked={mark} onChange={e=>setMark(e.target.checked)}/>Highlight notable periods</label></div>
   {mode==="components"&&<label>Score<select value={fitness?"fitness":"recovery"} onChange={e=>setFitness(e.target.value==="fitness")}><option value="recovery">Recovery</option><option value="fitness">Fitness</option></select></label>}
   {mode==="relationship"&&<><div className="relationshipControls"><label>Compare<select value={xKey} onChange={e=>setXKey(e.target.value)}>{metrics.map(m=><option key={m.key} value={m.key}>{m.title}</option>)}</select></label><label>With<select value={yKey} onChange={e=>setYKey(e.target.value)}>{metrics.map(m=><option key={m.key} value={m.key}>{m.title}</option>)}</select></label><label>Time difference<select value={lag} onChange={e=>setLag(Number(e.target.value))}>{[0,1,3,7].map(n=><option key={n} value={n}>{n===0?"Same day":`${n} days later`}</option>)}</select></label></div><p>{relationship?`r = ${relationship.r.toFixed(2)} · ${relationship.n} paired dates`:"At least 14 paired dates with variation are needed."} Association does not establish cause.</p></>}
   <p className="chartFootnote">{period!=="day"?`${period==="week"?"Weekly":"Monthly"} means keep long history responsive; inspection shows original daily readings. `:""}Missing readings stay absent. Scoring versions are kept separate.</p><button disabled={!filtered.length} onClick={download}>Export recorded data · CSV</button>
  </details>
  <details className="chartProperties"><summary>{workouts.length?`${workouts.length} workout${workouts.length===1?"":"s"} on this day`:"Workouts & review details"}</summary>{workouts.map(r=><div className="chartWorkout" key={r.id}><strong>{String(r.data.title??r.data.activityType??"Workout")}</strong><span>{String(r.data.minutes??"—")} min · Apple effort {String(r.data.appleEffort??"—")}/10</span></div>)}{!workouts.length&&<p className="muted">No workouts recorded for this date.</p>}</details>
 </section>;
}

const bandColors={effort:"#E47935",recovery:"#24456C",signals:"#83613D",coverage:"#DBC59F"};
function Bands({items,x,height,left,right}:{items:Highlight[];x(date:string):number;height:number;left:number;right:number}) {
  return <>{items.map(h=>{const a=Math.max(left,x(h.start)),b=Math.min(right,x(new Date(dateTime(h.end)+86400000).toISOString().slice(0,10)));return b<=a?null:<rect key={h.id} x={a} y={16} width={Math.max(2,b-a)} height={height-56} fill={bandColors[h.kind]} opacity={.12}><title>{h.title}: {h.start} – {h.end}</title></rect>;})}</>;
}
function OverlayPlot({series,highlights,dates,selected,onSelect,unit,period}:{series:{key:string;title:string;color:string;points:Point[]}[];highlights:Highlight[];dates:string[];selected?:string;onSelect(date:string):void;unit:string;period:string}) {
  const width=1000,height=440,left=55,right=975,top=28,bottom=395;
  const from=dateTime(dates[0]??"2000-01-01"),to=Math.max(from+86400000,dateTime(dates.at(-1)??"2000-01-02"));
  const values=series.flatMap(s=>s.points.map(p=>p.value)),low=Math.min(0,...values),high=Math.max(1,...values),padding=(high-low)*.1;
  const x=(date:string)=>left+(dateTime(date)-from)/(to-from)*(right-left),y=(value:number)=>top+(high+padding-value)/(high-low+2*padding)*(bottom-top);
  const selectAt=(event:React.PointerEvent<SVGSVGElement>)=>{const box=event.currentTarget.getBoundingClientRect(),pos=(event.clientX-box.left)/box.width*width;const target=from+(pos-left)/(right-left)*(to-from);const nearest=nearestDate(dates,target);if(nearest&&nearest!==selected)onSelect(nearest);};
  if(!values.length)return <div className="chartEmpty">Connect your account and choose metrics with recorded history to start your timeline.</div>;
  return <svg viewBox={`0 0 ${width} ${height}`} className="overlayPlot" role="img" aria-label={`Metric overlays, ${unit}. Inspect a date below for raw readings.`} tabIndex={0} onKeyDown={event=>{if(event.key!=="ArrowLeft"&&event.key!=="ArrowRight")return;event.preventDefault();const index=selected?dates.indexOf(selected):dates.length-1;const next=dates[Math.max(0,Math.min(dates.length-1,index+(event.key==="ArrowLeft"?-1:1)))];if(next)onSelect(next);}} onPointerMove={event=>{if(event.pointerType==="mouse"||event.buttons)selectAt(event);}} onPointerDown={selectAt}>
    <Bands items={highlights} x={x} height={height} left={left} right={right}/>
    {[low,0,high].filter((value,i,array)=>array.indexOf(value)===i).map(value=><g key={value}><line x1={left} x2={right} y1={y(value)} y2={y(value)} className="gridLine"/><text x={left-8} y={y(value)+4} textAnchor="end" className="axisLabel">{format(value)}</text></g>)}
    {series.map((item,index)=>{let previous:Point|undefined;const limit=period==="month"?40:period==="week"?9:2;const path=item.points.map(p=>{const command=previous&&(dateTime(p.date)-dateTime(previous.date))/86400000<=limit?"L":"M";previous=p;return `${command}${x(p.date)},${y(p.value)}`;}).join(" ");return <path key={item.key} d={path} fill="none" stroke={item.color} strokeWidth={3} strokeDasharray={[undefined,"6 3","2 3"][index%3]}><title>{item.title}</title></path>;})}
    {series.flatMap(item=>item.points.length<60?item.points.map(point=><circle key={`${item.key}-${point.date}`} cx={x(point.date)} cy={y(point.value)} r={2.2} fill={item.color}><title>{item.title}: {format(point.value)} {unit} · {point.date}</title></circle>):[])}
    {selected&&<line x1={x(selected)} x2={x(selected)} y1={top} y2={bottom} className="inspectionLine"/>}
    <text x={left} y={height-9} className="axisLabel">{dates[0]}</text><text x={right} y={height-9} className="axisLabel" textAnchor="end">{dates.at(-1)}</text><text x={left} y={13} className="axisLabel">{unit}</text>
  </svg>;
}

function ContributionPlot({points,highlights,selected,onSelect}:{points:ReturnType<typeof contributionHistory>;highlights:Highlight[];selected?:string;onSelect(date:string):void}) {
  const width=1000,height=360,left=55,right=975,top=20,bottom=315;
  const from=dateTime(points[0]?.date??"2000-01-01"),to=Math.max(from+86400000,dateTime(points.at(-1)?.date??"2000-01-02"));
  const x=(date:string)=>left+(dateTime(date)-from)/(to-from)*(right-left),y=(value:number)=>bottom-value/100*(bottom-top);
  const keys=[...new Set(points.flatMap(p=>p.parts.map(part=>part.key)))],barWidth=Math.max(.7,Math.min(18,(right-left)/Math.max(1,points.length)*.8));
  if(!points.length)return <div className="chartEmpty">No eligible score components uploaded for this range.</div>;
  return <><svg viewBox={`0 0 ${width} ${height}`} className="overlayPlot" role="img" aria-label="Daily score component contributions, 0 to 100 points">
    <Bands items={highlights} x={x} height={height} left={left} right={right}/>
    {[0,25,50,75,100].map(value=><g key={value}><line x1={left} x2={right} y1={y(value)} y2={y(value)} className="gridLine"/><text x={left-8} y={y(value)+4} textAnchor="end" className="axisLabel">{value}</text></g>)}
    {points.map(point=>{let sum=0;return <g key={point.date} onClick={()=>onSelect(point.date)}>{point.parts.map(part=>{const before=sum;sum+=part.value;return <rect key={part.key} x={x(point.date)-barWidth/2} y={y(sum)} width={barWidth} height={Math.max(0,y(before)-y(sum))} fill={metricColor(part.key)} opacity={selected===point.date?1:.8}><title>{point.date} · {part.title}: {format(part.value)} points · {format(part.weight*100,0)}% effective weight</title></rect>;})}</g>;})}
    <path d={points.map((p,i)=>`${i&&dateTime(p.date)-dateTime(points[i-1].date)<=2*86400000?"L":"M"}${x(p.date)},${y(p.score)}`).join(" ")} fill="none" className="scoreOutline"/>
    <text x={left} y={height-8} className="axisLabel">{points[0]?.date}</text><text x={right} y={height-8} textAnchor="end" className="axisLabel">{points.at(-1)?.date}</text>
  </svg><div className="componentLegend">{keys.map((key,index)=><span key={key}><i style={{background:metricColor(key)}}/>{points.flatMap(p=>p.parts).find(p=>p.key===key)?.title}</span>)}</div></>;
}

function ScatterPlot({a,b,lag,onSelect,aTitle,bTitle}:{a:Point[];b:Point[];lag:number;onSelect(date:string):void;aTitle:string;bTitle:string}) {
  const map=new Map(b.map(p=>[p.date,p.value]));const pairs=a.flatMap(p=>{const value=map.get(new Date(dateTime(p.date)+lag*86400000).toISOString().slice(0,10));return value===undefined?[]:[{...p,other:value}];});
  if(!pairs.length)return <div className="chartEmpty">No overlapping observations for this metric pair and lag.</div>;
  const minA=Math.min(...pairs.map(p=>p.value)),maxA=Math.max(minA+1,...pairs.map(p=>p.value));
  const minB=Math.min(...pairs.map(p=>p.other)),maxB=Math.max(minB+1,...pairs.map(p=>p.other));
  return <svg viewBox="0 0 1000 370" className="overlayPlot" role="img" aria-label={`${aTitle} versus ${bTitle}, ${pairs.length} observed pairs`}>
    {pairs.map(p=><circle key={p.date} cx={80+(p.value-minA)/(maxA-minA)*850} cy={310-(p.other-minB)/(maxB-minB)*270} r={4} fill={metricColor(bTitle.split(" (")[0])} opacity={.7} onClick={()=>onSelect(p.date)}><title>{p.date}: {format(p.value)}, {format(p.other)}</title></circle>)}
    <text x={500} y={355} textAnchor="middle" className="axisLabel">{aTitle}</text><text x={18} y={185} transform="rotate(-90 18 185)" textAnchor="middle" className="axisLabel">{bTitle}</text>
    <text x={80} y={330} className="axisLabel">{format(minA)}</text><text x={930} y={330} textAnchor="end" className="axisLabel">{format(maxA)}</text><text x={70} y={310} textAnchor="end" className="axisLabel">{format(minB)}</text><text x={70} y={40} textAnchor="end" className="axisLabel">{format(maxB)}</text>
  </svg>;
}
