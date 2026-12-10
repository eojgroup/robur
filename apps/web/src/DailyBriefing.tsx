import { useEffect, useState } from "react";

interface Settings {enabled:boolean;email:string|null;verified:boolean;timeZone:string}
export function DailyBriefing({token}:{token:string}) {
  const [settings,setSettings]=useState<Settings>(),[enabled,setEnabled]=useState(false),[busy,setBusy]=useState(false);
  const [error,setError]=useState<string>(),[status,setStatus]=useState<string>(),[preview,setPreview]=useState<string>();
  async function request<T>(suffix="",body?:unknown):Promise<T> {
    const response=await fetch("/api/account/briefing"+suffix,{method:body?"POST":"GET",credentials:"same-origin",headers:{...(token!=="cookie"?{Authorization:`Bearer ${token}`}:{ }),...(body?{"Content-Type":"application/json"}:{})},body:body?JSON.stringify(body):undefined});
    if(!response.ok){const result=await response.json().catch(()=>({})) as {error?:string};throw Error(result.error??"Could not load briefing settings.");}
    return response.json() as Promise<T>;
  }
  useEffect(()=>{void request<Settings>().then(value=>{setSettings(value);setEnabled(value.enabled);}).catch(e=>setError((e as Error).message));},[token]);
  async function act(work:()=>Promise<void>){setBusy(true);setError(undefined);try{await work();}catch(e){setError((e as Error).message);}finally{setBusy(false);}}
  return <section><h3>Daily briefing</h3><p className="muted">08:00 in {settings?.timeZone??"your account timezone"}. Today’s plan, seven-day training changes, latest synced recovery signals and data freshness.</p>
    <label><input type="checkbox" checked={enabled} disabled={!settings?.verified||busy} onChange={e=>setEnabled(e.target.checked)}/> Email my daily briefing, including the Health summaries I have shared with Robur</label>
    <p className="muted">{settings?.verified?`Delivered to ${settings.email}. Change timezone in your profile above.`:"Sign in again with a verified Robur account email to enable delivery."} Every email includes an unsubscribe link.</p>
    <div className="sessionShortcuts"><button disabled={!settings||busy} onClick={()=>void act(async()=>{setSettings(await request<Settings>("",{enabled}));setStatus(enabled?"Daily briefing enabled.":"Daily briefing disabled.");})}>Save email preference</button><button disabled={busy} onClick={()=>void act(async()=>{setPreview((await request<{text:string}>("/preview")).text);})}>Preview briefing</button></div>
    {preview&&<details open><summary>Briefing preview</summary><pre style={{whiteSpace:"pre-wrap",fontSize:"0.85rem"}}>{preview}</pre></details>}
    {status&&<p role="status">{status}</p>}{error&&<p role="alert" className="danger">{error}</p>}
  </section>;
}
