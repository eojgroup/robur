import type { AccountEvent } from "@robur/core";
import { HttpError, object } from "./health-cloud.js";
export const activities = ["running","cycling","walking","swimming","tennis","racketSports","traditionalStrength","functionalStrength","hiit","mobility","hiking","rowing","other"];
const muscles = ["Chest","Back","Shoulders","Arms","Core","Quads","Hamstrings","Glutes","Calves"];
export function parseAccountEvents(value: unknown): AccountEvent[] {
  if (!object(value) || !Array.isArray(value.events) || value.events.length > 200) throw new HttpError(400,"Send up to 200 account events.");
  return value.events.map((event): AccountEvent => {
    if (!object(event) || typeof event.id !== "string" || !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(event.id) || !["plan","review"].includes(String(event.kind)) ||
      typeof event.updatedAt !== "string" || !Number.isFinite(Date.parse(event.updatedAt)) || Date.parse(event.updatedAt) > Date.now()+60_000 ||
      Date.parse(event.updatedAt) < 0 || typeof event.deleted !== "boolean" || !object(event.data)) throw new HttpError(400,"Invalid account event.");
    let data: AccountEvent["data"] = {};
    const d = event.data;
    if (!event.deleted) {
      if (!Array.isArray(d.muscles) || d.muscles.length > muscles.length || !d.muscles.every(m=>muscles.includes(String(m)))) throw new HttpError(400,"Invalid muscle groups.");
      data.muscles = [...new Set(d.muscles as string[])].sort();
      if (event.kind === "plan") {
        if (!activities.includes(String(d.activity)) || typeof d.startDate !== "string" || !Number.isFinite(Date.parse(d.startDate)) ||
          !Number.isInteger(d.durationMinutes) || Number(d.durationMinutes)<1 || Number(d.durationMinutes)>1440 || !["suggested","confirmed","completed"].includes(String(d.state))) throw new HttpError(400,"Invalid training plan.");
        Object.assign(data,{activity:d.activity,startDate:new Date(d.startDate).toISOString(),durationMinutes:d.durationMinutes,state:d.state});
      } else {
        if (typeof d.notes !== "string" || d.notes.length > 2000) throw new HttpError(400,"Keep notes below 2,000 characters.");
        data.notes = d.notes;
        if (d.effort !== undefined && d.effort !== null) {
          if (!Number.isInteger(d.effort) || Number(d.effort)<1 || Number(d.effort)>10) throw new HttpError(400,"Effort must be 1–10.");
          data.effort = Number(d.effort);
        }
        if (d.quickReview !== undefined && d.quickReview !== null) {
          if (!object(d.quickReview)) throw new HttpError(400,"Invalid review.");
          const q=d.quickReview, review: AccountEvent["data"]={sportFocus:[]};
          const choices: Record<string,string[]>={pace:["easy","steady","fast","intervals"],execution:["learning","consistent","sharp"],bodyFeeling:["tight","comfortable","loose"]};
          for (const [key, options] of Object.entries(choices)) if(q[key]!==undefined && q[key]!==null) {
            if(!options.includes(String(q[key]))) throw new HttpError(400,"Invalid review choice."); review[key]=String(q[key]);
          }
          if(q.feltEffort!==undefined && q.feltEffort!==null) {
            if(!Number.isInteger(q.feltEffort)||Number(q.feltEffort)<1||Number(q.feltEffort)>10) throw new HttpError(400,"Feeling must be 1–10."); review.feltEffort=Number(q.feltEffort);
          }
          if(q.sportFocus!==undefined) {
            if(!Array.isArray(q.sportFocus)||q.sportFocus.length>5||!q.sportFocus.every(v=>["technique","footwork","tactics","skills","matchPlay"].includes(String(v)))) throw new HttpError(400,"Invalid sport focus.");
            review.sportFocus=[...new Set(q.sportFocus as string[])].sort();
          }
          data.quickReview=review;
        }
      }
    }
    return {id:event.id.toUpperCase(),kind:event.kind as AccountEvent["kind"],updatedAt:new Date(event.updatedAt).toISOString(),deleted:event.deleted,data};
  });
}
export function eventWins(next: AccountEvent, prior?: AccountEvent): boolean {
  return !prior || next.updatedAt > prior.updatedAt || (next.updatedAt === prior.updatedAt && JSON.stringify(next) > JSON.stringify(prior));
}
