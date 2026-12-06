import { useId } from "react";
import type { MuscleExposure, MuscleName } from "./overview";

// Deliberately schematic, paired muscle regions rather than a diagnostic anatomy atlas.
const regions:{key:MuscleName;front?:string;back?:string}[]=[
 {key:"Chest",front:"M75 86 Q92 79 98 93 L98 115 Q83 123 69 110 Z M102 93 Q108 79 125 86 L131 110 Q117 123 102 115 Z"},
 {key:"Shoulders",front:"M67 82 Q55 85 51 105 L65 111 L73 89 Z M133 82 Q145 85 149 105 L135 111 L127 89 Z",back:"M67 82 Q55 85 51 105 L65 111 L73 89 Z M133 82 Q145 85 149 105 L135 111 L127 89 Z"},
 {key:"Arms",front:"M51 112 L64 118 L58 155 L46 153 Z M136 118 L149 112 L154 153 L142 155 Z",back:"M51 112 L64 118 L58 155 L46 153 Z M136 118 L149 112 L154 153 L142 155 Z"},
 {key:"Core",front:"M78 126 L97 121 L97 185 L82 192 L70 153 Z M103 121 L122 126 L130 153 L118 192 L103 185 Z"},
 {key:"Quads",front:"M72 213 L96 210 L94 274 L77 285 L66 241 Z M104 210 L128 213 L134 241 L123 285 L106 274 Z"},
 {key:"Back",back:"M75 88 L98 98 L98 182 L81 192 L69 145 Z M102 98 L125 88 L131 145 L119 192 L102 182 Z"},
 {key:"Glutes",back:"M80 196 L98 190 L98 225 L72 232 L69 214 Z M102 190 L120 196 L131 214 L128 232 L102 225 Z"},
 {key:"Hamstrings",back:"M71 239 L96 231 L93 278 L77 288 L67 260 Z M104 231 L129 239 L133 260 L123 288 L107 278 Z"},
 {key:"Calves",front:"M76 299 L92 292 L89 337 L79 345 L72 326 Z M108 292 L124 299 L128 326 L121 345 L111 337 Z",back:"M76 299 L92 292 L89 337 L79 345 L72 326 Z M108 292 L124 299 L128 326 L121 345 L111 337 Z"}
];
const silhouette="M86 68 L85 79 Q68 76 57 87 L48 106 L43 154 L35 186 L41 193 L52 176 L62 139 L67 165 L73 190 L66 214 L61 245 L71 289 L68 322 L75 354 L72 366 L91 366 L95 351 L95 299 L100 268 L105 299 L105 351 L109 366 L128 366 L125 354 L132 322 L129 289 L139 245 L134 214 L127 190 L133 165 L138 139 L148 176 L159 193 L165 186 L157 154 L152 106 L143 87 Q132 76 115 79 L114 68";

export function MuscleMap({muscles,selected,onSelect}:{muscles:MuscleExposure[];selected?:MuscleName;onSelect(muscle:MuscleName):void}) {
 const hatch=useId().replace(/:/g,"");
 return <div className="anatomyFigures">{(["front","back"] as const).map(side=><div className="anatomyFigure" key={side}><span>{side==="front"?"Anterior":"Posterior"}</span><svg viewBox="20 15 160 365" role="group" aria-label={`${side} muscle map, select a region for recorded training details`}>
  <defs><pattern id={`${hatch}-${side}`} width="5" height="5" patternUnits="userSpaceOnUse" patternTransform="rotate(40)"><rect width="5" height="5" fill="var(--anatomy-empty)"/><line x1="0" x2="0" y1="0" y2="5" stroke="var(--line)" strokeWidth="1"/></pattern></defs>
  <ellipse className="anatomyBase" cx="100" cy="45" rx="20" ry="26"/><path className="anatomyBase" d={silhouette}/>
  <path d="M100 86 L100 188 M100 232 L100 275" className="anatomyAxis"/>
  {regions.filter(r=>r[side]).map(region=>{const muscle=muscles.find(m=>m.key===region.key)!;return <g key={region.key} role="button" tabIndex={0} aria-pressed={selected===region.key} aria-label={`${muscle.latin}, ${muscle.recent} tagged sessions in 7 days; ${muscle.month?`${muscle.month} in 28 days`:"no reviewed exposure in 28 days"}`} onClick={()=>onSelect(region.key)} onKeyDown={event=>{if(event.key==="Enter"||event.key===" "){event.preventDefault();onSelect(region.key);}}}><path d={region[side]} className={`anatomyMuscle ${muscle.state} ${selected===region.key?"selected":""}`} fill={muscle.state==="unknown"?`url(#${hatch}-${side})`:undefined}/><title>{muscle.latin} · {muscle.recent} recent reviewed sessions</title></g>;})}
 </svg></div>)}</div>;
}
