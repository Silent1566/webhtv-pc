'use strict';
/**
 * TVBox / CatVod JS 站源的沙箱线程（设计文档 §9.1、§9.8）。
 *
 * # 契约分层
 *
 * - **传输层**是 `webhtv-ipc-v1`（`host.js` 负责帧、握手、错误信封）；
 * - **脚本层**是 `tvbox-js-v1`（本文件负责把 TVBox 站源期待的全局 API 与导出
 *   方法接起来）。
 *
 * 第三方 JS 站源是为 TVBox 写的，只认识 `homeContent` / `categoryContent` /
 * `detailContent` / `searchContent` / `playerContent` 与 `req` / `log` / `setItem`
 * / `getItem`。宿主不认识这些名字，脚本也看不到 stdio 帧——两层互不泄漏。
 *
 * # 为什么沙箱必须跑在 worker 线程
 *
 * TVBox 站源把 `req()` 当作**同步**函数用（`var html = req(url)`）。要在一个同步
 * 调用里拿到异步 HTTP 的结果，只能让**当前线程阻塞**（`Atomics.wait`）并让**另一个
 * 线程**完成 I/O 后唤醒它。
 *
 * 如果沙箱跑在宿主主线程，阻塞就会冻结事件循环：`$/cancelRequest` 收不到、心跳停摆、
 * 并发调用全部排队（§9.5「取消」「超时」会失效）。因此：
 *
 * - **沙箱在 worker 线程**——它被阻塞只影响自己；
 * - **HTTP 在宿主主线程**——事件循环始终活跃，取消与超时可用。
 *
 * 这正是 `Atomics.wait` 允许的用法：阻塞一个线程，另一个线程照常跑事件循环。
 *
 * # 沙箱边界（§9.8）
 *
 * - `vm.createContext` + 显式注入：站源拿不到 `require` / `process` / `fs` /
 *   `Buffer` / `setTimeout`（不注入定时器，避免站源挂住线程）；
 * - 网络只能经 `req` 走主线程的 http(s)，不接受 `file://` 等本地 scheme；
 * - `setItem` / `getItem` 是进程内内存存储（`storage: cache-only`），随 sidecar
 *   退出而消失；跨进程持久化不在本阶段范围。
 *
 * # 已知限制（诚实记录，不静默）
 *
 * - `req` 返回**混合对象**：既能当响应体字符串用（`String(r)`、`JSON.parse(r)`、
 *   `r.length`，对齐 `runtime: node` 的旧语义），又能读取 `r.content` / `r.status` /
 *   `r.headers` / `r.url`（对齐 TVBox 生态）；`{buffer:true}` 直接返回 Buffer；
 * - Android/浏览器专有全局（`getWebViewUrl`、`startThunder`、`js2Proxy` 等）会抛出
 *   明确的「桌面端未实现」，而不是返回 `undefined` 让站源静默走错分支；
 * - 站源必须是**同步**的；返回 Promise 会被明确判错（异步站源需另开 ABI）。
 */

const vm = require('node:vm');
const fs = require('node:fs');
const path = require('node:path');
const { parentPort, workerData } = require('node:worker_threads');
const esmShim = require('./esm_shim');
const { types: utilTypes } = require('node:util');

// WASM is a node-tvbox-only numeric wasm32 profile, not permission to compile in
// the spider context (codeGeneration.wasm stays false). Native modules and all
// callable/native handles stay in closures. No WASI, streaming/fetch, shared
// memory, memory64, GC/reference signatures or exception tags are exposed.
// Standard API reservations are monotonic until context shutdown: a retained
// Memory buffer must remain budgeted. Android copy-only sessions release on close.
const WASM_LIMITS = Object.freeze({
  moduleBytes: 16 * 1024 * 1024,
  totalModuleBytes: 32 * 1024 * 1024,
  memoryPages: 1024, // 64 MiB per memory; missing/larger maxima are clamped.
  totalMemoryPages: 2048, // 128 MiB reserved per context, including internal growth.
  tableElements: 32768,
  totalTableElements: 65536,
  handles: 4096,
  executionMs: 1000, // Total native work per load/init/call, also bounded by IPC deadline.
});
let wasmExecution = null;

function wasmError(name, message, code) {
  const error = new Error(message);
  error.name = name;
  if (code) error.code = code;
  return error;
}

/** 默认 req 超时（与宿主侧上限同量级）。 */
const DEFAULT_TIMEOUT_MS = 15000;

/** 单个 req 的超时上限，与 host.js 的 `_deadlineOf` 上限（120s）对齐。 */
const MAX_REQUEST_TIMEOUT_MS = 120000;

// 与宿主 host.js 一致：Atomics 只能存取 32 位整数（字符串会被截断成 0）。
const STATUS_OK = 1;
const STATUS_NETWORK_ERROR = 2;
const STATUS_TOO_LARGE = 3;

/** 脚本层方法名 → 宿主层方法名。 */
const SCRIPT_METHODS = {
  home: 'homeContent',
  category: 'categoryContent',
  detail: 'detailContent',
  search: 'searchContent',
  play: 'playerContent',
};

/** Android/浏览器专有全局：明确报错，不静默返回 undefined（§9.8）。 */
const UNSUPPORTED_GLOBALS = {
  getWebViewUrl: '需要 WebView 内核，桌面端无等价物（§5.8）',
  getWebViewUA: '需要 WebView 内核，桌面端无等价物（§5.8）',
  getWebViewTitles: '需要 WebView 内核，桌面端无等价物（§5.8）',
  startThunder: '迅雷下载是 Android 专有能力，桌面端不支持',
  js2Proxy: '本地代理会话尚未开放给 JS 站源（§9.6）',
  getPort: '本地代理会话尚未开放给 JS 站源（§9.6）',
  getProxyUrl: '本地代理会话尚未开放给 JS 站源（§9.6）',
  toast: 'UI 反馈由宿主负责，站源不得直接操作 UI（§9.8）',
  dialogs: 'UI 反馈由宿主负责，站源不得直接操作 UI（§9.8）',
  confirm: 'UI 反馈由宿主负责，站源不得直接操作 UI（§9.8）',
  refreshUI: 'UI 反馈由宿主负责，站源不得直接操作 UI（§9.8）',
  richMessage: '跨进程富文本通道尚未实现',
  setClipboard: '剪贴板权限（clipboard=false）未授予站源（§9.8）',
  getClipboard: '剪贴板权限（clipboard=false）未授予站源（§9.8）',
};

class ScriptError extends Error {
  constructor(message, details = {}) {
    super(message);
    this.name = 'ScriptError';
    this.details = details;
  }
}

class UnsupportedGlobalError extends Error {
  constructor(name, reason) {
    super(`站源调用了桌面端未实现的全局 ${name}()：${reason}`);
    this.name = 'UnsupportedGlobalError';
  }
}

/** 在途 req：id → { sab, state, metaPath, bodyPath }。 */
const pendingRequests = new Map();
let requestSequence = 0;
let shuttingDown = false;

const workDir = workerData.workDir;
const responseDir = path.join(workDir, 'responses');
fs.mkdirSync(responseDir, { recursive: true });

const log = (message) => {
  // 日志只能写 stderr（§9.3.1）；由宿主的 stderr 管道落到站点日志文件。
  process.stderr.write(`[sandbox] ${message}\n`);
};

// ---------------------------------------------------------------------------
// 同步 req：阻塞本线程，等主线程完成异步 HTTP 后唤醒
// ---------------------------------------------------------------------------

/**
 * TVBox 生态按**秒**传 `timeout`（`{timeout: 5}` 指 5 秒），宿主内部按毫秒。
 * 判据：小于 1000 视为秒，否则视为毫秒（bili.js 传 10000 即 10 秒）。
 * 结果夹在 [1s, 120s]：既不让 0.05 被当成 50ms，也不让站点写出天文数字。
 */
function resolveTimeoutMs(raw) {
  const value = Number(raw);
  if (!Number.isFinite(value) || value <= 0) return DEFAULT_TIMEOUT_MS;
  const ms = value < 1000 ? value * 1000 : value;
  return Math.min(Math.max(Math.round(ms), 1000), MAX_REQUEST_TIMEOUT_MS);
}

/** 把 TVBox 的 `data` / `postType` 折成宿主认识的请求体字符串。 */
function buildRequestBody(opts) {
  const data = opts.data;
  if (data === undefined || data === null) return opts.body;
  if (typeof data === 'string') return data;
  const postType = String(opts.postType || 'form').toLowerCase();
  if (postType === 'json') return JSON.stringify(data);
  if (postType === 'form') {
    return Object.keys(data)
      .map((key) => `${encodeURIComponent(key)}=${encodeURIComponent(data[key] ?? '')}`)
      .join('&');
  }
  return String(data);
}

/** 按 `charset` 解码响应体；gbk 走 Node 内置 full-ICU 的 TextDecoder，不移植 gbk.js。 */
function decodeBody(buffer, charset) {
  const encoding = String(charset || '').trim().toLowerCase();
  if (!encoding || encoding === 'utf-8' || encoding === 'utf8') {
    return buffer.toString('utf8');
  }
  try {
    return new TextDecoder(encoding).decode(buffer);
  } catch {
    // 不认识的编码退化为 UTF-8，留日志便于排查，不让站源整个失败。
    log(`req 不认识的 charset=${encoding}，回退 UTF-8`);
    return buffer.toString('utf8');
  }
}

/**
 * 构造 req 的返回值：**同一个对象**既要能当字符串用（fixture_spider 的裸字符串语义），
 * 又要能当 TVBox 响应对象用（bili.js 读 `res.content`）。
 * 关键在 `Symbol.toPrimitive`：`String(r)` 与 `JSON.parse(r)` 都拿到正文字符串。
 */
function buildResponse(buffer, opts, meta, target) {
  // `buffer: true` 直接给 Buffer，站点要自己按二进制处理（TVBox 同语义）。
  if (opts.buffer === true) return buffer;
  const content = decodeBody(buffer, opts.charset);
  const statusCode = Number(meta.statusCode) || 0;
  const response = {
    content,
    body: content,
    status: statusCode,
    code: statusCode,
    ok: statusCode >= 200 && statusCode < 400,
    headers: meta.headers && typeof meta.headers === 'object' ? meta.headers : {},
    url: meta.finalUrl || target,
    length: content.length,
    toString() {
      return content;
    },
    valueOf() {
      return content;
    },
  };
  Object.defineProperty(response, Symbol.toPrimitive, {
    value(hint) {
      return hint === 'number' ? content.length : content;
    },
    enumerable: false,
  });
  return response;
}

function syncRequest(url, options) {
  const opts = options || {};
  const target = typeof url === 'string' ? url : String(url);
  const timeoutMs = resolveTimeoutMs(opts.timeout);
  const id = `r${requestSequence++}`;
  const sab = new SharedArrayBuffer(4);
  const state = new Int32Array(sab);
  const metaPath = path.join(responseDir, `${id}.json`);
  const bodyPath = path.join(responseDir, `${id}.body`);

  pendingRequests.set(id, { sab, state, metaPath, bodyPath });
  parentPort.postMessage({
    type: 'req',
    id,
    sab,
    url: target,
    metaPath,
    bodyPath,
    options: {
      method: opts.method || 'GET',
      headers: opts.headers || {},
      body: buildRequestBody(opts),
      timeoutMs,
      // TVBox 的 `redirect: 0` 表示不跟随跳转，把 3xx 原样交回站源。
      followRedirect: opts.redirect !== 0 && opts.redirect !== '0',
    },
  });

  // 阻塞本线程；主线程的事件循环不受影响（这正是分线程的原因）。
  // 宿主侧另有进程级超时兜底，这里多加 5s 余量避免与宿主超时竞争。
  const wait = Atomics.wait(state, 0, 0, timeoutMs + 5000);
  pendingRequests.delete(id);
  if (wait === 'timed-out') {
    cleanupFiles(metaPath, bodyPath);
    throw new ScriptError(
      `req 超时（${timeoutMs}ms）：${safeUrl(target)}`,
      { stage: 'req', timeoutMs },
    );
  }

  const status = Atomics.load(state, 0);
  let meta = {};
  try {
    meta = JSON.parse(fs.readFileSync(metaPath, 'utf8'));
  } catch {
    meta = {};
  }
  const cleanup = () => cleanupFiles(metaPath, bodyPath);

  if (status === STATUS_TOO_LARGE) {
    cleanup();
    throw new ScriptError(meta.error || '响应超过大小上限', { stage: 'req' });
  }
  if (status === STATUS_NETWORK_ERROR) {
    cleanup();
    throw new ScriptError(
      `req 网络失败：${meta.error || '未知错误'} ${safeUrl(target)}`,
      { stage: 'req' },
    );
  }
  if (status !== STATUS_OK) {
    cleanup();
    throw new ScriptError(`req 未知状态：${status}`, { stage: 'req' });
  }

  let raw = Buffer.alloc(0);
  try {
    raw = fs.readFileSync(bodyPath);
  } catch (error) {
    // 0 字节响应是合法的（例如 204），不算错误。
    if (error.code !== 'ENOENT') {
      cleanup();
      throw new ScriptError(`req 读取响应失败：${error.message}`, { stage: 'req' });
    }
  }
  cleanup();
  return buildResponse(raw, opts, meta, target);
}

function cleanupFiles(...paths) {
  for (const target of paths) {
    try {
      fs.rmSync(target, { force: true });
    } catch {
      // 清理失败不影响本次结果。
    }
  }
}

function safeUrl(url) {
  try {
    const parsed = new URL(url);
    return `${parsed.protocol}//${parsed.host}${parsed.pathname}`;
  } catch {
    return '<非法 URL>';
  }
}

// ---------------------------------------------------------------------------
// Restricted WASM: validate resource declarations before native compilation.
// Rewriting only limits keeps execution in V8; this is not a WASM interpreter.
// ---------------------------------------------------------------------------

function wasmBytes(input) {
  let view;
  if (utilTypes.isSharedArrayBuffer(input)) throw wasmError('TypeError', 'Shared WASM bytes are unsupported');
  if (utilTypes.isAnyArrayBuffer(input)) view = new Uint8Array(input);
  else if (ArrayBuffer.isView(input)) {
    if (utilTypes.isSharedArrayBuffer(input.buffer)) throw wasmError('TypeError', 'Shared WASM bytes are unsupported');
    view = new Uint8Array(input.buffer, input.byteOffset, input.byteLength);
  } else throw wasmError('TypeError', 'WASM requires an ArrayBuffer or ArrayBufferView');
  if (view.byteLength > WASM_LIMITS.moduleBytes) throw wasmError('RangeError', 'WASM input byte budget exhausted', 'SPIDER_RESOURCE_LIMIT');
  return Buffer.from(view); // A private, immutable snapshot of the selected view.
}

function prepareWasm(input, compatibility = false) {
  const bytes = wasmBytes(input);
  const bad = () => { throw wasmError('CompileError', 'Malformed WASM module'); };
  if (bytes.length < 8 || !bytes.subarray(0, 8).equals(Buffer.from([0, 97, 115, 109, 1, 0, 0, 0]))) bad();
  // Never turn an invalid input into a valid module while clamping declarations.
  // Validation allocates no linear memory and runs inside the same time budget.
  if (!WebAssembly.validate(bytes)) bad();
  function reader(start, end) {
    let offset = start;
    return {
      get offset() { return offset; },
      get done() { return offset === end; },
      byte() { if (offset >= end) bad(); return bytes[offset++]; },
      take(size) { if (size > end - offset) bad(); const out = bytes.subarray(offset, offset + size); offset += size; return out; },
      u32() {
        let value = 0;
        for (let i = 0; i < 5; i++) { const b = this.byte(); if (i === 4 && b > 15) bad(); value += (b & 127) * 2 ** (7 * i); if (!(b & 128)) return value; }
        return bad();
      },
      name() { return this.take(this.u32()).toString('utf8'); },
      count() { const count = this.u32(); if (count > WASM_LIMITS.handles) throw wasmError('RangeError', 'WASM declaration budget exhausted', 'SPIDER_RESOURCE_LIMIT'); return count; },
    };
  }
  function leb(value) { const out = []; do { const next = Math.floor(value / 128); out.push((value & 127) | (next ? 128 : 0)); value = next; } while (value); return Buffer.from(out); }
  function numeric(r) { const type = r.byte(); if (![0x7f, 0x7e, 0x7d, 0x7c].includes(type)) throw wasmError('CompileError', 'Unsupported WASM value type (numeric wasm32 only)'); return type; }
  function limits(r, cap) {
    const flags = r.u32();
    if (flags !== 0 && flags !== 1) throw wasmError('CompileError', 'Shared/memory64 WASM limits are unsupported');
    const initial = r.u32(); const declared = flags ? r.u32() : cap;
    if (initial > declared) bad();
    if (initial > cap) throw wasmError('RangeError', 'WASM memory/table budget exhausted', 'SPIDER_RESOURCE_LIMIT');
    const maximum = Math.min(declared, cap);
    return { initial, maximum, bytes: Buffer.concat([Buffer.from([1]), leb(initial), leb(maximum)]) };
  }
  function table(r) {
    if (r.byte() !== 0x70) throw wasmError('CompileError', 'Unsupported WASM table type (funcref only)');
    const info = limits(r, WASM_LIMITS.tableElements);
    return { ...info, bytes: Buffer.concat([Buffer.from([0x70]), info.bytes]) };
  }
  function globalType(r) { numeric(r); if (r.byte() > 1) bad(); }
  function constant(r) {
    for (;;) {
      const op = r.byte(); if (op === 0x0b) return;
      if (op === 0x41 || op === 0x42) { let end = false; for (let i = 0; i < (op === 0x41 ? 5 : 10); i++) { if (!(r.byte() & 128)) { end = true; break; } } if (!end) bad(); }
      else if (op === 0x43) r.take(4);
      else if (op === 0x44) r.take(8);
      else if (op === 0x23) r.u32();
      else if (![0x6a, 0x6b, 0x6c, 0x7c, 0x7d, 0x7e].includes(op)) throw wasmError('CompileError', 'Unsupported WASM global initializer');
    }
  }
  const info = { imports: [], memories: [], tables: [], types: [], functions: [], exports: [], memoryCount: 0, byteLength: bytes.length };
  const sections = []; const top = reader(8, bytes.length);
  let exportTail = Buffer.alloc(0);
  while (!top.done) {
    const id = top.byte(); const size = top.u32(); const start = top.offset; top.take(size);
    const r = reader(start, start + size); let replacement;
    if (id === 1) {
      const count = r.count(); for (let i = 0; i < count; i++) {
        if (r.byte() !== 0x60) throw wasmError('CompileError', 'Unsupported WASM type (GC/recursive types are unsupported)');
        const signature = { params: [], results: [] };
        const names = { 0x7f: 'i32', 0x7e: 'i64', 0x7d: 'f32', 0x7c: 'f64' };
        const params = r.count(); for (let j = 0; j < params; j++) signature.params.push(names[numeric(r)]);
        const results = r.count(); for (let j = 0; j < results; j++) signature.results.push(names[numeric(r)]);
        info.types.push(signature);
      }
    } else if (id === 2) {
      const count = r.count(); const parts = [leb(count)];
      for (let i = 0; i < count; i++) {
        const itemStart = r.offset; const module = r.name(); const name = r.name(); const kind = r.byte(); const prefix = bytes.subarray(itemStart, r.offset);
        if (kind === 0) { const index = r.u32(); parts.push(prefix, leb(index)); info.functions.push(index); info.imports.push({ module, name, kind: 'function' }); }
        else if (kind === 1 || kind === 2) { const resource = kind === 1 ? table(r) : limits(r, WASM_LIMITS.memoryPages); parts.push(prefix, resource.bytes); info.imports.push({ module, name, kind: kind === 1 ? 'table' : 'memory' }); if (kind === 2) info.memoryCount++; }
        else if (kind === 3) { const typeStart = r.offset; globalType(r); parts.push(prefix, bytes.subarray(typeStart, r.offset)); info.imports.push({ module, name, kind: 'global' }); }
        else throw wasmError('CompileError', 'Unsupported WASM import kind (no WASI/exception tags)');
      }
      replacement = Buffer.concat(parts);
    } else if (id === 3) {
      const count = r.count(); for (let i = 0; i < count; i++) info.functions.push(r.u32());
    } else if (id === 4 || id === 5) {
      const count = r.count(); const parts = [leb(count)];
      for (let i = 0; i < count; i++) {
        const resource = id === 4 ? table(r) : limits(r, WASM_LIMITS.memoryPages);
        (id === 4 ? info.tables : info.memories).push(resource.maximum); parts.push(resource.bytes);
        if (id === 5) info.memoryCount++;
      }
      replacement = Buffer.concat(parts);
    } else if (id === 6) {
      const count = r.count(); for (let i = 0; i < count; i++) { globalType(r); constant(r); }
    } else if (id === 7) {
      const count = r.count(); exportTail = bytes.subarray(r.offset, start + size);
      for (let i = 0; i < count; i++) info.exports.push({ name: r.name(), kind: r.byte(), index: r.u32() });
    } else if (id > 12) throw wasmError('CompileError', 'Unsupported WASM section (no exception tags)');
    else r.take(size);
    if (!r.done) bad();
    const content = replacement || bytes.subarray(start, start + size);
    sections.push({ id, content });
  }
  if (compatibility && info.memoryCount) {
    const existing = info.exports.find((item) => item.kind === 2 && item.index === 0);
    if (existing) info.compatMemory = existing.name;
    else {
      let name = '__webhtv_private_memory'; while (info.exports.some((item) => item.name === name)) name += '_';
      info.compatMemory = name;
      const content = Buffer.concat([leb(info.exports.length + 1), exportTail, leb(Buffer.byteLength(name)), Buffer.from(name), Buffer.from([2, 0])]);
      const index = sections.findIndex((item) => item.id === 7);
      if (index >= 0) sections[index] = { id: 7, content };
      else { const before = sections.findIndex((item) => item.id > 7); sections.splice(before < 0 ? sections.length : before, 0, { id: 7, content }); }
    }
  }
  return { bytes: Buffer.concat([bytes.subarray(0, 8), ...sections.flatMap(({ id, content }) => [Buffer.from([id]), leb(content.length), content])]), info };
}

function installBoundedWasm(context) {
  // Capture sandbox-realm constructors before any legacy host globals are copied.
  const native = vm.runInContext('WebAssembly', context);
  const ByteArray = vm.runInContext('Uint8Array', context);
  const handles = new Map(); const reverse = new WeakMap(); let next = 1;
  const compatibilitySessions = new Map(); let compatibilitySequence = 0;
  const used = { modules: 0, memory: 0, table: 0 };
  const executionContext = vm.createContext({}, { codeGeneration: { strings: false, wasm: false } });
  const invokeScript = new vm.Script('invoke()');
  function active() {
    if (!wasmExecution) throw wasmError('RuntimeError', 'WASM execution outside active spider operation');
    if (wasmExecution.failure) throw wasmExecution.failure;
    const cancelled = wasmExecution.cancel && Atomics.load(wasmExecution.cancel, 0);
    if (cancelled || Date.now() >= wasmExecution.deadline || wasmExecution.remainingMs <= 0) {
      const code = cancelled === 1 ? 'SPIDER_CANCELLED' : 'SPIDER_TIMEOUT';
      wasmExecution.failure = wasmError('RuntimeError', cancelled === 1 ? 'WASM call cancelled' : 'WASM execution time budget exhausted', code);
      throw wasmExecution.failure;
    }
  }
  function run(task, operationTimeout = WASM_LIMITS.executionMs) {
    active(); const frame = wasmExecution; const start = Date.now();
    const clock = process.hrtime.bigint();
    const timeout = Math.max(1, Math.ceil(Math.min(operationTimeout, frame.remainingMs, frame.deadline - start)));
    const previous = executionContext.invoke; executionContext.invoke = task;
    try {
      const value = invokeScript.runInContext(executionContext, { timeout }); active(); return value;
    } catch (error) {
      if (error.code === 'ERR_SCRIPT_EXECUTION_TIMEOUT') { frame.failure = wasmError('RuntimeError', 'WASM execution time budget exhausted', 'SPIDER_TIMEOUT'); throw frame.failure; }
      throw error;
    } finally {
      frame.remainingMs -= Number(process.hrtime.bigint() - clock) / 1e6;
      if (frame.remainingMs <= 0 && !frame.failure) frame.failure = wasmError('RuntimeError', 'WASM execution time budget exhausted', 'SPIDER_TIMEOUT');
      executionContext.invoke = previous;
    }
  }
  function remember(kind, raw, info) {
    if (reverse.has(raw)) return { kind, id: reverse.get(raw) };
    if (handles.size >= WASM_LIMITS.handles) throw wasmError('RangeError', 'WASM handle budget exhausted', 'SPIDER_RESOURCE_LIMIT');
    const id = next++; handles.set(id, { kind, raw, info }); reverse.set(raw, id); return { kind, id };
  }
  function handle(id, kind) {
    const entry = handles.get(id); if (!entry || (kind && entry.kind !== kind)) throw wasmError('TypeError', 'Invalid WASM handle'); return entry;
  }
  function reserve(memory, table) {
    if (memory > WASM_LIMITS.totalMemoryPages - used.memory || table > WASM_LIMITS.totalTableElements - used.table) throw wasmError('RangeError', 'WASM memory/table reservation budget exhausted', 'SPIDER_RESOURCE_LIMIT');
    used.memory += memory; used.table += table;
  }
  function withReservation(memory, table, create) {
    reserve(memory, table);
    try { return create(); }
    catch (error) {
      // A failed native constructor/link/start or handle registration owns no
      // successfully registered resource. Return only this attempt's reservation.
      used.memory -= memory; used.table -= table;
      throw error;
    }
  }
  function descriptor(raw) {
    if (typeof raw === 'function') return remember('function', raw);
    if (raw instanceof native.Memory) return remember('memory', raw);
    if (raw instanceof native.Table) return remember('table', raw);
    if (raw instanceof native.Global) return remember('global', raw);
    throw wasmError('TypeError', 'Unsupported WASM export');
  }
  function integer(value) { if (!Number.isSafeInteger(value) || value < 0) throw wasmError('RangeError', 'Invalid WASM size/index'); return value; }
  function bound(raw, cap) {
    const initial = integer(Number(raw.initial)); const maximum = raw.maximum === undefined ? cap : Math.min(integer(Number(raw.maximum)), cap);
    if (raw.shared || (raw.address && raw.address !== 'i32')) throw wasmError('TypeError', 'Shared/memory64 WASM memory is unsupported');
    if (initial > maximum) throw wasmError('RangeError', 'WASM memory/table budget exhausted', 'SPIDER_RESOURCE_LIMIT');
    return { initial, maximum };
  }
  function importedCallback(callback) {
    if (typeof callback !== 'function') throw wasmError('LinkError', 'WASM function import must be callable');
    return (...args) => {
      active();
      const result = callback(...args);
      // Native WASM otherwise converts Promise/object results to zero.
      if (utilTypes.isPromise(result)) Promise.prototype.then.call(result, undefined, () => {});
      const numeric = (value) => typeof value === 'number' || typeof value === 'bigint';
      let numericResults = Array.isArray(result);
      if (numericResults) for (const item of result) if (!numeric(item)) numericResults = false;
      if (result !== undefined && !numeric(result) && !numericResults) {
        throw wasmError('TypeError', 'WASM imports must return synchronous numeric values');
      }
      active();
      return result;
    };
  }
  function compatibility(op, id, value) {
    if (op === 'compat-open') {
      if (compatibilitySessions.size >= 64) throw wasmError('RangeError', 'WASM session budget exhausted', 'SPIDER_RESOURCE_LIMIT');
      const timeout = value.timeoutMs;
      if (!Number.isSafeInteger(timeout) || timeout < 1 || timeout > 30000) throw wasmError('RangeError', 'WASM timeout must be 1..30000 ms');
      const prepared = run(() => prepareWasm(value.bytes, true), timeout); const info = prepared.info;
      if (info.byteLength > WASM_LIMITS.totalModuleBytes - used.modules) throw wasmError('RangeError', 'WASM module byte budget exhausted', 'SPIDER_RESOURCE_LIMIT');
      const raw = run(() => new WebAssembly.Module(prepared.bytes), timeout);
      const links = Object.create(null);
      for (const spec of info.imports) {
        if (spec.kind !== 'function') throw wasmError('TypeError', 'Android wasm API supports only function imports');
        if (!links[spec.module]) links[spec.module] = Object.create(null);
        links[spec.module][spec.name] = importedCallback(value.imports[spec.module]?.[spec.name]);
      }
      const exports = info.exports.filter((item) => item.kind === 0).map((item) => ({ name: item.name, ...info.types[info.functions[item.index]] }));
      if (info.exports.some((item) => item.kind !== 0 && item.kind !== 2)) throw wasmError('TypeError', 'Android wasm API supports only function/memory exports');
      const memory = info.memories.reduce((a, b) => a + b, 0); const table = info.tables.reduce((a, b) => a + b, 0);
      reserve(memory, table); used.modules += info.byteLength;
      try {
        const instance = run(() => new native.Instance(raw, links), timeout); const id = ++compatibilitySequence;
        compatibilitySessions.set(id, { raw: instance, info, exports, timeout, memory, table, busy: 0, closing: false });
        return { id, exports };
      } catch (error) { used.modules -= info.byteLength; used.memory -= memory; used.table -= table; throw error; }
    }
    const session = compatibilitySessions.get(id);
    if (!session) throw wasmError('RuntimeError', 'WASM instance is closed or belongs to another context');
    if (op === 'compat-close') {
      // An import callback may close its own session. Keep its maximum reservation
      // until the native stack has actually returned; only then can another
      // instance claim the released memory/table budget.
      session.closing = true;
      if (!session.busy) releaseCompatibility(id, session);
      return;
    }
    if (session.closing) throw wasmError('RuntimeError', 'WASM instance is closed');
    if (op === 'compat-call') {
      const signature = session.exports.find((item) => item.name === value.name);
      if (!signature) throw wasmError('TypeError', 'Unknown WASM function export');
      if (value.args.length !== signature.params.length) throw wasmError('TypeError', 'Invalid WASM argument count');
      for (let i = 0; i < value.args.length; i++) {
        if (typeof value.args[i] !== (signature.params[i] === 'i64' ? 'bigint' : 'number')) throw wasmError('TypeError', 'WASM numeric argument type mismatch');
      }
      session.busy++;
      try { return run(() => session.raw.exports[value.name](...value.args), session.timeout); }
      finally {
        session.busy--;
        if (!session.busy && session.closing) releaseCompatibility(id, session);
      }
    }
    const memory = session.raw.exports[session.info.compatMemory];
    if (!(memory instanceof native.Memory)) throw wasmError('RuntimeError', 'Missing WASM memory');
    if (op === 'compat-size') return memory.buffer.byteLength;
    if (op === 'compat-grow') return run(() => memory.grow(integer(value)), session.timeout);
    const offset = integer(value.offset);
    const data = op === 'compat-write' ? wasmBytes(value.bytes) : null;
    const length = data ? data.byteLength : integer(value.length);
    if (length > WASM_LIMITS.moduleBytes) throw wasmError('RangeError', 'WASM transfer byte budget exhausted', 'SPIDER_RESOURCE_LIMIT');
    if (offset > memory.buffer.byteLength || length > memory.buffer.byteLength - offset) throw wasmError('RangeError', 'WASM memory range out of bounds');
    if (op === 'compat-read') {
      const copied = new ByteArray(length);
      Uint8Array.prototype.set.call(copied, new Uint8Array(memory.buffer, offset, length));
      return copied.buffer;
    }
    if (op === 'compat-write') { new Uint8Array(memory.buffer, offset, length).set(data); return; }
    throw wasmError('TypeError', 'Unsupported WASM compatibility operation');
  }
  function releaseCompatibility(id, session) {
    compatibilitySessions.delete(id);
    used.modules -= session.info.byteLength; used.memory -= session.memory; used.table -= session.table;
    session.raw = null;
  }
  function operation(op, id, value) {
    // close only drops private references and must work from finally after a
    // timeout/cancellation. It cannot run native code or return a stale result.
    if (op === 'compat-close') return compatibility(op, id, value);
    active();
    if (op.startsWith('compat-')) return compatibility(op, id, value);
    if (op === 'module') {
      const prepared = run(() => prepareWasm(value));
      if (prepared.info.byteLength > WASM_LIMITS.totalModuleBytes - used.modules) throw wasmError('RangeError', 'WASM module byte budget exhausted', 'SPIDER_RESOURCE_LIMIT');
      const raw = run(() => new WebAssembly.Module(prepared.bytes));
      used.modules += prepared.info.byteLength; return remember('module', raw, prepared.info);
    }
    if (op === 'validate') {
      let prepared;
      try { prepared = run(() => prepareWasm(value)); }
      catch (error) { if (error.name === 'CompileError') return false; throw error; }
      return run(() => WebAssembly.validate(prepared.bytes));
    }
    if (op === 'imports') return WebAssembly.Module.imports(handle(id, 'module').raw);
    if (op === 'exports') return WebAssembly.Module.exports(handle(id, 'module').raw);
    if (op === 'instance') {
      const module = handle(id, 'module'); const imports = Object.create(null);
      for (const spec of module.info.imports) {
        const supplied = value[spec.module]?.[spec.name];
        if (!supplied) throw wasmError('LinkError', `Missing WASM import ${spec.module}.${spec.name}`);
        let raw;
        if (spec.kind === 'function') {
          raw = importedCallback(supplied.callback);
        } else if (spec.kind === 'global' && (typeof supplied.scalar === 'number' || typeof supplied.scalar === 'bigint')) raw = supplied.scalar;
        else raw = handle(supplied.id, spec.kind).raw;
        if (!imports[spec.module]) imports[spec.module] = Object.create(null); imports[spec.module][spec.name] = raw;
      }
      const memory = module.info.memories.reduce((a, b) => a + b, 0); const table = module.info.tables.reduce((a, b) => a + b, 0);
      // Reserve maxima, not initial sizes, so native memory.grow/table.grow cannot escape accounting.
      return withReservation(memory, table, () => remember('instance', run(() => new native.Instance(module.raw, imports))));
    }
    if (op === 'instance-exports') {
      const out = []; for (const [name, raw] of Object.entries(handle(id, 'instance').raw.exports)) out.push({ name, ...descriptor(raw) }); return out;
    }
    if (op === 'memory') {
      const limits = bound(value, WASM_LIMITS.memoryPages);
      return withReservation(limits.maximum, 0, () => remember('memory', run(() => new native.Memory(limits))));
    }
    if (op === 'table') {
      if (!['anyfunc', 'funcref'].includes(value.element)) throw wasmError('TypeError', 'Unsupported WASM table element');
      const limits = bound(value, WASM_LIMITS.tableElements);
      return withReservation(0, limits.maximum, () => remember('table', run(() => new native.Table({ ...limits, element: 'anyfunc' }))));
    }
    if (op === 'global') {
      if (!['i32', 'i64', 'f32', 'f64'].includes(value.type)) throw wasmError('TypeError', 'Unsupported WASM global type');
      return remember('global', run(() => new native.Global({ value: value.type, mutable: value.mutable }, value.value)));
    }
    if (op === 'call') {
      for (const arg of value) {
        if (typeof arg !== 'number' && typeof arg !== 'bigint') throw wasmError('TypeError', 'WASM calls require numeric arguments');
      }
      return run(() => handle(id, 'function').raw(...value));
    }
    if (op === 'memory-buffer') return handle(id, 'memory').raw.buffer;
    if (op === 'memory-grow') return run(() => handle(id, 'memory').raw.grow(integer(value)));
    if (op === 'table-length') return handle(id, 'table').raw.length;
    if (op === 'table-get') { const raw = handle(id, 'table').raw.get(integer(value)); return raw === null ? null : descriptor(raw); }
    if (op === 'table-set') { handle(id, 'table').raw.set(integer(value.index), value.id == null ? null : handle(value.id, 'function').raw); return; }
    if (op === 'table-grow') return run(() => handle(id, 'table').raw.grow(integer(value.delta), value.id == null ? null : handle(value.id, 'function').raw));
    if (op === 'global-get') return handle(id, 'global').raw.value;
    if (op === 'global-set') { handle(id, 'global').raw.value = value; return; }
    throw wasmError('TypeError', 'Unsupported WASM operation');
  }
  // Only this temporary callback crosses realms. The facade captures and deletes it;
  // native constructors, functions and error objects are never returned to spiders.
  context.__installWasmBridge = (op, id, value) => {
    try { return { value: operation(op, id, value) }; }
    catch (error) { return { error: { name: error.name, message: error.message, code: error.code } }; }
  };
  vm.runInContext(`(${wasmFacade.toString()})(__installWasmBridge); delete globalThis.__installWasmBridge;`, context);
}

// This function executes inside the spider realm before legacy host globals are installed.
function wasmFacade(bridge) {
  const Native = WebAssembly; const NativePromise = Promise; const nativeIsArray = Array.isArray;
  const RealmUint8Array = Uint8Array;
  const RealmObject = Object; const RealmNumber = Number; const RealmBoolean = Boolean;
  const Errors = { CompileError: Native.CompileError, LinkError: Native.LinkError, RuntimeError: Native.RuntimeError, TypeError, RangeError };
  const ids = new WeakMap(); const cache = new Map();
  function copy(value) {
    if (nativeIsArray(value)) { const result = []; for (const item of value) result.push(copy(item)); return result; }
    if (value && typeof value === 'object') { const result = {}; for (const key of RealmObject.keys(value)) result[key] = copy(value[key]); return result; }
    return value;
  }
  function send(op, id, value) {
    const outcome = bridge(op, id, value);
    if (outcome.error) { const detail = outcome.error; const error = new (Errors[detail.name] || Errors.RuntimeError)(detail.message); if (detail.code) error.code = detail.code; throw error; }
    return op === 'memory-buffer' || op === 'compat-read' ? outcome.value : copy(outcome.value);
  }
  function requireId(value, kind) { const entry = ids.get(value); if (!entry || entry.kind !== kind) throw new Errors.TypeError('Invalid WASM object'); return entry.id; }
  function bind(value, entry) { ids.set(value, entry); cache.set(entry.id, value); return value; }
  function wrap(entry) {
    if (entry === null) return null; if (cache.has(entry.id)) return cache.get(entry.id);
    if (entry.kind === 'function') { const fn = (...args) => send('call', entry.id, args); return bind(fn, entry); }
    const constructors = { module: Module, instance: Instance, memory: Memory, table: Table, global: Global };
    return bind(RealmObject.create(constructors[entry.kind].prototype), entry);
  }
  class Module {
    constructor(bytes) { bind(this, send('module', 0, bytes)); }
    static imports(module) { return send('imports', requireId(module, 'module')); }
    static exports(module) { return send('exports', requireId(module, 'module')); }
    static customSections() { throw new Errors.TypeError('WASM customSections is unsupported'); }
  }
  class Instance {
    constructor(module, imports = {}) {
      const normalized = RealmObject.create(null);
      for (const spec of Module.imports(module)) {
        const value = imports[spec.module]?.[spec.name]; if (!normalized[spec.module]) normalized[spec.module] = RealmObject.create(null);
        normalized[spec.module][spec.name] = spec.kind === 'function' ? { callback: value } : spec.kind === 'global' && (typeof value === 'number' || typeof value === 'bigint') ? { scalar: value } : { id: requireId(value, spec.kind) };
      }
      bind(this, send('instance', requireId(module, 'module'), normalized));
    }
    get exports() {
      const entry = ids.get(this); if (!entry || entry.kind !== 'instance') throw new Errors.TypeError('Invalid WASM instance');
      if (!entry.exports) { const out = RealmObject.create(null); for (const item of send('instance-exports', entry.id)) RealmObject.defineProperty(out, item.name, { value: wrap(item), enumerable: true }); entry.exports = RealmObject.freeze(out); }
      return entry.exports;
    }
  }
  class Memory {
    constructor(descriptor) { bind(this, send('memory', 0, { initial: descriptor.initial, maximum: descriptor.maximum, shared: descriptor.shared, address: descriptor.address })); }
    get buffer() { return send('memory-buffer', requireId(this, 'memory')); }
    grow(delta) { return send('memory-grow', requireId(this, 'memory'), RealmNumber(delta)); }
  }
  class Table {
    constructor(descriptor) { bind(this, send('table', 0, { initial: descriptor.initial, maximum: descriptor.maximum, element: descriptor.element })); }
    get length() { return send('table-length', requireId(this, 'table')); }
    get(index) { return wrap(send('table-get', requireId(this, 'table'), RealmNumber(index))); }
    set(index, value) { return send('table-set', requireId(this, 'table'), { index: RealmNumber(index), id: value == null ? null : requireId(value, 'function') }); }
    grow(delta, value = null) { return send('table-grow', requireId(this, 'table'), { delta: RealmNumber(delta), id: value === null ? null : requireId(value, 'function') }); }
  }
  class Global {
    constructor(descriptor, value) {
      const type = descriptor.value;
      if (value === undefined) value = type === 'i64' ? 0n : 0;
      bind(this, send('global', 0, { type, mutable: RealmBoolean(descriptor.mutable), value }));
    }
    get value() { return send('global-get', requireId(this, 'global')); }
    set value(value) { send('global-set', requireId(this, 'global'), value); }
    valueOf() { return this.value; }
  }
  const unsupported = () => { throw new Errors.TypeError('WASM streaming/exception tags are unsupported; use bounded byte modules'); };
  globalThis.WebAssembly = RealmObject.freeze({
    Module, Instance, Memory, Table, Global, CompileError: Errors.CompileError, LinkError: Errors.LinkError, RuntimeError: Errors.RuntimeError,
    compile: (bytes) => NativePromise.resolve().then(() => new Module(bytes)),
    instantiate: (input, imports) => NativePromise.resolve().then(() => input instanceof Module ? new Instance(input, imports) : (() => { const module = new Module(input); return { module, instance: new Instance(module, imports) }; })()),
    validate: (bytes) => send('validate', 0, bytes),
    compileStreaming: unsupported, instantiateStreaming: unsupported, Tag: unsupported, Exception: unsupported,
  });
  // Android beta exposes a synchronous lowercase adapter, with signature metadata
  // rather than callable exports. Its memory transfers are copies and close can
  // release all resources because no native handles/buffers leave that session.
  function instantiateCompatible(bytes, imports = {}, options = {}) {
    const timeoutMs = options.timeoutMs === undefined ? 1000 : options.timeoutMs;
    const linked = RealmObject.create(null);
    for (const module of RealmObject.keys(imports)) {
      linked[module] = RealmObject.create(null);
      for (const name of RealmObject.keys(imports[module])) {
        if (typeof imports[module][name] !== 'function') throw new Errors.TypeError('Only WASM function imports are supported');
        linked[module][name] = imports[module][name];
      }
    }
    const info = send('compat-open', 0, { bytes, imports: linked, timeoutMs });
    const exports = RealmObject.create(null);
    for (const item of info.exports) exports[item.name] = RealmObject.freeze({ params: RealmObject.freeze(item.params), results: RealmObject.freeze(item.results) });
    let closed = false;
    const active = () => { if (closed) throw new Errors.RuntimeError('WASM instance is closed'); };
    const range = (value) => { if (!RealmNumber.isSafeInteger(value) || value < 0 || value > 0x7fffffff) throw new Errors.RangeError('Invalid WASM memory range'); return value; };
    return RealmObject.freeze({
      exports: RealmObject.freeze(exports),
      call(name, ...args) { active(); return send('compat-call', info.id, { name: String(name), args }); },
      read(offset, length) { active(); return new RealmUint8Array(send('compat-read', info.id, { offset: range(offset), length: range(length) })); },
      write(offset, bytes) { active(); send('compat-write', info.id, { offset: range(offset), bytes }); },
      grow(pages) { active(); return send('compat-grow', info.id, range(pages)); },
      get byteLength() { active(); return send('compat-size', info.id); },
      close() { if (!closed) { closed = true; send('compat-close', info.id); } },
    });
  }
  RealmObject.defineProperty(globalThis, 'wasm', { value: RealmObject.freeze({ instantiate: instantiateCompatible }), configurable: true });
}

// ---------------------------------------------------------------------------
// 沙箱
// ---------------------------------------------------------------------------

function createContext(sandboxName, storage, options) {
  const tvbox = Boolean(options && options.tvbox);
  const sandbox = {};
  const context = vm.createContext(sandbox, {
    name: `spider:${sandboxName}`,
    codeGeneration: { strings: true, wasm: false },
  });
  if (tvbox) installBoundedWasm(context);

  // 宿主注入的工具。
  sandbox.req = (url, options) => syncRequest(url, options);
  sandbox.log = (message) => log(String(message));
  sandbox.setItem = (key, value) => {
    storage.set(String(key), String(value));
    return true;
  };
  sandbox.getItem = (key) => (storage.has(String(key)) ? storage.get(String(key)) : null);
  sandbox.delItem = (key) => storage.delete(String(key));

  // Android/浏览器专有全局：明确报错（§9.8：不得静默返回 undefined）。
  for (const [name, reason] of Object.entries(UNSUPPORTED_GLOBALS)) {
    sandbox[name] = () => {
      throw new UnsupportedGlobalError(name, reason);
    };
  }

  // 无副作用的原生对象（站源常用做解析/编码）。
  for (const name of [
    'JSON', 'Math', 'Date', 'RegExp', 'String', 'Number', 'Boolean', 'Array',
    'Object', 'Error', 'TypeError', 'RangeError', 'Map', 'Set', 'Promise',
    'Symbol', 'WeakMap', 'WeakSet',
  ]) {
    sandbox[name] = globalThis[name];
  }
  for (const name of [
    'parseInt', 'parseFloat', 'isNaN', 'isFinite', 'encodeURIComponent',
    'decodeURIComponent', 'encodeURI', 'decodeURI', 'escape', 'unescape',
  ]) {
    sandbox[name] = globalThis[name];
  }

  // console 必须组装在 context 内，不能直接塞宿主 console 对象。
  context.__log = (message) => log(String(message));
  vm.runInContext(
    'var console = { log: __log, info: __log, warn: __log, error: __log, debug: __log };',
    context,
  );
  // 站源常见 `module.exports = {...}` / `module.exports = ...` 写法。
  vm.runInContext('var module = { exports: {} }; var exports = module.exports;', context);
  // `globalThis` 在沙箱里指向 context 自身，站源常用它挂全局。
  vm.runInContext('var globalThis = this;', context);

  // TVBox 全局面只在 `node-tvbox` 运行时安装：`runtime: node` 的可见全局必须与
  // 旧版逐字一致，多注入一个全局都算行为变化。惰性 require 同时保证 node 运行时
  // 完全不加载 cheerio / crypto-js。
  if (tvbox) {
    const { installTvboxGlobals } = require('./tvbox_globals');
    installTvboxGlobals(context, { log, storage });
  }

  return context;
}

// ---------------------------------------------------------------------------
// node-tvbox 运行时：ESM 模块系统 + 站源入口发现
// ---------------------------------------------------------------------------

/** `__jsEvalReturn()` 返回的短名 → 脚本层规范名（`callMethod` 按规范名查找）。 */
const SHORT_TO_SCRIPT = {
  home: 'homeContent',
  category: 'categoryContent',
  detail: 'detailContent',
  search: 'searchContent',
  play: 'playerContent',
};

/** 合格蜘蛛至少要有一半的取数方法，否则说明入口找错了。 */
const SPIDER_METHODS = ['home', 'homeVod', 'category', 'detail', 'search', 'play'];

function isSpiderLike(value) {
  if (!value || typeof value !== 'object') return false;
  const hits = SPIDER_METHODS.filter((name) => typeof value[name] === 'function');
  return hits.length >= 3;
}

/**
 * 四级入口发现，顺序固定，前一级命中就不再看后面：
 *   1. `module.exports.__jsEvalReturn()` —— CatVod/TVBox 生态的标准出口；
 *   2. `module.exports.default` —— ESM 默认导出；
 *   3. 名字里含 `spider` 的导出 —— 常见命名习惯；
 *   4. 模块内唯一函数 —— 兜底：只有一个可调用导出时它就是入口。
 * 每一级都要过 `isSpiderLike` 判定，避免把工具函数误当站源。
 */
function pickSpider(exported) {
  const candidates = [];
  if (exported && typeof exported === 'object') {
    if (typeof exported.__jsEvalReturn === 'function') {
      candidates.push(['module.exports.__jsEvalReturn', exported.__jsEvalReturn]);
    }
    if (exported.default !== undefined) {
      candidates.push(['module.exports.default', exported.default]);
    }
    for (const [name, value] of Object.entries(exported)) {
      if (name === '__jsEvalReturn' || name === 'default') continue;
      if (/spider/i.test(name)) candidates.push([`module.exports.${name}`, value]);
    }
    const functions = Object.entries(exported).filter(
      ([, value]) => typeof value === 'function',
    );
    if (functions.length === 1) {
      candidates.push([`模块内唯一函数 ${functions[0][0]}`, functions[0][1]]);
    }
  }

  for (const [via, value] of candidates) {
    let resolved;
    try {
      resolved = typeof value === 'function' ? value() : value;
    } catch (error) {
      throw new ScriptError(`站源入口 ${via} 调用失败：${error.message}`, {
        stage: 'load',
        entry: via,
      });
    }
    if (isSpiderLike(resolved)) return { spider: resolved, via };
    // `export default { default: spider }` 这类双层包装。
    if (resolved && typeof resolved === 'object' && isSpiderLike(resolved.default)) {
      return { spider: resolved.default, via: `${via}.default` };
    }
  }

  throw new ScriptError(
    '找不到 TVBox 站源入口：module.exports.__jsEvalReturn / default / 含 spider 的导出 / 唯一函数 都没有返回含 home、category、detail 的对象',
    { stage: 'load' },
  );
}

/**
 * 站源模块加载器：ESM 源码 → `esm_shim.transform` → `vm.compileFunction`。
 * 改写后的 `__require(...)` 是**每个模块自己的**局部函数，所以相对路径按模块目录解析，
 * 而不是按站点工作目录。
 */
function createModuleLoader(context, options) {
  const assetsDir = options.assetsDir ? path.resolve(options.assetsDir) : null;
  const cache = new Map();

  function requireFrom(spec, fromDir) {
    const raw = String(spec == null ? '' : spec);
    const resolved = esmShim.resolveSpec(raw, { assetsDir, fromDir });
    if (resolved) return loadFile(resolved);
    // assets:// 缺目录、越界访问都由 resolveSpec 抛出明确错误；走到这里是裸模块名。
    throw new ScriptError(
      `站源 import 了宿主模块 "${raw}"：桌面端不向沙箱开放 require，请改用 req / pdfh / CryptoJS / cheerio 全局面`,
      { stage: 'load', spec: raw },
    );
  }

  function loadFile(filePath) {
    const absolute = path.resolve(filePath);
    const cached = cache.get(absolute);
    if (cached) return cached.exports;

    let source;
    try {
      source = fs.readFileSync(absolute, 'utf8');
    } catch (error) {
      throw new ScriptError(`站源模块无法读取：${absolute}`, {
        stage: 'load',
        filename: absolute,
      });
    }
    let code;
    try {
      code = esmShim.transform(source);
    } catch (error) {
      throw new ScriptError(`站源模块 ESM 改写失败：${absolute}：${error.message}`, {
        stage: 'load',
        filename: absolute,
      });
    }

    const module = { exports: {} };
    // 先入缓存：ESM 循环依赖会拿到半成品导出，比无限递归好。
    cache.set(absolute, module);
    const moduleDir = path.dirname(absolute);
    // 用 `__require` 作形参名，改写出来的 `__require("...")` 自然命中模块局部解析。
    let wrapper;
    try {
      wrapper = vm.compileFunction(
        code,
        ['exports', '__require', 'module', '__filename', '__dirname'],
        { filename: absolute, parsingContext: context },
      );
    } catch (error) {
      throw new ScriptError(`站源模块语法错误：${absolute}：${error.message}`, {
        stage: 'load',
        filename: absolute,
      });
    }
    try {
      wrapper(
        module.exports,
        (spec) => requireFrom(spec, moduleDir),
        module,
        absolute,
        moduleDir,
      );
    } catch (error) {
      if (error && (error.name === 'ScriptError' || error.name === 'UnsupportedGlobalError')) {
        throw error;
      }
      throw new ScriptError(
        `站源模块加载失败：${absolute}：${error && error.message ? error.message : String(error)}`,
        {
          stage: 'load',
          filename: absolute,
          scriptStack:
            error && error.stack
              ? String(error.stack).split('\n').slice(0, 6).join(' | ')
              : undefined,
        },
      );
    }
    return module.exports;
  }

  // `import d from 'x'` 的默认导入互操作（改写产物里用 `__interop`）。
  context.__interop = (value) =>
    value && typeof value === 'object' && value.default !== undefined
      ? value.default
      : value;

  return { loadEntry: (entryPath) => loadFile(path.resolve(entryPath)) };
}

function loadSpider({ entryPath, tvbox, assetsDir }) {
  const storage = new Map();
  const context = createContext(spiderKey, storage, { tvbox });

  if (tvbox) {
    const loader = createModuleLoader(context, { assetsDir });
    const exported = loader.loadEntry(entryPath);
    const { spider, via } = pickSpider(exported);
    // 把蜘蛛对象上的方法提升到全局：`callMethod` 仍按 `SCRIPT_METHODS` 找规范名，
    // 而 `__jsEvalReturn()` 返回的是短名，这里顺带做一次别名映射。
    let hoisted = 0;
    for (const [name, value] of Object.entries(spider)) {
      if (typeof value !== 'function') continue;
      context[name] = value;
      const canonical = SHORT_TO_SCRIPT[name];
      if (canonical && !(canonical in context)) context[canonical] = value;
      hoisted += 1;
    }
    log(`TVBox 站源入口：${via}（提升 ${hoisted} 个方法）`);
    return { context, storage, tvbox: true };
  }

  let source;
  try {
    source = fs.readFileSync(entryPath, 'utf8');
  } catch (error) {
    throw new ScriptError(`站源文件无法读取：${entryPath}`, { cause: error.message });
  }
  try {
    // 与 TVBox 一致：脚本在全局作用域执行，导出的函数成为 context 属性。
    new vm.Script(source, { filename: entryPath }).runInContext(context);
  } catch (error) {
    throw new ScriptError(`站源加载失败：${error.message}`, {
      stage: 'load',
      filename: entryPath,
    });
  }
  // 把 `module.exports` 上的函数提升到全局（两种导出口都支持）。
  const exported = context.module && context.module.exports;
  if (exported && typeof exported === 'object') {
    for (const [name, value] of Object.entries(exported)) {
      if (typeof value === 'function' && !(name in context)) {
        context[name] = value;
      }
    }
  }
  return { context, storage, tvbox: false };
}

let spiderContext = null;
let spiderStorage = null;

/// 站点 key（来自 manifest），仅用于诊断名称。
let spiderKey = 'js-spider';

/// 当前站源是否走 `node-tvbox` 运行时（决定返回值字符串是否按 JSON 解析）。
let spiderTvbox = false;

function scriptArgs(hostMethod, params) {
  const p = params || {};
  switch (hostMethod) {
    case 'home':
      // TVBox: homeContent(filter)
      return [Boolean(p.filter)];
    case 'category':
      // TVBox: categoryContent(tid, pg, filter, extend)
      return [
        String(p.id ?? p.tid ?? ''),
        String(p.page ?? '1'),
        Boolean(p.filter),
        p.filters && typeof p.filters === 'object' ? p.filters : {},
      ];
    case 'detail':
      // TVBox: detailContent(ids) —— 数组
      return [Array.isArray(p.ids) ? p.ids : [String(p.id ?? '')]];
    case 'search':
      // TVBox: searchContent(key, quick, pg)
      return [
        String(p.keyword ?? p.wd ?? ''),
        Boolean(p.quick),
        p.page == null ? '1' : String(p.page),
      ];
    case 'play':
      // TVBox: playerContent(flag, id, vipFlags)
      return [String(p.flag ?? ''), String(p.id ?? ''), []];
    default:
      return [];
  }
}

/** 站源返回值 → 宿主期望的 Result 形状（§8.3）。 */
function normalizeResult(result, hostMethod) {
  const scriptMethod = SCRIPT_METHODS[hostMethod];
  if (result == null) {
    // TVBox 站源常在无数据时返回 null；映射为空 Result 而不是错误。
    return { list: [] };
  }
  if (typeof result !== 'object' || Array.isArray(result)) {
    if (Array.isArray(result)) return { list: result };
    throw new ScriptError(
      `站源 ${scriptMethod}() 返回了非对象值：${typeof result}`,
      { hostMethod },
    );
  }
  const out = { list: [] };
  if (Array.isArray(result.class)) out.class = result.class;
  if (result.filters && typeof result.filters === 'object') out.filters = result.filters;
  if (Array.isArray(result.list)) out.list = result.list;
  if (result.page != null) out.page = result.page;
  if (result.pagecount != null) out.pagecount = result.pagecount;
  if (result.limit != null) out.limit = result.limit;
  if (result.total != null) out.total = result.total;
  if (hostMethod === 'play') {
    // 播放结果是扁平对象（url/header/parse/…），不是 list。
    return { ...out, ...result, list: [] };
  }
  return out;
}

function wrapError(error, hostMethod) {
  if (error && ['SPIDER_TIMEOUT', 'SPIDER_CANCELLED', 'SPIDER_RESOURCE_LIMIT'].includes(error.code)) {
    const wrapped = new ScriptError(error.message, { hostMethod, stage: 'wasm', code: error.code });
    wrapped.code = error.code;
    return wrapped;
  }
  if (error instanceof UnsupportedGlobalError) {
    return new ScriptError(error.message, { hostMethod, unsupportedGlobal: true });
  }
  if (error instanceof ScriptError) return error;
  const message = error && error.message ? error.message : String(error);
  return new ScriptError(
    `站源 ${SCRIPT_METHODS[hostMethod] || hostMethod}() 抛出异常：${message}`,
    {
      hostMethod,
      scriptStack:
        error && error.stack
          ? String(error.stack).split('\n').slice(0, 6).join(' | ')
          : undefined,
    },
  );
}

async function callMethod(hostMethod, params) {
  const scriptMethod = SCRIPT_METHODS[hostMethod];
  if (!scriptMethod) throw new ScriptError(`未实现的方法：${hostMethod}`);
  const fn = spiderContext[scriptMethod];
  if (typeof fn !== 'function') {
    throw new ScriptError(
      `站源未导出 ${scriptMethod}()（宿主方法 ${hostMethod}）`,
      { scriptMethod, hostMethod },
    );
  }
  let result;
  try {
    result = fn.apply(spiderContext, scriptArgs(hostMethod, params));
    if (result && typeof result.then === 'function') {
      // `node-tvbox` 的站源几乎全是 async（bili.js 12 个方法全 async）。沙箱没有注入
      // 定时器，`await` 只依赖微任务，所以可以直接等——阻塞式 req 仍是同步的。
      // `runtime: node` 保持旧语义：Promise 明确判错，不静默吞掉。
      if (!spiderTvbox) {
        throw new ScriptError(
          `站源 ${scriptMethod}() 返回 Promise；桌面端只支持同步站源（异步站源需另开 ABI）`,
          { hostMethod },
        );
      }
      result = await result;
    }
  } catch (error) {
    throw wrapError(error, hostMethod);
  }
  // A spider may catch an operation exception, but exhausting the operation budget
  // still fails the call. The next serialized call gets a fresh execution budget.
  if (wasmExecution && wasmExecution.failure) throw wrapError(wasmExecution.failure, hostMethod);
  // TVBox 站源习惯返回 `JSON.stringify(...)` 字符串（bili.js 每个方法都是），
  // 这里只在 node-tvbox 运行时解析：`runtime: node` 下字符串结果仍按旧语义报错。
  if (spiderTvbox && typeof result === 'string') {
    const text = result.trim();
    if (text.length === 0) {
      result = null;
    } else {
      try {
        result = JSON.parse(text);
      } catch {
        throw new ScriptError(
          `站源 ${scriptMethod}() 返回了无法解析的 JSON 字符串：${text.slice(0, 120)}`,
          { hostMethod },
        );
      }
    }
  }
  return normalizeResult(result, hostMethod);
}

// ---------------------------------------------------------------------------
// 与宿主主线程的消息循环
// ---------------------------------------------------------------------------

/**
 * 异步站源的调用串行化：同一个 context 里不允许两条调用交错执行。
 * 同步站源走同一条链（`then` 立即执行），行为与直接调用等价。
 */
let callChain = Promise.resolve();
function serialize(task) {
  const run = callChain.then(task, task);
  callChain = run.then(
    () => {},
    () => {},
  );
  return run;
}

parentPort.on('message', (message) => {
  if (!message || typeof message !== 'object') return;
  if (message.type === 'load') {
    wasmExecution = { remainingMs: WASM_LIMITS.executionMs, deadline: Date.now() + WASM_LIMITS.executionMs };
    try {
      const manifest = message.manifest || {};
      spiderKey = String(manifest.key || 'js-spider');
      // `node-tvbox` 才装 TVBox 全局面 + ESM 模块系统；`node` 走旧路径。
      const runtime = String(manifest.runtime || workerData.runtime || 'node');
      const tvbox = workerData.tvbox === true || runtime.startsWith('node-tvbox');
      const assetsRoot = message.assetsRoot || workerData.assetsRoot || null;
      const { context, storage } = loadSpider({
        entryPath: message.entryPath,
        tvbox,
        assetsDir: assetsRoot,
      });
      if (wasmExecution.failure) throw wasmExecution.failure;
      spiderContext = context;
      spiderStorage = storage;
      spiderTvbox = tvbox;
      if (typeof context.init === 'function') {
        context.__spiderInit = context.init;
      }
      parentPort.postMessage({ type: 'loaded', ok: true });
    } catch (error) {
      parentPort.postMessage({
        type: 'loaded',
        ok: false,
        error: error.message,
        details: error.details || {},
      });
    }
    wasmExecution = null;
    return;
  }

  if (message.type === 'init') {
    void serialize(async () => {
      // req()/async setup consumes the host's initialization wall deadline, not
      // the separate 1s cumulative budget for native WASM execution.
      wasmExecution = { remainingMs: WASM_LIMITS.executionMs, deadline: Number(message.expiresAt) || Date.now() + 30000 };
      try {
        const extend = message.extend == null ? '' : String(message.extend);
        if (typeof spiderContext.__spiderInit === 'function') {
          const outcome = spiderContext.__spiderInit.call(spiderContext, extend);
          // TVBox 站源的 init 常是 async；等它完成再放行后续调用（同步 init 是 no-op）。
          if (outcome && typeof outcome.then === 'function') await outcome;
        }
        if (wasmExecution.failure) throw wasmExecution.failure;
        parentPort.postMessage({ type: 'init-result', ok: true });
      } catch (error) {
        parentPort.postMessage({
          type: 'init-result',
          ok: false,
          error: error.message,
        });
      }
      finally { wasmExecution = null; }
    });
    return;
  }

  if (message.type === 'call') {
    const { id, method, params } = message;
    void serialize(async () => {
      wasmExecution = {
        remainingMs: WASM_LIMITS.executionMs,
        deadline: Number(message.expiresAt) || Date.now() + WASM_LIMITS.executionMs,
        cancel: message.cancelSignal ? new Int32Array(message.cancelSignal) : null,
      };
      try {
        const result = await callMethod(method, params);
        parentPort.postMessage({ type: 'call-result', id, ok: true, result });
      } catch (error) {
        parentPort.postMessage({
          type: 'call-result',
          id,
          ok: false,
          error: error.message,
          details: error.details || {},
          timeout: error.code === 'SPIDER_TIMEOUT',
          resource: error.code === 'SPIDER_RESOURCE_LIMIT',
          scriptError: error instanceof ScriptError,
        });
      }
      finally { wasmExecution = null; }
    });
    return;
  }

  if (message.type === 'shutdown') {
    shuttingDown = true;
    if (spiderStorage) spiderStorage.clear();
    cleanupFiles(...[...pendingRequests.values()].flatMap((p) => [p.metaPath, p.bodyPath]));
    pendingRequests.clear();
    try {
      fs.rmSync(responseDir, { recursive: true, force: true });
    } catch {
      // 忽略：工作目录由宿主清理。
    }
    parentPort.postMessage({ type: 'shutdown-done' });
    process.exit(0);
  }
});

parentPort.postMessage({ type: 'ready' });
void shuttingDown;
