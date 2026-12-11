import { Nutrition } from "./Nutrition";
import { useEffect, useMemo, useRef, useState } from "react";
import { Activity, ArrowLeft, CalendarDays, ChevronRight, CloudUpload, HeartPulse, Link2, LockKeyhole, LogOut, RefreshCw, ShieldCheck, Trash2 } from "lucide-react";
import { metricColor, healthConsentVersion, type AccountEvent, type HealthDashboard, type HealthRecord } from "@robur/core";
import { AnalyticsWorkspace } from "./AnalyticsWorkspace";
import { exampleRecords } from "./example";
import { components, day, groupPoints, number, points, workoutLoad, type Point, type Series } from "./data";

interface GoogleAPI { accounts: { id: { initialize(config: { client_id: string; callback(response: { credential: string }): void }): void; renderButton(element: HTMLElement, config: Record<string, unknown>): void; disableAutoSelect(): void } } }
declare global { interface Window { google?: GoogleAPI } }
const apiBase = (import.meta.env.VITE_API_BASE_URL as string | undefined) ?? "";
const colors = ["#e47935", "#6d9eab", "#c4ab79", "#9a85b6"];

async function request<T>(path: string, token?: string, options: RequestInit = {}): Promise<T> {
  const response = await fetch(`${apiBase}${path}`, { ...options, credentials: apiBase ? "include" : "same-origin", referrerPolicy: "no-referrer", headers: {
    ...(options.body ? { "Content-Type": "application/json" } : {}), ...(token && token!=="cookie" ? { Authorization: `Bearer ${token}` } : {}), ...options.headers
  } });
  if (!response.ok) {
    const payload = await response.json().catch(() => ({})) as { error?: string };
    throw new Error(payload.error ?? "Could not connect to Robur. Please retry.");
  }
  return response.status === 204 ? undefined as T : await response.json() as T;
}

function Brand() { return <a className="brand" href="/"><span className="brandMark"><img src="/robur-mark.svg" alt="" width={32} height={32} /></span><span>Robur<span className="brandSub">Training intelligence</span></span></a>; }
function GoogleSignIn({ clientId, onToken }: { clientId: string; onToken(token: string): void }) {
  const element = useRef<HTMLDivElement>(null);
  const [error, setError] = useState<string>();
  useEffect(() => {
    let active = true;
    function initialize() {
      if (!active || !window.google || !element.current) return;
      window.google.accounts.id.initialize({ client_id: clientId, callback: result => onToken(result.credential) });
      window.google.accounts.id.renderButton(element.current, { theme: "outline", size: "large", text: "signin_with", shape: "pill", width: 260 });
    }
    if (window.google) initialize();
    else {
      let script = document.querySelector<HTMLScriptElement>("script[data-google-identity]");
      if (!script) {
        script = document.createElement("script"); script.src = "https://accounts.google.com/gsi/client"; script.async = true; script.dataset.googleIdentity = "true"; document.head.append(script);
      }
      script.addEventListener("load", initialize);
      script.addEventListener("error", () => setError("Google sign-in could not load. Check your connection and try again."));
    }
    return () => { active = false; };
  }, [clientId, onToken]);
  return <><div ref={element} className="googleSignIn" />{error && <p role="alert">{error}</p>}</>;
}

import { TrainingReport, TrainingRecommendations } from "./TrainingReport";
import { AppleSignIn } from "./AppleSignIn";
import { AccountHub } from "./AccountHub";
import { AccountTraining, type PlanSeed } from "./AccountTraining";
import { OverviewDashboard } from "./OverviewDashboard";
import type { MuscleName } from "./overview";

function App() {
  const [events,setEvents] = useState<AccountEvent[]>([]);
  const [planSeed,setPlanSeed] = useState<PlanSeed>();
  const connectionState = new URLSearchParams(window.location.search).get("state");
  const connecting = window.location.pathname === "/connect" && /^[0-9a-f-]{36}$/i.test(connectionState??"");
  const [token, setToken] = useState<string>();
  const [example, setExample] = useState(false);
  const [exploring,setExploring] = useState(false);
  const [reporting,setReporting] = useState(false);
  const [exampleExploring,setExampleExploring] = useState(false);
  const [plannerOpen,setPlannerOpen] = useState(false);
  const demonstration=useMemo(()=>exampleRecords(),[]);
  const [config, setConfig] = useState<{ googleWebClientId: string | null; appleWebClientId?: string | null; managedAccounts?:boolean; signInUrl?:string|null }>();
  const [dashboard, setDashboard] = useState<HealthDashboard>();
  const [days, setDays] = useState("90");
  const [grain, setGrain] = useState<"day" | "week" | "month">("day");
  const [selectedDate, setSelectedDate] = useState<string>();
  const [error, setError] = useState<string>();
  const [loading, setLoading] = useState(false);
  const [busy, setBusy] = useState(false);
  const [refresh, setRefresh] = useState(0);
  const [pairing, setPairing] = useState<{ code: string; expiresAt: string }>();
  const [showAccount,setShowAccount] = useState(()=>new URLSearchParams(location.search).get("account")==="briefing");
  const [showSettings, setShowSettings] = useState(false);
  const [deleteText, setDeleteText] = useState("");
  const [deleting, setDeleting] = useState(false);
  const [detailed, setDetailed] = useState(false);
  const [reviews, setReviews] = useState(false);
  const isPrivacy = window.location.pathname === "/privacy";
  useEffect(() => { if (!isPrivacy) void request<{ googleWebClientId: string | null; appleWebClientId?: string | null; managedAccounts?:boolean; signInUrl?:string|null }>("/api/config").then(setConfig).catch(e => setError((e as Error).message)); }, [isPrivacy]);
  useEffect(()=>{
    if(token||isPrivacy)return;
    const controller=new AbortController();
    void request<{authenticated:boolean}>("/api/auth/session",undefined,{signal:controller.signal}).then(result=>{if(result.authenticated&&!controller.signal.aborted)setToken("cookie");}).catch(()=>{});
    return()=>controller.abort();
  },[token,isPrivacy]);
  useEffect(() => {
    if (!token) return;
    const controller = new AbortController();
    setLoading(true); setError(undefined);
    void request<HealthDashboard>(`/api/health/dashboard?days=${days}`, token, { signal: controller.signal }).then(result => {
      setDashboard(result); setDetailed(result.consent?.detailedSamples ?? false); setReviews(result.consent?.workoutReviews ?? false);
    }).catch(e => { if (!controller.signal.aborted) setError((e as Error).message); }).finally(() => { if (!controller.signal.aborted) setLoading(false); });
    return () => controller.abort();
  }, [token, days, refresh]);
  useEffect(() => {
    if(!token || connecting) return;
    const controller = new AbortController();
    const load = () => {
      if(document.visibilityState === "hidden") return;
      void request<{events:AccountEvent[]}>("/api/account/events",token,{signal:controller.signal}).then(r=>setEvents(r.events)).catch(e=>{if(!controller.signal.aborted)setError((e as Error).message);});
      setRefresh(v=>v+1);
    };
    load(); const timer=window.setInterval(load,30000); window.addEventListener("focus",load);
    return ()=>{controller.abort();window.clearInterval(timer);window.removeEventListener("focus",load);};
  },[token,connecting]);
  async function saveEvent(event:AccountEvent) {
    setBusy(true);setError(undefined);
    try {const result=await request<{events:AccountEvent[]}>("/api/account/events",token,{method:"POST",body:JSON.stringify({events:[event]})});setEvents(result.events);setRefresh(value=>value+1);}
    catch(error){setError((error as Error).message);throw error;}
    finally{setBusy(false);}
  }
  function planMuscle(muscle:MuscleName) {
    setPlannerOpen(true);
    setPlanSeed({muscle,request:Date.now()});
    window.requestAnimationFrame(()=>document.getElementById("training-schedule")?.scrollIntoView({behavior:window.matchMedia("(prefers-reduced-motion: reduce)").matches?"instant":"smooth",block:"start"}));
  }
  const records = useMemo(()=>{
    const reviews=new Map(events.filter(e=>e.kind==="review"&&!e.deleted).map(e=>[e.id.toUpperCase(),e.data]));
    return (dashboard?.records??[]).map(record=>record.kind==="workout"&&reviews.has(record.id.toUpperCase())?{...record,data:{...record.data,review:reviews.get(record.id.toUpperCase())!}}:record);
  },[dashboard,events]);
  const scores = records.filter(record => record.kind === "score");
  const latest = scores[scores.length-1];
  const selectedScore = scores.filter(record => !selectedDate || day(record) <= selectedDate).at(-1);
  const selectedDaily = records.filter(record => record.kind === "daily" && day(record) === (selectedDate ?? day(latest ?? records.at(-1) ?? { observedAt: new Date().toISOString(), data: {} } as HealthRecord))).at(-1);
  async function act(action: () => Promise<unknown>) {
    setBusy(true); setError(undefined);
    try { await action(); setRefresh(value => value + 1); } catch (e) { setError((e as Error).message); } finally { setBusy(false); }
  }
  function clearSession() { setShowAccount(false); setShowSettings(false); setToken(undefined); setDashboard(undefined); setEvents([]); setPlanSeed(undefined); setPlannerOpen(false); setExploring(false); setReporting(false); setPairing(undefined); setSelectedDate(undefined); window.google?.accounts.id.disableAutoSelect(); }
  async function signOut(){try{await request("/api/auth/logout",token,{method:"POST"});clearSession();}catch(error){setError((error as Error).message);}}
  if(connecting) return <div className="appShell"><header className="topbar"><Brand/></header><main><section className="welcome panel"><p className="eyebrow">Your Robur account</p><h1>Connect your devices.</h1><p>Sign in with the account you use on the web. Return to Robur to sync your training schedule and approved workout reviews.</p>{!token?(config?.managedAccounts?<a className="primarySignIn" href={(config.signInUrl??"/api/auth/oidc/start")+"?connect="+encodeURIComponent(connectionState!)}>Sign in to Robur</a>:config?.googleWebClientId?<GoogleSignIn clientId={config.googleWebClientId} onToken={setToken}/>:<p>Loading sign-in…</p>):<button disabled={busy} onClick={()=>void act(async()=>{
    const result=await request<{code:string}>("/api/pairings",token,{method:"POST"});
    window.location.assign(`robur://account?code=${encodeURIComponent(result.code)}&state=${encodeURIComponent(connectionState!)}`);
  })}>Continue to Robur</button>}{!token && !config?.managedAccounts && config?.appleWebClientId && <AppleSignIn clientId={config.appleWebClientId} onToken={setToken}/>}{error&&<p role="alert">{error}</p>}</section></main></div>;
  if (isPrivacy) return <PrivacyPage />;
  return <div className={`appShell ${token||example?"workspaceShell":""}`}>
    <header className="topbar"><Brand /><div className="topbarActions"><a href="/privacy" className="quietLink"><ShieldCheck size={16} />Privacy</a>{token && <button className="iconButton" onClick={()=>void signOut()} aria-label="Sign out"><LogOut size={18} /></button>}</div></header>
    <main>
      {!token ? <><section className={example ? "welcome panel demoCompact" : "welcome panel"}><div className="eyebrow"><LockKeyhole size={16} />Private by choice</div><h1>Your health.<br /><span>Read your signals.</span></h1><p>A clear view of fitness, recovery and the training that connects them. Bring the Apple Health information you choose, follow your progress and plan your next move.</p>
        {config?.managedAccounts&&<a className="primarySignIn" href={config.signInUrl??"/api/auth/oidc/start"}>Sign in to Robur</a>}
        {!config?.managedAccounts && (config?.googleWebClientId ? <GoogleSignIn clientId={config.googleWebClientId} onToken={setToken} /> : <div className="setupNotice"><strong>{config ? "Sign-in setup is pending" : "Connecting…"}</strong><p>{config ? "The deployment needs a Google web OAuth client before accounts can connect. Health uploads remain locked." : "Checking the secure connection."}</p></div>)}
        {!config?.managedAccounts && config?.appleWebClientId && <AppleSignIn clientId={config.appleWebClientId} onToken={setToken}/>}
        <button onClick={()=>setExample(value=>!value)}>{example ? "Close analytics example" : "Explore analytics with example data"}</button><div className="welcomeFacts"><span><ShieldCheck size={17} />No public health profiles</span><span><HeartPulse size={17} />Apple Health stays in your control</span><span><CloudUpload size={17} />Upload only when you choose</span></div>
      </section>{example && <section className="exampleWorkspace"><p className="exampleNotice"><strong>Synthetic example — not your Health data.</strong> Generated locally, never uploaded.</p><OverviewDashboard records={demonstration} synthetic/><details className="deepExplorer" onToggle={event=>setExampleExploring(event.currentTarget.open)}><summary>Advanced signal studies</summary>{exampleExploring&&<AnalyticsWorkspace records={demonstration} selectedDate={selectedDate} onSelect={setSelectedDate}/>}</details></section>}</> : <>
        <section className="dashboardIntro"><div><p className="eyebrow">Your private dashboard</p><h1>Signal workspace</h1><p>{dashboard?.lastSyncedAt ? `Last upload ${new Date(dashboard.lastSyncedAt).toLocaleString()}` : "Connect Robur to bring your approved Health history here."}</p></div><div className="actions"><label className="overviewRange">History<select value={days} onChange={e=>{setDays(e.target.value);setSelectedDate(undefined);}}><option value="30">30 days</option><option value="90">90 days</option><option value="365">1 year</option><option value="all">All uploaded</option></select></label><button onClick={() => void act(async () => setPairing(await request("/api/pairings", token, { method: "POST" })))} disabled={busy}><Link2 size={17} />Connect device</button><button className="iconButton" onClick={() => setRefresh(value => value+1)} aria-label="Refresh dashboard" disabled={loading}><RefreshCw size={17} className={loading ? "spinning" : ""} /></button><button onClick={() => setShowAccount(true)}>Account</button></div></section>
        {loading&&<p className="refreshIndicator" role="status">Refreshing your private Health summaries… {records.length>0?"Your previous readings remain visible.":""}</p>}
        <OverviewDashboard records={records} onPlanMuscle={planMuscle} range={days} onRangeChange={value=>{setDays(value);setSelectedDate(undefined);}}/>
        <Nutrition records={records}/><details className="planningDrawer" open={plannerOpen} onToggle={event=>setPlannerOpen(event.currentTarget.open)}><summary>Schedule & training guidance</summary>{plannerOpen&&<><AccountTraining events={events} onSave={saveEvent} busy={busy} seed={planSeed}/><TrainingRecommendations records={records}/></>}</details>
        <details className="deepExplorer" onToggle={event=>setExploring(event.currentTarget.open)}><summary>Explore signals, relationships & original readings</summary>{exploring&&<section className="panel chartPanel">
          <div className="panelHeading"><div><p className="eyebrow">Your shared timeline</p><h2>Your health, in one view.</h2></div>
            <div className="controls"><label>Range<select value={days} onChange={e=>{setDays(e.target.value);setSelectedDate(undefined);}}><option value="30">30 days</option><option value="90">90 days</option><option value="365">1 year</option><option value="all">All uploaded</option></select></label><label>Period<select value={grain} onChange={e=>setGrain(e.target.value as typeof grain)}><option value="day">Daily</option><option value="week">Weekly</option><option value="month">Monthly</option></select></label></div>
          </div>
          <AnalyticsWorkspace records={records} selectedDate={selectedDate} onSelect={setSelectedDate} grain={grain}/>
          {dashboard?.truncated && <p className="notice">Showing the latest 10,000 summaries. Choose a shorter range to inspect every record in that range.</p>}
        </section>}</details>
        <details className="secondaryWorkspace" onToggle={event=>setReporting(event.currentTarget.open)}><summary>Detailed reports, scores & recorded workouts</summary>{reporting&&<>
        <section className="scoreSummary" aria-label="Current scores">
          <Score label="Recovery & readiness" value={number(latest?.data.recovery)} detail="One combined daily recovery score" />
          <Score label="Fitness progress" value={number(latest?.data.fitness)} detail="Longer-term personal fitness trend" />
          <div className="metricSummary"><span>Dataset</span><strong>{Object.values(dashboard?.counts ?? {}).reduce((sum,count)=>sum+(count??0),0).toLocaleString()}</strong><small>records you chose to upload</small></div>
          <div className="metricSummary"><span>Coverage</span><strong>{dashboard?.counts.daily ?? 0}<small> days</small></strong><small>{dashboard?.counts.workout ?? 0} workouts · {dashboard?.counts.fitness ?? 0} fitness readings</small></div>
        </section>
        <TrainingReport records={records} events={events}/>
        <div className="detailGrid"><section className="panel"><div className="panelHeading"><div><p className="eyebrow">What builds the score</p><h2>{selectedScore ? new Date(`${day(selectedScore)}T12:00:00`).toLocaleDateString(undefined,{dateStyle:"medium"}) : "Waiting for a recovery score"}</h2></div><HeartPulse size={23} /></div><ComponentBreakdown record={selectedScore} />
          <p className="chartFootnote">Methodology: {typeof selectedScore?.data.methodologyVersion === "string" ? selectedScore.data.methodologyVersion : "Not uploaded"}. This is a transparent Robur estimate, not a diagnostic or an injury prediction.</p></section>
          <section className="panel"><div className="panelHeading"><div><p className="eyebrow">Selected period</p><h2>{selectedDate ? new Date(`${selectedDate}T12:00:00`).toLocaleDateString(undefined,{dateStyle:"medium"}) : "Latest readings"}</h2></div><CalendarDays size={22} /></div><dl className="readingList">{[["Sleep", "sleepMinutes", "min"],["HRV · SDNN","hrv","ms"],["Resting HR","restingHR","bpm"],["Steps","steps","steps"],["Exercise","exerciseMinutes","min"],["Weight","weightKg","kg"]].map(([label,key,unit])=><div key={key}><dt>{label}</dt><dd>{number(selectedDaily?.data[key])?.toLocaleString(undefined,{maximumFractionDigits:1}) ?? "—"}<small> {unit}</small></dd></div>)}</dl></section></div>
        <section className="panel"><div className="panelHeading"><div><p className="eyebrow">Recorded training</p><h2>Workouts in context</h2></div><Activity size={23} /></div><div className="workoutTable">{records.filter(record=>record.kind==="workout" && (!selectedDate || day(record)===selectedDate)).slice(-30).reverse().map(record=><div className="workoutRow" key={record.id}><span className="workoutIcon"><Activity size={19} /></span><div><strong>{String(record.data.title ?? record.data.activity ?? "Workout")}</strong><small>{new Date(record.observedAt).toLocaleString()}</small></div><span>{number(record.data.minutes)?.toFixed(0) ?? "—"} min</span><span>{number(record.data.appleEffort)?.toFixed(1) ?? "—"}<small> /10 Apple effort</small></span></div>)}{!records.some(record=>record.kind==="workout" && (!selectedDate || day(record)===selectedDate)) && <p className="muted">No workouts uploaded for this selection.</p>}</div>{selectedDate && <button className="textButton" onClick={()=>setSelectedDate(undefined)}>Clear date selection</button>}</section>
        </>}</details>
      </>}
      {error && <div className="errorBanner" role="alert">{error}<button onClick={()=>setError(undefined)} aria-label="Dismiss error">×</button></div>}
      {pairing && <div className="modalBackdrop"><section className="modal panel" role="dialog" aria-modal="true" aria-labelledby="pair-title"><p className="eyebrow">Connect Robur</p><h2 id="pair-title">Your one-use pairing code</h2><p>In Robur, open Settings → Cloud sync. Enter this website address and the code below. Then choose what to share and upload.</p><code className="pairCode">{pairing.code.slice(0,5)} {pairing.code.slice(5)}</code><p className="muted">Expires {new Date(pairing.expiresAt).toLocaleTimeString()} · This code grants a device access to your account. Keep it private.</p><button onClick={()=>setPairing(undefined)}>Done</button></section></div>}
      {showAccount&&token&&<AccountHub token={token} managed={config?.managedAccounts??false} onClose={()=>setShowAccount(false)} onSignedOut={clearSession} onDataControls={()=>{setShowAccount(false);setShowSettings(true);}}/>}
      {showSettings && <div className="modalBackdrop"><section className="modal panel" role="dialog" aria-modal="true" aria-labelledby="controls-title"><div className="panelHeading"><h2 id="controls-title">Your data controls</h2><button className="iconButton" onClick={()=>setShowSettings(false)} aria-label="Close data controls">×</button></div><p>Sync is optional. Pausing stops new uploads; previously uploaded data remains until you delete it.</p>{!config?.managedAccounts && config?.appleWebClientId && <AppleSignIn clientId={config.appleWebClientId} token={token} link onToken={setToken}/>}<label className="checkRow"><input type="checkbox" checked={detailed} onChange={e=>setDetailed(e.target.checked)} />Allow detailed Health samples, including workout heart-rate observations</label><label className="checkRow"><input type="checkbox" checked={reviews} onChange={e=>setReviews(e.target.checked)} />Allow workout reviews, muscle tags and notes</label><div className="actions"><button disabled={busy} onClick={()=>void act(()=>request("/api/health/consent",token,{method:"POST",body:JSON.stringify({version:healthConsentVersion,detailedSamples:detailed,workoutReviews:reviews})}))}>Enable / update sync consent</button><button disabled={busy} onClick={()=>void act(()=>request("/api/health/consent",token,{method:"DELETE"}))}>Pause uploads</button></div><p className="muted">Current permission: {dashboard?.consent ? "enabled" : "paused"}. Changing categories does not erase data already uploaded. <a href="/privacy">Read the privacy details.</a></p><hr/><button className="danger textButton" onClick={()=>setDeleting(value=>!value)}><Trash2 size={16}/>Delete all cloud health data</button>{deleting && <div className="deleteConfirm"><p>This deletes your cloud Health records and disconnects all paired devices. Apple Health and on-device records are unchanged. Database backups expire according to the published retention period.</p><label>Type DELETE<input value={deleteText} onChange={e=>setDeleteText(e.target.value)} autoComplete="off" /></label><button className="danger" disabled={deleteText!=="DELETE" || busy} onClick={()=>void act(async()=>{await request("/api/health/data",token,{method:"DELETE"});setDeleteText("");setDeleting(false);clearSession();})}>Permanently delete cloud data</button></div>}</section></div>}
    </main><footer><span>Robur · Health and training, connected.</span><a href="/privacy">Privacy & data controls<ChevronRight size={14}/></a></footer>
  </div>;
}

function Score({ label, value, detail }: { label: string; value?: number; detail: string }) { return <div className="metricSummary"><span>{label}</span><strong>{value===undefined ? "—" : Math.round(value)}<small>{value===undefined ? "" : " /100"}</small></strong><small>{detail}</small></div>; }
function ComponentBreakdown({ record }: { record?: HealthRecord }) {
  const values=components(record);
  if(!values.length)return <p className="muted">Upload a recovery analysis from Robur to see its actual contributing factors, weights and baseline coverage.</p>;
  return <div className="components">{values.map((part,index)=>{const value=number(part.value)??number(part.score),weight=number(part.effectiveWeight)??number(part.weight);return <div className="component" key={String(part.id??part.title??index)}><div><strong>{String(part.title??part.id??"Component")}</strong><span>{value===undefined?"Unavailable":`${Math.round(value)}/100`}{weight!==undefined?` · ${Math.round(weight*(weight<=1?100:1))}% weight`:""}</span></div><div className="componentTrack"><span style={{width:`${value??0}%`}}/></div>{(part.current!==undefined||part.baseline!==undefined)&&<p>Observed {String(part.current??"—")} {String(part.unit??"")} · baseline {String(part.baseline??"—")}</p>}{typeof part.explanation==="string"&&<p>{part.explanation}</p>}</div>;})}</div>;
}
function PrivacyPage() { return <div className="appShell"><header className="topbar"><Brand/><a className="quietLink" href="/"><ArrowLeft size={16}/>Dashboard</a></header><main className="privacyPage panel"><p className="eyebrow">Privacy & data controls</p><h1>Health data stays yours.</h1><p>Robur works on your Apple devices without cloud sync. Cloud storage is optional and starts only after you connect a device, review the data categories and give consent. This dashboard has no public health profiles.</p><h2>What you can choose to upload</h2><p>Daily Health summaries such as sleep, heart-rate variability (SDNN), resting heart rate, steps, movement, cardio fitness body measurements and optional daily nutrition totals; recorded workouts and Apple effort; and versioned Robur recovery/fitness analyses with their component breakdown. A separate choice controls detailed samples such as workout heart-rate observations. Another separate choice controls workout muscle tags and free-text reviews.</p><p>Medical ID, emergency contacts, blood type and clinical records are not included in the standard sync. GPS routes stay on your Apple device and are not uploaded to this website. Saved gym locations are not uploaded. Health access remains controlled in Apple Health.</p><h2>Storage and account access</h2><p>Selected data is sent over HTTPS to Robur’s Google Cloud service and PostgreSQL database in the configured European region. Your records are isolated by your signed-in account. Robur’s dedicated Keycloak service manages account identity, passwords and optional two-step sign-in in a separate identity database. Google and Apple remain supported account identities. The Health database stores a stable account identifier, your chosen display name and time zone; it does not store your password. Paired devices use revocable device credentials stored as hashes on the server.</p><p>Health data is used to provide your private Robur health and training features. It is not sold, used for advertising or sent to third-party AI services. This website has no advertising or analytics trackers. Google provides sign-in and infrastructure processing; Apple processes Apple ID sign-in when selected. Training plans and opted-in reviews sync across signed-in devices while open.</p><h2>Pause, delete or disconnect</h2><p>Pause uploads in Data controls or turn off sync in Robur to stop new uploads. Pausing and removing a category do not erase records already uploaded. Delete cloud health data from Data controls to remove the active cloud Health dataset, account training plans, reviews and linked identities, and revoke every paired device credential. Your original Apple Health and device-local records are unchanged. This cloud data control does not delete your separate Keycloak sign-in identity; contact support for complete identity deletion.</p><p>Database backups may retain deleted data until the configured backup retention period expires. Restored backups must reapply deletion records before access is reopened. Do not treat active-database deletion as immediate erasure from all backups.</p><h2>Data quality and scores</h2><p>Cloud charts display the data and algorithm version uploaded from Robur. Missing Health readings remain missing. Recovery and fitness scores are transparent wellness estimates, not clinical measurements, diagnoses or predictions of injury. Changes in wearable coverage, permissions or measurement conditions affect comparability.</p><p>For account or data questions, contact <a href="mailto:support@robur.fit">support@robur.fit</a>.</p></main></div>; }
export default App;
