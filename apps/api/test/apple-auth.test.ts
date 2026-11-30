import { generateKeyPairSync, sign } from "node:crypto";
import { describe,expect,it } from "vitest";
import { AppleIdentityVerifier } from "../src/apple-auth";
import { InMemoryFitnessStore } from "../src/db";
import { tokenHash } from "../src/auth";
const {privateKey,publicKey}=generateKeyPairSync("rsa",{modulusLength:2048});
const key={...publicKey.export({format:"jwk"}),kid:"apple-test",alg:"RS256"};
const jwt=(changes:Record<string,unknown>={})=>{
 const head=Buffer.from(JSON.stringify({alg:"RS256",kid:"apple-test"})).toString("base64url");
 const body=Buffer.from(JSON.stringify({iss:"https://appleid.apple.com",aud:"com.eojgroup.robur",sub:"apple-person",iat:Date.now()/1000,exp:Date.now()/1000+300,nonce:"nonce-hash",...changes})).toString("base64url");
 return `${head}.${body}.${sign("RSA-SHA256",Buffer.from(`${head}.${body}`),privateKey).toString("base64url")}`;
};
describe("Apple identity",()=>{
 it("verifies Apple's signature, issuer, audience, expiry and nonce; does not require repeat email disclosure",async()=>{
  const verifier=new AppleIdentityVerifier(async()=>new Response(JSON.stringify({keys:[key]})));
  expect(await verifier.verify(jwt(),"com.eojgroup.robur","nonce-hash")).toBe("apple-person");
  for(const claims of [{aud:"different-app"},{nonce:"replayed-nonce"},{iss:"https://attacker.example"},{exp:1},{iat:Date.now()/1000-1000}])await expect(verifier.verify(jwt(claims),"com.eojgroup.robur","nonce-hash")).rejects.toMatchObject({status:401});
  await expect(verifier.verify(`${jwt().slice(0,-10)}invalid`,"com.eojgroup.robur","nonce-hash")).rejects.toMatchObject({status:401});
  await expect(verifier.verify(jwt(),"","nonce-hash")).rejects.toMatchObject({status:503});
 });
 it("consumes single-use challenges and links explicitly without merging two existing accounts",async()=>{
  const store=new InMemoryFitnessStore(), {nonce}=await store.appleChallenge();
  const session=await store.appleSession("subject",tokenHash(nonce),"iphone","iPhone","google:original");
  expect(session.userId).toBe("google:original");
  await expect(store.appleSession("subject",tokenHash(nonce),"ipad","iPad")).rejects.toMatchObject({status:401});
  const second=await store.appleChallenge();
  const web=await store.appleSession("subject",tokenHash(second.nonce),"apple-web","Web");expect(web.userId).toBe("google:original");
  expect((await store.authenticateDevice(tokenHash(web.deviceToken)))?.kind).toBe("apple");
  const third=await store.appleChallenge();await expect(store.appleSession("subject",tokenHash(third.nonce),"ipad","iPad","google:other")).rejects.toMatchObject({status:409});
  await store.deleteHealthData("google:original");expect(await store.authenticateDevice(tokenHash(web.deviceToken))).toBeNull();
 });
});
