import { createHash, randomBytes } from "node:crypto";
import { createRemoteJWKSet, jwtVerify, customFetch, type JWTPayload } from "jose";
import type { Express, Request, Response, RequestHandler } from "express";
import type { ApiConfig } from "./config.js";
import type { FitnessStore } from "./db.js";
import type { Authenticator } from "./auth.js";
import { tokenHash } from "./auth.js";
import { HttpError, object, text } from "./health-cloud.js";

export const pkceChallenge=(verifier:string)=>createHash("sha256").update(verifier).digest("base64url");
const random=()=>randomBytes(32).toString("base64url");
const cookieName=(config:ApiConfig,kind="session")=>`${config.publicBaseUrl?.startsWith("https://")?"__Host-":""}robur_${kind}`;
function cookie(req:Request,name:string):string|undefined {
  const entry=(req.header("cookie")??"").split(";").map(v=>v.trim()).find(v=>v.startsWith(`${name}=`));
  if(!entry)return;try{return decodeURIComponent(entry.slice(name.length+1));}catch{return;}
}
export function sessionToken(req:Request,config:ApiConfig):string|undefined {
  const header=req.header("authorization");
  if(header!==undefined){if(!/^Bearer \S+$/.test(header))throw new HttpError(401,"Invalid session.");return header.slice(7);}
  return cookie(req,cookieName(config));
}
export function accountBase(req:Request,config:ApiConfig) {
  const configured=config.publicBaseUrl??`${req.protocol}://${req.get("host")}`;
  return configured==="https://robur-health-ydne76eqcq-nw.a.run.app" && req.hostname==="app.robur.fit" ? "https://app.robur.fit" : configured;
}
export function assertSessionOrigin(req:Request,config:ApiConfig) {
  if(req.header("authorization")||!cookie(req,cookieName(config))||["GET","HEAD","OPTIONS"].includes(req.method))return;
  const origin=accountBase(req,config);
  if(req.header("origin")!==new URL(origin).origin)throw new HttpError(403,"This action must come from your Robur account page.");
}
function setCookie(res:Response,config:ApiConfig,kind:string,value:string,maxAge:number) {
  res.cookie(cookieName(config,kind),value,{httpOnly:true,secure:config.publicBaseUrl?.startsWith("https://")??false,sameSite:"lax",path:"/",maxAge});
}
export class KeycloakBroker {
  readonly issuer:string;
  private readonly keys:ReturnType<typeof createRemoteJWKSet>;
  constructor(issuer:string,readonly clientId:string,private readonly request:typeof fetch=fetch){
    const url=new URL(issuer);
    if(url.protocol!=="https:"||url.username||url.password||url.search||url.hash)throw Error("OIDC issuer must be a fixed HTTPS URL.");
    this.issuer=issuer.replace(/\/$/,"");
    this.keys=createRemoteJWKSet(new URL(`${this.issuer}/protocol/openid-connect/certs`),{timeoutDuration:10000,[customFetch]:request});
  }
  authorizationUrl(state:string,nonce:string,verifier:string,callback:string){
    const url=new URL(`${this.issuer}/protocol/openid-connect/auth`);
    url.search=new URLSearchParams({response_type:"code",client_id:this.clientId,redirect_uri:callback,scope:"openid profile email",state,nonce,code_challenge:pkceChallenge(verifier),code_challenge_method:"S256"}).toString();
    return url.toString();
  }
  async exchange(code:string,verifier:string,callback:string,nonce:string){
    const result=await this.request(`${this.issuer}/protocol/openid-connect/token`,{method:"POST",redirect:"error",signal:AbortSignal.timeout(15000),headers:{"Content-Type":"application/x-www-form-urlencoded"},body:new URLSearchParams({grant_type:"authorization_code",client_id:this.clientId,code,redirect_uri:callback,code_verifier:verifier})});
    if(!result.ok)throw new HttpError(401,"Account sign-in expired or invalid. Try again.");
    const data=await result.json() as {id_token?:string};if(!data.id_token)throw new HttpError(401,"Identity token missing.");
    const {payload}=await jwtVerify(data.id_token,this.keys,{issuer:this.issuer,audience:this.clientId,algorithms:["RS256"],requiredClaims:["exp","iat","sub","nonce"],clockTolerance:30});
    if(payload.nonce!==nonce||typeof payload.sub!=="string"||typeof payload.sid!=="string"||typeof payload.iat!=="number"||payload.iat>Date.now()/1000+30)throw new HttpError(401,"Account sign-in verification failed.");
    return payload;
  }
  async logout(token:string){
    const {payload}=await jwtVerify(token,this.keys,{issuer:this.issuer,audience:this.clientId,algorithms:["RS256"],requiredClaims:["iat","jti","events","sid"],clockTolerance:30});
    if(typeof payload.iat!=="number"||Math.abs(Date.now()/1000-payload.iat)>120||payload.nonce!==undefined||typeof payload.sid!=="string"||!object(payload.events)||!object(payload.events["http://schemas.openid.net/event/backchannel-logout"]))throw new HttpError(401,"Invalid logout notification.");
    return payload.sid;
  }
}
export function registerManagedAccounts(app:Express,config:ApiConfig,store:FitnessStore,authenticate:Authenticator,auth:RequestHandler,broker=config.oidcIssuer&&config.oidcClientId?new KeycloakBroker(config.oidcIssuer,config.oidcClientId):undefined){
  const base=(req:Request)=>accountBase(req,config);
  const callback=(req:Request)=>`${base(req)}/api/auth/oidc/callback`;
  const requireBroker=()=>{if(!broker)throw new HttpError(503,"Managed account sign-in is not configured.");return broker;};
  const owner=(res:Response)=>(res.locals.principal as {ownerId:string}).ownerId;
  const optionalOwner=async(req:Request)=>{const token=sessionToken(req,config);return token?(await authenticate(token)).ownerId:undefined;};
  const rate=new Map<string,{count:number;expires:number}>();
  const limit=(req:Request)=>{
    const now=Date.now();if(rate.size>2000)for(const[k,v]of rate)if(v.expires<now)rate.delete(k);
    const key=req.ip??"unknown",value=rate.get(key);
    if(!value||value.expires<now)rate.set(key,{count:1,expires:now+60000});else if(++value.count>20)throw new HttpError(429,"Too many sign-in requests. Try again in a minute.");
  };
  app.get("/api/auth/session",async(req,res,next)=>{
    try {const token=sessionToken(req,config);if(!token)return res.json({authenticated:false});const principal=await authenticate(token);res.json({authenticated:true,id:principal.ownerId,profile:await store.profile(principal.ownerId)});}catch(error){next(error);}
  });
  app.post("/api/auth/oidc/native/start",async(req,res,next)=>{
    try {
      limit(req);assertSessionOrigin(req,config);requireBroker();
      if(!object(req.body)||typeof req.body.challenge!=="string"||!/^[A-Za-z0-9_-]{43}$/.test(req.body.challenge)||typeof req.body.state!=="string"||!/^[0-9a-f-]{36}$/i.test(req.body.state))throw new HttpError(400,"Invalid device sign-in request.");
      const ticket=random();await store.saveFlow(ticket,{kind:"start",challenge:req.body.challenge,nativeState:req.body.state,linkOwner:await optionalOwner(req)},300);
      res.json({url:`${base(req)}/api/auth/oidc/start?ticket=${encodeURIComponent(ticket)}`});
    }catch(error){next(error);}
  });
  app.post("/api/account/identity-link",auth,async(req,res,next)=>{
    try {requireBroker();const ticket=random(),binding=random();await store.saveFlow(ticket,{kind:"start",linkOwner:owner(res),linkCookie:binding},300);setCookie(res,config,"link",binding,300000);res.json({url:`${base(req)}/api/auth/oidc/start?ticket=${ticket}`});}catch(error){next(error);}
  });
  app.get("/api/auth/oidc/start",async(req,res,next)=>{
    try {
      limit(req);const identity=requireBroker();
      let initial:Record<string,unknown>={};
      // Only a validated pairing state may return to the connect page.
      if (typeof req.query.connect === "string" && /^[0-9a-f-]{36}$/i.test(req.query.connect)) initial.connectState = req.query.connect;
      if(req.query.ticket!==undefined){initial=await store.takeFlow(text(req.query.ticket,"ticket",100))??{};if(initial.kind!=="start")throw new HttpError(401,"Account sign-in request expired.");}
      if(typeof initial.linkCookie==="string") {
        if(cookie(req,cookieName(config,"link"))!==initial.linkCookie)throw new HttpError(401,"Open this account link in the browser that requested it.");
        setCookie(res,config,"link","",0);
      }
      const state=random(),nonce=random(),verifier=random();
      await store.saveFlow(state,{...initial,kind:"authorize",nonce,verifier},600);
      setCookie(res,config,"oidc_state",state,600000);
      res.redirect(303,identity.authorizationUrl(state,nonce,verifier,callback(req)));
    }catch(error){next(error);}
  });
  app.get("/api/auth/oidc/callback",async(req,res)=>{
    try {
      const identity=requireBroker(),state=text(req.query.state,"state",100);
      if(cookie(req,cookieName(config,"oidc_state"))!==state)throw new HttpError(401,"Sign-in state did not match.");
      setCookie(res,config,"oidc_state","",0);
      const flow=await store.takeFlow(state);if(!flow||flow.kind!=="authorize"||typeof flow.verifier!=="string"||typeof flow.nonce!=="string")throw new HttpError(401,"Sign-in expired.");
      const claims=await identity.exchange(text(req.query.code,"code",4000),flow.verifier,callback(req),flow.nonce);
      const subject=`${identity.issuer}|${claims.sub}`,sid=String(claims.sid),linkOwner=typeof flow.linkOwner==="string"?flow.linkOwner:undefined;
      if(typeof flow.challenge==="string"&&typeof flow.nativeState==="string"){
        const handoff=random();await store.saveFlow(handoff,{kind:"handoff",subject,sid,challenge:flow.challenge,linkOwner,displayName:typeof claims.name==="string"?claims.name:claims.preferred_username,email:claims.email,emailVerified:claims.email_verified},60);
        return res.redirect(303,`robur://account?handoff=${handoff}&state=${encodeURIComponent(flow.nativeState)}`);
      }
      const session=await store.oidcSession(subject,sid,"oidc-web","Robur web",linkOwner);
      await store.trustedEmail(session.userId,claims.email,claims.email_verified);
      const profile=await store.profile(session.userId);
      const name=typeof claims.name==="string"?claims.name:claims.preferred_username;
      if(!profile.displayName&&typeof name==="string")await store.profile(session.userId,{...profile,displayName:name.slice(0,100)});
      setCookie(res,config,"session",session.deviceToken,30*86400000);
      res.redirect(303, typeof flow.connectState === "string" && /^[0-9a-f-]{36}$/i.test(flow.connectState) ? `/connect?state=${encodeURIComponent(flow.connectState)}` : "/");
    }catch{res.redirect(303,"/?signin=failed");}
  });
  app.post("/api/auth/oidc/native/redeem",async(req,res,next)=>{
    try{
      limit(req);requireBroker();if(!object(req.body))throw new HttpError(400,"Invalid device sign-in.");
      const flow=await store.takeFlow(text(req.body.code,"code",100));
      const verifier=text(req.body.verifier,"verifier",128),source=text(req.body.sourceDeviceId,"sourceDeviceId",100);
      if(!/^[0-9a-f-]{36}$/i.test(source))throw new HttpError(400,"Invalid device identifier.");
      if(!flow||flow.kind!=="handoff"||typeof flow.subject!=="string"||typeof flow.sid!=="string"||flow.challenge!==pkceChallenge(verifier))throw new HttpError(401,"Device sign-in expired or invalid.");
      const session=await store.oidcSession(flow.subject,flow.sid,source,typeof req.body.deviceName==="string"?text(req.body.deviceName,"device name",100):"Robur Apple device",typeof flow.linkOwner==="string"?flow.linkOwner:undefined);
      await store.trustedEmail(session.userId,flow.email,flow.emailVerified);
      const profile=await store.profile(session.userId);
      if(!profile.displayName&&typeof flow.displayName==="string")await store.profile(session.userId,{...profile,displayName:flow.displayName.slice(0,100)});
      res.status(201).json(session);
    }catch(error){next(error);}
  });
  app.post("/api/auth/oidc/backchannel-logout",async(req,res,next)=>{
    try {
      const identity=requireBroker();if(!object(req.body))throw new HttpError(400,"Invalid logout notification.");
      await store.revokeOidcSession(await identity.logout(text(req.body.logout_token,"logout token",16000)).catch(()=>{throw new HttpError(401,"Invalid logout notification.");}));res.status(204).end();
    }catch(error){next(error);}
  });
  app.post("/api/auth/logout",async(req,res,next)=>{
    try {assertSessionOrigin(req,config);const token=sessionToken(req,config);if(token){try{const p=await authenticate(token);await store.revokeDevice(p.ownerId,tokenHash(token));}catch{}}
      setCookie(res,config,"session","",0);res.status(204).end();}catch(error){next(error);}
  });
  app.get("/api/account/profile",auth,async(_req,res,next)=>{try{res.json(await store.profile(owner(res)));}catch(error){next(error);}});
  app.post("/api/account/profile",auth,async(req,res,next)=>{
    try {
      if(!object(req.body)||typeof req.body.displayName!=="string"||req.body.displayName.length>100)throw new HttpError(400,"Keep the display name below 100 characters.");
      const zone=text(req.body.timeZone,"time zone",100);try{new Intl.DateTimeFormat("en",{timeZone:zone});}catch{throw new HttpError(400,"Choose a valid time zone.");}
      res.json(await store.profile(owner(res),{displayName:req.body.displayName.trim(),timeZone:zone}));
    }catch(error){next(error);}
  });
  app.get("/api/account/sessions",auth,async(req,res,next)=>{
    try {const current=tokenHash(sessionToken(req,config)??"");res.json({sessions:(await store.sessions(owner(res))).map(s=>({...s,current:s.id===current})),identities:await store.identities(owner(res)),securityUrl:broker?`${broker.issuer}/account/`:null});}catch(error){next(error);}
  });
  app.delete("/api/account/sessions/:id",auth,async(req,res,next)=>{try{await store.revokeSessions(owner(res),text(req.params.id,"session id",100));res.status(204).end();}catch(error){next(error);}});
  app.post("/api/account/logout-all",auth,async(_req,res,next)=>{try{await store.revokeSessions(owner(res));setCookie(res,config,"session","",0);res.status(204).end();}catch(error){next(error);}});
}
