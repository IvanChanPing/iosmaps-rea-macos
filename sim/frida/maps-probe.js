// maps-probe.js — Frida script loaded by REA (instrument-with-frida) into Apple Maps in the iOS Simulator through
// the Frida Gadget (sim/frida/FridaGadget.config, .github/workflows/sim-frida.yml). First "inject code" probe
// (Claude 2026-12-07, user: "let's inject the code"). Plain Frida 17 core API only — no ObjC bridge (not bundled
// in Frida 17), so Objective-C calls go through objc_msgSend NativeFunctions.
// What it reports (send() messages, captured by REA into its Evidence JSON):
//   modules  — where VectorKit / GeoServices / MapKit / CFNetwork are loaded (path tells which sim runtime build)
//   sym      — whether map-engine C++ function names resolve in THIS build (DebugSymbol), first matches
//   hooked/missing — which hooks went in
//   url      — every NSURLSessionTask resume in Maps: URL + request headers (capped) => are tiles fetched in-process?
//   mode / groundMode / tick — return of CartographicMapEngineConfiguration::resolveMode and StyleLogic::setGroundMode
//              args while the workflow zooms Manhattan 12->19 (changes only, capped)
'use strict';
const t0 = Date.now();
function log(o) { o.t = Date.now() - t0; send(o); }

const want = /VectorKit|GeoServices|MapKit|CFNetwork|^Maps$/;
log({ kind: 'modules', mods: Process.enumerateModules().filter(m => want.test(m.name))
  .map(m => ({ name: m.name, base: m.base.toString(), size: m.size, path: m.path })) });

// ---- Objective-C via the runtime C API (no bridge) ----
const g = n => Module.getGlobalExportByName(n);
const objc_getClass = new NativeFunction(g('objc_getClass'), 'pointer', ['pointer']);
const sel_registerName = new NativeFunction(g('sel_registerName'), 'pointer', ['pointer']);
const class_getInstanceMethod = new NativeFunction(g('class_getInstanceMethod'), 'pointer', ['pointer', 'pointer']);
const method_getImplementation = new NativeFunction(g('method_getImplementation'), 'pointer', ['pointer']);
const msgSend = new NativeFunction(g('objc_msgSend'), 'pointer', ['pointer', 'pointer']);
const selCache = {};
function S(s) { return selCache[s] || (selCache[s] = sel_registerName(Memory.allocUtf8String(s))); }
function call(o, s) { return o.isNull() ? o : msgSend(o, S(s)); }
function str(ns) { if (ns.isNull()) return null; const c = call(ns, 'UTF8String'); return c.isNull() ? null : c.readUtf8String(); }
const hookedImps = new Set();
function hookObjc(cls, selName, cb) {
  const c = objc_getClass(Memory.allocUtf8String(cls));
  if (c.isNull()) { log({ kind: 'missing', cls }); return; }
  const m = class_getInstanceMethod(c, S(selName));
  if (m.isNull()) { log({ kind: 'missing', cls, sel: selName }); return; }
  const imp = method_getImplementation(m);
  if (hookedImps.has(imp.toString())) { log({ kind: 'sameImp', cls, sel: selName }); return; }
  hookedImps.add(imp.toString());
  Interceptor.attach(imp, cb);
  log({ kind: 'hooked', cls, sel: selName, imp: imp.toString() });
}

// ---- tile / network requests made inside Maps ----
let urls = 0;
const onResume = { onEnter(a) {
  if (urls >= 600) return; urls++;
  try {
    const req = call(a[0], 'currentRequest');
    const url = str(call(call(req, 'URL'), 'absoluteString'));
    const hdr = str(call(call(req, 'allHTTPHeaderFields'), 'description'));
    log({ kind: 'url', n: urls, url, hdr: hdr ? hdr.slice(0, 800) : null, tid: Process.getCurrentThreadId() });
  } catch (e) { log({ kind: 'urlerr', e: '' + e }); }
} };
['NSURLSessionTask', '__NSCFURLSessionTask', '__NSCFLocalSessionTask', '__NSCFLocalDataTask'].forEach(c => hookObjc(c, 'resume', onResume));

// ---- map-engine C++ functions (names from the iPhone 24B156 VectorKit; this is the simulator build) ----
const pats = ['*resolveMode*', '*setGroundMode*', '*MapEngine*updateSettings*',
  '*DaVinciCenterLineRoadsRenderLayer*layout*', '*SingleGEOResourceDataRequester*requestDataKeys*',
  '*updateForConfigurationAndMode*'];
const found = {};
for (const p of pats) {
  try {
    const a = DebugSymbol.findFunctionsMatching(p);
    found[p] = a;
    log({ kind: 'sym', p, n: a.length, first: a.slice(0, 6).map(x => DebugSymbol.fromAddress(x).toString()) });
  } catch (e) { log({ kind: 'symerr', p, e: '' + e }); }
}
function first(p) { return (found[p] || [])[0]; }
let lastMode = null, modeCalls = 0;
const rm = first('*resolveMode*');
if (rm) Interceptor.attach(rm, { onLeave(r) { modeCalls++; const v = r.toInt32();
  if (v !== lastMode) { lastMode = v; log({ kind: 'mode', mode: v, calls: modeCalls }); } } });
let gmCalls = 0;
const gm = first('*setGroundMode*');
if (gm) Interceptor.attach(gm, { onEnter(a) { if (gmCalls++ < 50) log({ kind: 'groundMode', a1: a[1].toInt32(), a2: a[2].toInt32() }); } });
let keyCalls = 0;
const rk = first('*SingleGEOResourceDataRequester*requestDataKeys*');
if (rk) Interceptor.attach(rk, { onEnter() { keyCalls++; } });
setInterval(() => log({ kind: 'tick', urls, modeCalls, gmCalls, keyCalls }), 5000);
log({ kind: 'ready' });
