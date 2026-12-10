// internals.js — "what is iOS Maps actually doing" probe (Claude 2026-12-10; user: see what its GPU was doing, what its
// CPU was doing, where it was storing each tile and how it was unpacking it). Loaded into Apple Maps in the iOS Simulator
// through the Frida Gadget (.github/workflows/sim-internals.yml), attached by REA instrument-with-frida. Plain Frida 17 core
// API (no ObjC bridge; Objective-C goes through the runtime C functions), same style as maps-probe.js.
// Every 2 s it sends one 'win' message:
//   GPU memory  — Metal buffers created / freed (count, bytes, size histogram, creating thread), live buffer bytes, heaps,
//                 textures (approx bytes = width x height x 4); hooks the device/heap/buffer classes Maps really uses.
//   tile work   — calls and time spent in VectorKit tile functions whose names resolve in this simulator build
//                 (tile data constructors/destructors, decoders, ribbon builders, style updates, cache purge).
// Once at start: 'modules' (where VectorKit/GeoServices load from) and 'sym' (which names resolved, first matches).
'use strict';
const t0 = Date.now();
function log(o) { o.t = Date.now() - t0; send(o); }
const g = n => Module.getGlobalExportByName(n);
const nf = (n, r, a) => new NativeFunction(g(n), r, a);

log({ kind: 'modules', mods: Process.enumerateModules().filter(m => /VectorKit|GeoServices|Metal|MTLSim|^Maps$/.test(m.name))
  .map(m => ({ name: m.name, base: m.base.toString(), size: m.size, path: m.path })) });

// ---- Objective-C runtime (C API) ----
const sel_registerName = nf('sel_registerName', 'pointer', ['pointer']);
const class_getInstanceMethod = nf('class_getInstanceMethod', 'pointer', ['pointer', 'pointer']);
const method_getImplementation = nf('method_getImplementation', 'pointer', ['pointer']);
const object_getClass = nf('object_getClass', 'pointer', ['pointer']);
const class_getName = nf('class_getName', 'pointer', ['pointer']);
const msgSendU = nf('objc_msgSend', 'uint64', ['pointer', 'pointer']);   // NSUInteger getters
const selCache = {};
function S(s) { return selCache[s] || (selCache[s] = sel_registerName(Memory.allocUtf8String(s))); }
function clsName(c) { return c.isNull() ? null : class_getName(c).readUtf8String(); }
const hookedImps = new Set();
function hookSel(cls, sel, cb) {   // hooks the implementation objects of `cls` really run (once per implementation)
  const m = class_getInstanceMethod(cls, S(sel));
  if (m.isNull()) { log({ kind: 'missing', cls: clsName(cls), sel }); return; }
  const imp = method_getImplementation(m);
  if (hookedImps.has(imp.toString())) return;
  hookedImps.add(imp.toString());
  Interceptor.attach(imp, cb);
  log({ kind: 'hooked', cls: clsName(cls), sel, imp: imp.toString() });
}

// ---- per-window counters ----
const threadNames = {};
function refreshThreads() { try { for (const t of Process.enumerateThreads()) threadNames[t.id] = t.name || ('tid' + t.id); } catch (e) {} }
function tname() { const id = Process.getCurrentThreadId(); if (!(id in threadNames)) refreshThreads(); return threadNames[id] || ('tid' + id); }
function bucket(n) {
  if (n <= 4096) return '<=4K';
  if (n <= 65536) return '<=64K';
  if (n <= 262144) return '<=256K';
  if (n <= 1048576) return '<=1M';
  if (n <= 4194304) return '<=4M';
  return '>4M';
}
function fresh() { return { bufN: 0, bufB: 0, heapBufN: 0, heapBufB: 0, freeN: 0, freeB: 0, texN: 0, texB: 0, heapN: 0, heapB: 0,
  hist: {}, byThread: {}, fn: {} }; }
let win = fresh();
const live = new Map();   // buffer -> bytes
let liveBytes = 0;
function addThread(bytes) { const n = tname(); const e = win.byThread[n] || (win.byThread[n] = [0, 0]); e[0]++; e[1] += bytes; }

// ---- Metal: device -> buffers / heaps / textures ----
const hookedDealloc = new Set();
function trackBuffer(buf, bytes, fromHeap) {
  if (buf.isNull()) return;
  const k = buf.toString();
  if (!live.has(k)) { live.set(k, bytes); liveBytes += bytes; }
  if (fromHeap) { win.heapBufN++; win.heapBufB += bytes; } else { win.bufN++; win.bufB += bytes; }
  win.hist[bucket(bytes)] = (win.hist[bucket(bytes)] || 0) + 1;
  addThread(bytes);
  const cls = object_getClass(buf);
  const name = clsName(cls);
  if (!hookedDealloc.has(name)) {
    hookedDealloc.add(name);
    hookSel(cls, 'dealloc', { onEnter(a) {
      const key = a[0].toString(); const b = live.get(key);
      if (b !== undefined) { live.delete(key); liveBytes -= b; win.freeN++; win.freeB += b; }
    } });
  }
}
const bufferSels = [['newBufferWithLength:options:', 2], ['newBufferWithBytes:length:options:', 3],
  ['newBufferWithBytesNoCopy:length:options:deallocator:', 3]];
function hookBufferMaker(cls, fromHeap) {
  for (const [sel, idx] of bufferSels) {
    if (fromHeap && sel !== 'newBufferWithLength:options:') continue;
    hookSel(cls, sel, { onEnter(a) { this.len = a[idx].toString(); }, onLeave(r) { trackBuffer(r, Number(this.len), fromHeap); } });
  }
}
try {
  const dev = nf('MTLCreateSystemDefaultDevice', 'pointer', [])();
  const devCls = object_getClass(dev);
  log({ kind: 'device', cls: clsName(devCls) });
  hookBufferMaker(devCls, false);
  hookSel(devCls, 'newTextureWithDescriptor:', { onEnter(a) {
    const w = Number(msgSendU(a[2], S('width'))), h = Number(msgSendU(a[2], S('height')));
    win.texN++; win.texB += w * h * 4; } });
  const heapClasses = new Set();
  hookSel(devCls, 'newHeapWithDescriptor:', {
    onEnter(a) { this.size = Number(msgSendU(a[2], S('size'))); },
    onLeave(r) {
      win.heapN++; win.heapB += this.size;
      if (r.isNull()) return;
      const hc = object_getClass(r); const name = clsName(hc);
      if (!heapClasses.has(name)) { heapClasses.add(name); hookBufferMaker(hc, true); }
    } });
} catch (e) { log({ kind: 'metalerr', e: '' + e }); }

// ---- VectorKit tile functions (names resolve only if this simulator build keeps them) ----
const mach_absolute_time = nf('mach_absolute_time', 'uint64', []);
const tb = Memory.alloc(8);
nf('mach_timebase_info', 'int', ['pointer'])(tb);
const tickNs = tb.readU32() / tb.add(4).readU32();
const fnPats = {
  purge: '*World*purge*', roadTile: '*RoadTileData*', polygonTile: '*PolygonTileData*', readDaVinci: '*readDaVinci*',
  vmp4: '*VMP4*', ribbons: '*BuildRibbons*', updateStyles: '*PolygonRenderLayer*updateStyles*', lru: '*MarkedLRUCache*',
  tileDecode: '*decodeTile*', resourceFetch: '*TiledGEOResourceFetcher*',
};
const PER_PATTERN = 12;
for (const [key, pat] of Object.entries(fnPats)) {
  let addrs = [];
  try { addrs = DebugSymbol.findFunctionsMatching(pat); } catch (e) { log({ kind: 'symerr', key, pat, e: '' + e }); continue; }
  const names = addrs.slice(0, 40).map(x => DebugSymbol.fromAddress(x).name);
  log({ kind: 'sym', key, pat, n: addrs.length, names });
  for (const addr of addrs.slice(0, PER_PATTERN)) {
    const name = DebugSymbol.fromAddress(addr).name || addr.toString();
    const short = name.length > 120 ? name.slice(0, 120) : name;
    try {
      Interceptor.attach(addr, {
        onEnter() { this.t = mach_absolute_time(); },
        onLeave() {
          const ns = Number(mach_absolute_time() - this.t) * tickNs;
          const e = win.fn[short] || (win.fn[short] = [0, 0, key]);
          e[0]++; e[1] += ns / 1e6;
        } });
    } catch (e) { log({ kind: 'attacherr', name: short, e: '' + e }); }
  }
}

setInterval(() => {
  const w = win; win = fresh();
  const fn = Object.entries(w.fn).sort((a, b) => b[1][1] - a[1][1]).slice(0, 25)
    .map(([n, v]) => ({ n, calls: v[0], ms: Math.round(v[1] * 100) / 100, group: v[2] }));
  log({ kind: 'win', liveBuffers: live.size, liveMB: Math.round(liveBytes / 10485.76) / 100,
    bufN: w.bufN, bufMB: Math.round(w.bufB / 10485.76) / 100, heapBufN: w.heapBufN, heapBufMB: Math.round(w.heapBufB / 10485.76) / 100,
    freeN: w.freeN, freeMB: Math.round(w.freeB / 10485.76) / 100, texN: w.texN, texMB: Math.round(w.texB / 10485.76) / 100,
    heapN: w.heapN, heapMB: Math.round(w.heapB / 10485.76) / 100, hist: w.hist, byThread: w.byThread, fn });
}, 2000);
log({ kind: 'ready' });
