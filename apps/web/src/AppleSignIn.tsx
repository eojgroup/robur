import { useEffect, useState } from "react";
interface AppleAPI { auth:{init(config:Record<string,unknown>):void;signIn():Promise<{authorization:{id_token:string;state:string}}>}}
declare global { interface Window { AppleID?:AppleAPI } }
export function AppleSignIn({clientId,token,onToken,link=false}:{clientId:string;token?:string;onToken(token:string):void;link?:boolean}) {
 const [ready,setReady]=useState(!!window.AppleID),[error,setError]=useState<string>(),[busy,setBusy]=useState(false);
 const [challenge,setChallenge]=useState<{nonce:string;hash:string;state:string}>();
 useEffect(()=>{
  let active=true;
  let script=document.querySelector<HTMLScriptElement>("script[data-apple-identity]");
  const loaded=()=>{if(active)setReady(true);};const failed=()=>{if(active)setError("Apple sign-in could not load. Retry when connected.");};
  if(!window.AppleID){if(!script){script=document.createElement("script");script.src="https://appleid.cdn-apple.com/appleauth/static/jsapi/appleid/1/en_US/appleid.auth.js";script.async=true;script.dataset.appleIdentity="true";document.head.append(script);}script.addEventListener("load",loaded);script.addEventListener("error",failed);}
  void fetch("/api/auth/apple/challenge",{method:"POST"}).then(async r=>{if(!r.ok)throw Error("Apple sign-in is temporarily unavailable.");return await r.json() as {nonce:string};}).then(async({nonce})=>{
   const digest=await crypto.subtle.digest("SHA-256",new TextEncoder().encode(nonce));
   if(active)setChallenge({nonce,hash:[...new Uint8Array(digest)].map(v=>v.toString(16).padStart(2,"0")).join(""),state:crypto.randomUUID()});
  }).catch(e=>{if(active)setError((e as Error).message);});
  return()=>{active=false;script?.removeEventListener("load",loaded);script?.removeEventListener("error",failed);};
 },[]);
 async function signIn(){
  if(!challenge||!window.AppleID)return;
  setBusy(true);setError(undefined);
  try {
   window.AppleID.auth.init({clientId,scope:"email",redirectURI:`${window.location.origin}/auth/apple/callback`,state:challenge.state,nonce:challenge.hash,usePopup:true});
   const result=await window.AppleID.auth.signIn();
   if(result.authorization.state!==challenge.state)throw Error("Apple sign-in state mismatch. Reload and retry.");
   const response=await fetch("/api/auth/apple/session",{method:"POST",headers:{"Content-Type":"application/json",...(link&&token&&token!=="cookie"?{Authorization:`Bearer ${token}`}:{})},body:JSON.stringify({identityToken:result.authorization.id_token,nonce:challenge.nonce,platform:"web",link})});
   const data=await response.json() as {deviceToken?:string;error?:string};
   if(!response.ok||!data.deviceToken)throw Error(data.error??"Apple sign-in failed. Reload and retry.");
   onToken(data.deviceToken);
  } catch(e){setError(e instanceof Error?e.message:"Apple sign-in cancelled or unavailable. Try again.");}finally{setBusy(false);}
 }
 return <div className="appleSignIn"><button className="appleSignInButton" disabled={!ready||!challenge||busy} onClick={()=>void signIn()}>{link?"Link Apple ID":"Sign in with Apple"}</button>{error&&<p role="alert">{error}</p>}</div>;
}
