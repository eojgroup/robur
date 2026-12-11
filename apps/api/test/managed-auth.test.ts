import { afterEach, describe, expect, it } from "vitest";
import { generateKeyPairSync } from "node:crypto";
import type { Server } from "node:http";
import { SignJWT } from "jose";
import { KeycloakBroker,pkceChallenge,accountBase } from "../src/managed-auth";
import { InMemoryFitnessStore } from "../src/db";
import { createServer } from "../src/server";
import { HttpError } from "../src/health-cloud";
import { tokenHash } from "../src/auth";
const issuer="https://identity.robur.example/realms/robur",clientId="robur-app";
const {privateKey,publicKey}=generateKeyPairSync("rsa",{modulusLength:2048});
const jwk={...publicKey.export({format:"jwk"}),kid:"managed-test",alg:"RS256",use:"sig"};
const servers:Server[]=[];
afterEach(async()=>{await Promise.all(servers.splice(0).map(server=>new Promise<void>(resolve=>server.close(()=>resolve()))));});
const signed=(claims:Record<string,unknown>)=>new SignJWT(claims).setProtectedHeader({alg:"RS256",kid:"managed-test"}).setIssuer(issuer).setAudience(clientId).setIssuedAt().setExpirationTime("5m").sign(privateKey);
async function fixture(){
 const store=new InMemoryFitnessStore();let nonce="",tokenChanges:Record<string,unknown>={};
 const broker=new KeycloakBroker(issuer,clientId,async(input,init)=>{
  if(String(input).endsWith("/certs"))return new Response(JSON.stringify({keys:[jwk]}),{headers:{"Content-Type":"application/json"}});
  expect(String(input)).toBe(`${issuer}/protocol/openid-connect/token`);
  const body=new URLSearchParams(String(init?.body));expect(body.get("code_verifier")?.length).toBeGreaterThanOrEqual(43);
  return new Response(JSON.stringify({id_token:await signed({sub:"managed-person",sid:"session-1",nonce,...tokenChanges})}));
 });
 const app=createServer({port:0,corsOrigin:"",oidcIssuer:issuer,oidcClientId:clientId,publicBaseUrl:"http://localhost",googleWebClientId:"legacy-google",appleWebClientId:"legacy-apple"},store,async token=>{
  if(token==="google-a"||token==="google-b")return {ownerId:token,kind:"google"};
  const p=await store.authenticateDevice(tokenHash(token));if(!p)throw new HttpError(401,"Invalid session");return p;
 },broker);
 const server=app.listen(0);servers.push(server);await new Promise<void>(r=>server.once("listening",r));
 const address=server.address();if(!address||typeof address==="string")throw Error("No test server");
 const request=(path:string,options:RequestInit={})=>fetch(`http://127.0.0.1:${address.port}${path}`,{redirect:"manual",...options});
 const extractCookie=(response:Response,name:string)=>response.headers.getSetCookie().find(c=>c.startsWith(`${name}=`))?.split(";")[0]??"";
 async function begin(path="/api/auth/oidc/start"){
  const response=await request(path);expect(response.status).toBe(303);
  const location=new URL(response.headers.get("location")!);nonce=location.searchParams.get("nonce")!;
  expect(location.searchParams.get("code_challenge_method")).toBe("S256");
  return {state:location.searchParams.get("state")!,cookie:extractCookie(response,"robur_oidc_state")};
 }
 async function callback(flow:{state:string;cookie:string}){return request(`/api/auth/oidc/callback?state=${flow.state}&code=valid-code`,{headers:{Cookie:flow.cookie}});}
 return {store,request,begin,callback,extractCookie,changeToken:(changes:Record<string,unknown>)=>{tokenChanges=changes;}};
}
describe("managed Robur accounts",()=>{
 it("advertises only the broker on managed deployments and preserves validated device pairing",async()=>{
  const f=await fixture();
  expect(await (await f.request("/api/config")).json()).toMatchObject({managedAccounts:true,googleWebClientId:null,appleWebClientId:null,signInUrl:"/api/auth/oidc/start"});
  const state="75FA0397-CE90-40B5-A137-AC660C65BBF6";
  expect((await f.callback(await f.begin(`/api/auth/oidc/start?connect=${state}`))).headers.get("location")).toBe(`/connect?state=${state}`);
  expect((await f.callback(await f.begin("/api/auth/oidc/start?connect=https://evil.example"))).headers.get("location")).toBe("/");
 });
 it("takes briefing addresses only from verified identity claims",async()=>{
  const f=await fixture();f.changeToken({email:"athlete@example.com",email_verified:true});
  const response=await f.callback(await f.begin()),cookie=f.extractCookie(response,"robur_session");
  const settings=await (await f.request("/api/account/briefing",{headers:{Cookie:cookie}})).json();
  expect(settings).toMatchObject({email:"athlete@example.com",verified:true,enabled:false});
 });
 it("uses state, PKCE and HttpOnly sessions; protects cookie mutations and isolates profiles",async()=>{
  const f=await fixture(),flow=await f.begin();
  expect((await f.request(`/api/auth/oidc/callback?state=${flow.state}&code=valid-code`)).headers.get("location")).toBe("/?signin=failed");
  const response=await f.callback(flow);expect(response.headers.get("location")).toBe("/");
  const cookie=f.extractCookie(response,"robur_session");expect(cookie).toBeTruthy();expect(response.headers.get("set-cookie")).toContain("HttpOnly");expect(response.headers.get("set-cookie")).toContain("SameSite=Lax");
  expect((await (await f.request("/api/auth/session",{headers:{Cookie:cookie}})).json()).authenticated).toBe(true);
  const mutation={method:"POST",headers:{Cookie:cookie,"Content-Type":"application/json"},body:JSON.stringify({displayName:"Athlete",timeZone:"Europe/Berlin"})};
  expect((await f.request("/api/account/profile",mutation)).status).toBe(403);
  expect((await f.request("/api/account/profile",{...mutation,headers:{...mutation.headers,Origin:"http://localhost"}})).status).toBe(200);
  expect((await (await f.request("/api/account/profile",{headers:{Authorization:"Bearer google-b"}})).json()).displayName).toBe("");
  const sessions=await (await f.request("/api/account/sessions",{headers:{Cookie:cookie}})).json();expect(sessions.sessions[0].current).toBe(true);expect(sessions.identities).toEqual(["Robur account"]);
  expect((await f.callback(flow)).headers.get("location")).toBe("/?signin=failed");
 });
 it("binds native handoffs to the verifier, preserves existing account ownership and rejects replay",async()=>{
  const f=await fixture(),verifier="a".repeat(43),source="12345678-1234-1234-1234-123456789abc";
  const start=await f.request("/api/auth/oidc/native/start",{method:"POST",headers:{Authorization:"Bearer google-a","Content-Type":"application/json"},body:JSON.stringify({challenge:pkceChallenge(verifier),state:source})});
  const url=new URL((await start.json()).url);const flow=await f.begin(url.pathname+url.search),response=await f.callback(flow);
  const callback=new URL(response.headers.get("location")!);expect(callback.protocol).toBe("robur:");expect(callback.searchParams.has("deviceToken")).toBe(false);expect(callback.searchParams.get("state")).toBe(source);
  const body={code:callback.searchParams.get("handoff"),verifier,sourceDeviceId:source};
  const redeem=()=>f.request("/api/auth/oidc/native/redeem",{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify(body)});
  const session=await (await redeem()).json();expect(session.userId).toBe("google-a");expect((await redeem()).status).toBe(401);
  expect((await f.store.identities("google-a"))).toContain("Robur account");
  await f.store.revokeOidcSession("session-1");expect(await f.store.authenticateDevice(tokenHash(session.deviceToken))).toBeNull();
 });
 it("rejects a token with the wrong nonce and verifies backchannel logout signatures",async()=>{
  const f=await fixture(),flow=await f.begin();f.changeToken({nonce:"wrong-nonce"});
  expect((await f.callback(flow)).headers.get("location")).toBe("/?signin=failed");
  expect((await f.request("/api/auth/oidc/backchannel-logout",{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify({logout_token:"forged"})})).status).toBe(401);
  const token=await signed({sid:"session-1",jti:"logout-1",events:{"http://schemas.openid.net/event/backchannel-logout":{}}});
  expect((await f.request("/api/auth/oidc/backchannel-logout",{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify({logout_token:token})})).status).toBe(204);
 });
});

it("binds web identity links to the initiating browser, not a shared URL",async()=>{
 const f=await fixture();
 const created=await f.request("/api/account/identity-link",{method:"POST",headers:{Authorization:"Bearer google-a"}});
 const link=new URL((await created.json()).url);
 const stolen=await f.request(link.pathname+link.search);expect(stolen.status).toBe(401);
 const second=await f.request("/api/account/identity-link",{method:"POST",headers:{Authorization:"Bearer google-a"}});
 const url=new URL((await second.json()).url);
 const response=await f.request(url.pathname+url.search,{headers:{Cookie:f.extractCookie(second,"robur_link")}});
 expect(response.status).toBe(303);
});

it("uses only the explicitly allowed app hostname for domain callbacks",()=>{
 const config={port:0,corsOrigin:"",publicBaseUrl:"https://robur-health-ydne76eqcq-nw.a.run.app"};
 expect(accountBase({hostname:"app.robur.fit"} as any,config)).toBe("https://app.robur.fit");
 expect(accountBase({hostname:"attacker.example"} as any,config)).toBe(config.publicBaseUrl);
});
