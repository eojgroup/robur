import { createPublicKey, verify, type JsonWebKey } from "node:crypto";
import { HttpError } from "./health-cloud.js";
interface AppleKey extends JsonWebKey { kid: string; kty: string }
export class AppleIdentityVerifier {
  private keys: AppleKey[] = [];
  private expires = 0;
  constructor(private readonly request:typeof fetch=fetch) {}
  async verify(token:string,audience:string,nonce:string):Promise<string> {
    if(!audience)throw new HttpError(503,"Apple web sign-in is not configured yet.");
    try {
      if(token.length>16000)throw Error("token size");
      const parts=token.split(".");if(parts.length!==3)throw Error("token format");
      const header=JSON.parse(Buffer.from(parts[0],"base64url").toString()) as {alg:string;kid:string};
      const claims=JSON.parse(Buffer.from(parts[1],"base64url").toString()) as Record<string,unknown>;
      if(header.alg!=="RS256"||typeof header.kid!=="string")throw Error("algorithm");
      if(Date.now()>=this.expires||!this.keys.some(k=>k.kid===header.kid)) {
        const response=await this.request("https://appleid.apple.com/auth/keys",{signal:AbortSignal.timeout(10000)});
        if(!response.ok)throw new HttpError(503,"Apple sign-in verification is temporarily unavailable.");
        const data=await response.json() as {keys:AppleKey[]};this.keys=data.keys;this.expires=Date.now()+3600000;
      }
      const key=this.keys.find(k=>k.kid===header.kid&&k.kty==="RSA");
      if(!key||!verify("RSA-SHA256",Buffer.from(`${parts[0]}.${parts[1]}`),createPublicKey({key,format:"jwk"}),Buffer.from(parts[2],"base64url")))throw Error("signature");
      const now=Date.now()/1000;
      if(claims.iss!=="https://appleid.apple.com"||claims.aud!==audience||claims.nonce!==nonce||
        typeof claims.exp!=="number"||claims.exp<=now||typeof claims.iat!=="number"||claims.iat>now+60||claims.iat<now-600||
        typeof claims.sub!=="string"||!claims.sub||claims.sub.length>255)throw Error("claims");
      return claims.sub;
    } catch(error) { if(error instanceof HttpError)throw error;throw new HttpError(401,"Apple sign-in expired or invalid. Try again."); }
  }
}
