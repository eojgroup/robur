import pg from "pg";
import nodemailer from "nodemailer";
import { randomBytes } from "node:crypto";
import { tokenHash } from "./auth.js";
import { PostgresFitnessStore } from "./db.js";
import { briefingDue, localDay, makeBriefing, verifiedAddress } from "./briefing.js";

// Cloud Scheduler invokes this bounded job every quarter-hour. The unique
// owner/local-day claim prevents duplicate deliveries across concurrent runs.
if(!process.env.DATABASE_URL)throw Error("DATABASE_URL is required");
const smtp=JSON.parse(process.env.SMTP_CONFIG??"null") as {host:string;port:string;from:string;user:string;password:string}|null;
if(!smtp||![smtp.host,smtp.port,smtp.from,smtp.user,smtp.password].every(v=>typeof v==="string"&&v.length>0)||!["587","2525","25"].includes(smtp.port))throw Error("Complete STARTTLS SMTP configuration is required");
const queue=new pg.Pool({connectionString:process.env.DATABASE_URL,max:1,connectionTimeoutMillis:10000,statement_timeout:20000});
const store=new PostgresFitnessStore(process.env.DATABASE_URL);
const transport=nodemailer.createTransport({host:smtp.host,port:Number(smtp.port),secure:false,requireTLS:true,auth:{user:smtp.user,pass:smtp.password},connectionTimeout:10000,socketTimeout:15000,tls:{minVersion:"TLSv1.2"}});
const now=new Date(),deadline=Date.now()+240000;let cursor="",sent=0,failed=0;
try {
  if(process.argv.includes("--verify-smtp")) {
    try {await transport.verify();console.log("Briefing SMTP STARTTLS authentication verified; no email sent.");}
    catch(error) {
      const detail=error as {code?:unknown;responseCode?:unknown};
      const code=typeof detail.code==="string"&&/^[A-Z_]{1,30}$/.test(detail.code)?detail.code:"UNKNOWN";
      const response=typeof detail.responseCode==="number"?detail.responseCode:0;
      throw Error(`Briefing SMTP verification failed (${code}, SMTP ${response}); check provider authentication settings`);
    }
  } else if(process.env.BRIEFING_DELIVERY_ENABLED==="true") {
  for(;;) {
    const batch=await queue.query<{owner_id:string;time_zone:string}>("select b.owner_id,coalesce(p.time_zone,'UTC') as time_zone from account_briefing b left join account_profile p using(owner_id) where b.enabled and b.verified and b.owner_id>$1 order by b.owner_id limit 100",[cursor]);
    if(!batch.rows.length)break;
    for(const row of batch.rows) {
      cursor=row.owner_id;if(Date.now()>deadline)break;
      if(!briefingDue(now,row.time_zone))continue;
      const day=localDay(now,row.time_zone);
      const claim=await queue.query("insert into briefing_delivery(owner_id,local_day,status) select owner_id,$2,'claimed' from account_briefing where owner_id=$1 and enabled and verified on conflict do nothing returning owner_id",[row.owner_id,day]);
      if(!claim.rowCount)continue;
      try {
        const [settings,profile,dashboard,events]=await Promise.all([store.briefing(row.owner_id),store.profile(row.owner_id),store.dashboard(row.owner_id,new Date(now.getTime()-14*86400000).toISOString()),store.accountEvents(row.owner_id)]);
        const email=verifiedAddress(settings.email,settings.verified);if(!settings.enabled||!email)continue;
        const token=randomBytes(32).toString("base64url");
        await queue.query("insert into briefing_unsubscribe(token_hash,owner_id) values($1,$2)",[tokenHash(token),row.owner_id]);
        const unsubscribeURL=`https://app.robur.fit/api/briefing/unsubscribe?token=${token}`;
        const message=makeBriefing(profile,dashboard,events,now,unsubscribeURL);
        await transport.sendMail({...message,from:smtp.from,to:{name:"",address:email},messageId:`<${tokenHash(row.owner_id+day)}@robur.fit>`,headers:{"List-Unsubscribe":`<${unsubscribeURL}>`,"List-Unsubscribe-Post":"List-Unsubscribe=One-Click"}});
        await queue.query("update briefing_delivery set status='sent' where owner_id=$1 and local_day=$2",[row.owner_id,day]);sent++;
      } catch {
        // An SMTP timeout may follow acceptance. Do not retry an uncertain send
        // automatically and risk a second copy of the user's Health briefing.
        await queue.query("update briefing_delivery set status='failed' where owner_id=$1 and local_day=$2",[row.owner_id,day]);failed++;
      }
    }
    if(Date.now()>deadline)break;
  }
  console.log(`Briefing delivery finished: ${sent} accepted, ${failed} failed. No addresses or Health content logged.`);
  if(failed)process.exitCode=1;
  }
} finally {transport.close();await Promise.all([queue.end(),store.close()]);}
