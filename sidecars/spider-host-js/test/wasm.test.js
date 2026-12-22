'use strict';

// Only self-authored numeric fixtures; no remote sources, WAT tools, or dependencies.
const assert = require('node:assert/strict');
const { spawn } = require('node:child_process');
const { EventEmitter, once } = require('node:events');
const fs = require('node:fs');
const http = require('node:http');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');

const root = path.resolve(__dirname, '..');
const u32 = (value) => {
  const out = [];
  do { const next = value >>> 7; out.push((value & 127) | (next ? 128 : 0)); value = next; } while (value);
  return out;
};
const vector = (items) => [...u32(items.length), ...items.flat()];
const text = (value) => [...u32(Buffer.byteLength(value)), ...Buffer.from(value)];
const section = (id, bytes) => [id, ...u32(bytes.length), ...bytes];
const signature = (params, results) => [0x60, ...vector(params.map((x) => [x])), ...vector(results.map((x) => [x]))];
const exported = (name, kind, index) => [...text(name), kind, ...u32(index)];
const body = (instructions) => { const bytes = [0, ...instructions, 0x0b]; return [...u32(bytes.length), ...bytes]; };
function moduleBytes(sections) {
  const bytes = [0, 97, 115, 109, 1, 0, 0, 0, ...sections.flatMap(([id, content]) => section(id, content))];
  // Catch fixture mistakes before invoking the application, not as a test expectation.
  new WebAssembly.Module(Uint8Array.from(bytes));
  return bytes;
}
const math = moduleBytes([
  [1, vector([signature([0x7f], [0x7f]), signature([0x7f, 0x7f], [0x7f])])],
  [2, vector([[...text('env'), ...text('bump'), 0, 0]])],
  [3, vector([[1]])],
  [7, vector([exported('calc', 0, 1)])],
  [10, vector([body([0x20, 0, 0x20, 1, 0x6a, 0x10, 0])])],
]);
const memory = moduleBytes([
  [1, vector([signature([0x7f, 0x7f], []), signature([0x7f], [0x7f])])],
  [3, vector([[0], [1], [1]])],
  [5, vector([[1, 1, 2]])],
  [7, vector([exported('memory', 2, 0), exported('store', 0, 0), exported('load', 0, 1), exported('grow', 0, 2)])],
  [10, vector([body([0x20, 0, 0x20, 1, 0x36, 2, 0]), body([0x20, 0, 0x28, 2, 0]), body([0x20, 0, 0x40, 0])])],
  [11, vector([[0, 0x41, 4, 0x0b, 4, 42, 0, 0, 0]])],
]);
const importedMemory = moduleBytes([
  [1, vector([signature([0x7f], [0x7f])])],
  [2, vector([[...text('env'), ...text('memory'), 2, 1, 1, 2], [...text('env'), ...text('base'), 3, 0x7f, 1]])],
  [3, vector([[0]])],
  [7, vector([exported('memory', 2, 0), exported('base', 3, 0), exported('read', 0, 0)])],
  [10, vector([body([0x20, 0, 0x28, 2, 0, 0x23, 0, 0x6a])])],
]);
const table = moduleBytes([
  [1, vector([signature([], [0x7f]), signature([0x7f], [0x7f])])],
  [3, vector([[0], [1]])],
  [4, vector([[0x70, 1, 1, 2]])],
  [7, vector([exported('seven', 0, 0), exported('indirect', 0, 1), exported('table', 1, 0)])],
  [9, vector([[0, 0x41, 0, 0x0b, 1, 0]])],
  [10, vector([body([0x41, 7]), body([0x20, 0, 0x11, 0, 0])])],
]);
const looping = moduleBytes([
  [1, vector([signature([], [])])],
  [2, vector([[...text('env'), ...text('started'), 0, 0]])],
  [3, vector([[0]])],
  [7, vector([exported('loop', 0, 1)])],
  [10, vector([body([0x10, 0, 0x03, 0x40, 0x0c, 0, 0x0b])])],
]);
const unboundedMemory = moduleBytes([[5, vector([[0, 1]])], [7, vector([exported('memory', 2, 0)])]]);
const clampedGrowth = moduleBytes([
  [1, vector([signature([0x7f], [0x7f])])], [3, vector([[0]])], [5, vector([[0, 1]])],
  [7, vector([exported('grow', 0, 0), exported('memory', 2, 0)])],
  [10, vector([body([0x20, 0, 0x40, 0])])],
]);
const importedTable = moduleBytes([
  [1, vector([signature([], [0x7f]), signature([0x7f], [0x7f])])],
  [2, vector([[...text('env'), ...text('table'), 1, 0x70, 1, 1, 2]])],
  [3, vector([[1]])],
  [7, vector([exported('call', 0, 0), exported('table', 1, 0)])],
  [10, vector([body([0x20, 0, 0x11, 0, 0])])],
]);
const sharedMemory = moduleBytes([[5, vector([[3, 1, 2]])]]);
const numeric = moduleBytes([
  [1, vector([signature([0x7e, 0x7e], [0x7e]), signature([0x7c, 0x7c], [0x7c]), signature([], [0x7f, 0x7f])])],
  [3, vector([[0], [1], [2]])],
  [7, vector([exported('wide', 0, 0), exported('float', 0, 1), exported('pair', 0, 2)])],
  [10, vector([body([0x20, 0, 0x20, 1, 0x7c]), body([0x20, 0, 0x20, 1, 0xa2]), body([0x41, 5, 0x41, 8])])],
]);

class Client extends EventEmitter {
  constructor(source, runtime = 'node-tvbox') {
    super();
    this.directory = fs.mkdtempSync(path.join(os.tmpdir(), 'webhtv-js-wasm-'));
    this.pending = new Map(); this.sequence = 0; this.frames = []; this.logs = ''; this.buffer = Buffer.alloc(0);
    fs.writeFileSync(path.join(this.directory, 'spider.js'), source);
    fs.writeFileSync(path.join(this.directory, 'manifest.json'), JSON.stringify({
      key: 'local-wasm-regression', runtime, capabilities: ['home', 'category', 'detail', 'search', 'play'],
      permissions: { network: true, localProxy: false, process: false, clipboard: false, storage: 'cache-only' },
    }));
    this.child = spawn(process.execPath, [path.join(root, 'host.js'), '--entry', path.join(this.directory, 'spider.js'), '--manifest', path.join(this.directory, 'manifest.json')], { cwd: this.directory, stdio: ['pipe', 'pipe', 'pipe'] });
    this.child.stderr.on('data', (chunk) => { this.logs += chunk.toString(); this.emit('log'); });
    this.child.stdout.on('data', (chunk) => this.decode(chunk));
    this.child.on('exit', (code, signal) => {
      for (const entry of this.pending.values()) { clearTimeout(entry.timer); entry.reject(new Error(`host exit ${code}/${signal}: ${this.logs.slice(-1500)}`)); }
      this.pending.clear();
    });
  }
  decode(chunk) {
    this.buffer = Buffer.concat([this.buffer, chunk]);
    for (;;) {
      const end = this.buffer.indexOf('\r\n\r\n'); if (end < 0) return;
      const size = Number(/Content-Length: (\d+)/i.exec(this.buffer.subarray(0, end).toString())[1]);
      if (this.buffer.length < end + 4 + size) return;
      const value = JSON.parse(this.buffer.subarray(end + 4, end + 4 + size)); this.buffer = this.buffer.subarray(end + 4 + size);
      this.frames.push(value);
      const pending = this.pending.get(value.id); if (!pending) continue;
      this.pending.delete(value.id); clearTimeout(pending.timer); pending.resolve(value);
    }
  }
  send(message) { const body = Buffer.from(JSON.stringify(message)); this.child.stdin.write(`Content-Length: ${body.length}\r\n\r\n`); this.child.stdin.write(body); }
  request(method, params = {}, options = {}) {
    const id = options.id || `r${++this.sequence}`;
    const response = new Promise((resolve, reject) => {
      const timer = setTimeout(() => { this.pending.delete(id); reject(new Error(`No ${method} response: ${this.logs.slice(-1500)}`)); }, 6000);
      this.pending.set(id, { resolve, reject, timer });
    });
    this.send({ jsonrpc: '2.0', id, method, params, ...options }); return response;
  }
  async waitForLog(message) {
    if (this.logs.includes(message)) return;
    await new Promise((resolve, reject) => {
      const onLog = () => { if (this.logs.includes(message)) { clearTimeout(timer); this.off('log', onLog); resolve(); } };
      const timer = setTimeout(() => { this.off('log', onLog); reject(new Error(`Missing log ${message}: ${this.logs.slice(-1000)}`)); }, 4000);
      this.on('log', onLog); onLog();
    });
  }
  async close() {
    for (const entry of this.pending.values()) clearTimeout(entry.timer);
    if (this.child.exitCode === null && this.child.signalCode === null) { const closed = once(this.child, 'exit'); this.child.kill('SIGKILL'); await closed; }
    // The absolute target is the task's own mkdtemp directory, never user data.
    assert.equal(path.dirname(this.directory), path.resolve(os.tmpdir()));
    assert.ok(path.basename(this.directory).startsWith('webhtv-js-wasm-'));
    fs.rmSync(this.directory, { recursive: true, force: true });
  }
}
function spider(home, extra = '') {
  return [extra, 'module.exports.__jsEvalReturn = () => ({', "category() { return {list: []}; }, detail() { return {list: []}; }, play() { return {url: 'local'}; },", 'search() { return {list: []}; },', `async home() { ${home} }`, '});'].join('\n');
}
async function start(t, source, runtime) {
  const client = new Client(source, runtime); t.after(() => client.close());
  const initialized = await client.request('initialize'); assert.ok(initialized.result, JSON.stringify(initialized)); return client;
}
function row(response) { assert.ok(response.result, JSON.stringify(response)); return response.result.list[0]; }

async function slowWasmServer(t, bytes) {
  const timers = new Set();
  const server = http.createServer((_request, response) => {
    const timer = setTimeout(() => {
      timers.delete(timer);
      response.writeHead(200, {'Content-Type': 'application/json'});
      response.end(JSON.stringify(bytes));
    }, 1150);
    timers.add(timer);
  });
  t.after(async () => {
    for (const timer of timers) clearTimeout(timer);
    if (!server.listening) return;
    const closed = once(server, 'close'); server.close(); server.closeAllConnections(); await closed;
  });
  await new Promise((resolve, reject) => { server.once('error', reject); server.listen(0, '127.0.0.1', resolve); });
  return `http://127.0.0.1:${server.address().port}/self-authored-wasm`;
}

test('WASM async init excludes slow local I/O from its native execution budget', async (t) => {
  const url = await slowWasmServer(t, math);
  const source = [
    'let instance; let ioMs;',
    'module.exports.__jsEvalReturn = () => ({',
    `async init() { const start = Date.now(); const response = req(${JSON.stringify(url)}); ioMs = Date.now() - start; await Promise.resolve(); instance = new WebAssembly.Instance(new WebAssembly.Module(Uint8Array.from(JSON.parse(response.content))), {env: {bump: x => x + 5}}); },`,
    'home() {return {list: [{value: instance.exports.calc(6, 7), slowIO: ioMs > 1100}]};}, category() {return {list: []};}, search() {return {list: []};}',
    '});',
  ].join('\n');
  const client = await start(t, source);
  assert.deepEqual(row(await client.request('home')), {value: 18, slowIO: true});
});

test('WASM async init still enforces one second of native CPU after slow local I/O', async (t) => {
  const url = await slowWasmServer(t, looping);
  const source = [
    'module.exports.__jsEvalReturn = () => ({',
    `async init() { const response = req(${JSON.stringify(url)}); await Promise.resolve(); const instance = new WebAssembly.Instance(new WebAssembly.Module(Uint8Array.from(JSON.parse(response.content))), {env: {started: () => log("slow-init-native-start")}}); instance.exports.loop(); },`,
    'home() {return {list: []};}, category() {return {list: []};}, search() {return {list: []};}',
    '});',
  ].join('\n');
  const client = new Client(source); t.after(() => client.close());
  const response = client.request('initialize'); await client.waitForLog('slow-init-native-start');
  const started = process.hrtime.bigint(); const outcome = await response;
  assert.ok(Number(process.hrtime.bigint() - started) / 1e6 >= 750, 'native loop should receive its own ~1s budget after I/O');
  assert.match(client.logs, /slow-init-native-start/);
  assert.match(outcome.error?.message || '', /WASM execution time budget exhausted/);
});

test('WASM async init still respects a shorter host wall deadline after slow local I/O', async (t) => {
  const url = await slowWasmServer(t, math);
  const source = [
    'module.exports.__jsEvalReturn = () => ({',
    `async init() {const response = req(${JSON.stringify(url)}); await Promise.resolve(); new WebAssembly.Instance(new WebAssembly.Module(Uint8Array.from(JSON.parse(response.content))), {env: {bump: x => x}});},`,
    'home() {return {list: []};}, category() {return {list: []};}, search() {return {list: []};}',
    '});',
  ].join('\n');
  const client = new Client(source); t.after(() => client.close());
  const response = await client.request('initialize', {}, {deadlineMs: 800});
  assert.match(response.error?.message || '', /WASM execution time budget exhausted/);
});

test('WASM failed linking rolls back unbounded memory and table reservations', async (t) => {
  const bytes = moduleBytes([
    [2, vector([[...text('env'), ...text('offset'), 3, 0x7f, 1]])],
    [4, vector([[0x70, 0, 1]])], [5, vector([[0, 1]])],
    [7, vector([exported('memory', 2, 0), exported('table', 1, 0), exported('offset', 3, 0)])],
  ]);
  const client = await start(t, spider([
    `const module = new WebAssembly.Module(Uint8Array.from(${JSON.stringify(bytes)})); const failures = [];`,
    'for (let i = 0; i < 2; i++) { try {new WebAssembly.Instance(module, {env: {offset: 1}});} catch (e) {failures.push(e.name);} }',
    'const offset = new WebAssembly.Global({value: "i32", mutable: true}, 7); const a = new WebAssembly.Instance(module, {env: {offset}}); const b = new WebAssembly.Instance(module, {env: {offset}});',
    'let limited = false; try {new WebAssembly.Instance(module, {env: {offset}});} catch (e) {limited = /reservation budget/i.test(e.message);}',
    'return {list: [{failures, fixed: a.exports.offset === offset && b.exports.offset === offset, memoryPages: a.exports.memory.buffer.byteLength / 65536, tableLength: b.exports.table.length, limited}]};',
  ].join('\n')));
  assert.deepEqual(row(await client.request('home')), {failures: ['LinkError', 'LinkError'], fixed: true, memoryPages: 1, tableLength: 1, limited: true});
});

test('WASM failed memory and table handle registration rolls back each reservation', async (t) => {
  const privateBytes = moduleBytes([[4, vector([[0x70, 0, 1]])], [5, vector([[0, 1]])]]);
  const source = [
    'let handles = 0; module.exports.__jsEvalReturn = () => ({',
    'home() {for (let i = 0; i < 512; i++) {new WebAssembly.Global({value: "i32"}); handles++;} return {list: [{handles}]};},',
    `category() {const failures = []; for (let i = 0; i < 2; i++) {try {new WebAssembly.Memory({initial: 1});} catch (e) {failures.push(/handle budget/i.test(e.message));} try {new WebAssembly.Table({element: "anyfunc", initial: 1});} catch (e) {failures.push(/handle budget/i.test(e.message));}} const bytes = Uint8Array.from(${JSON.stringify(privateBytes)}); const a = wasm.instantiate(bytes); const b = wasm.instantiate(bytes); let limited = false; try {wasm.instantiate(bytes);} catch (e) {limited = /reservation budget/i.test(e.message);} const pages = a.byteLength / 65536; a.close(); b.close(); return {list: [{failures, pages, limited}]};},`,
    'search() {return {list: []};}});',
  ].join('\n');
  const client = await start(t, source);
  for (let i = 1; i <= 8; i++) assert.deepEqual(row(await client.request('home')), {handles: i * 512});
  assert.deepEqual(row(await client.request('category')), {failures: [true, true, true, true], pages: 1, limited: true});
});

test('WASM failed instance handle registration rolls back its memory and table maxima', async (t) => {
  const bytes = moduleBytes([[4, vector([[0x70, 0, 1]])], [5, vector([[0, 1]])]]);
  const source = [
    `const bytes = Uint8Array.from(${JSON.stringify(bytes)}); const compiled = new WebAssembly.Module(bytes); let globals = 0;`,
    'module.exports.__jsEvalReturn = () => ({',
    'home() {for (let i = 0; i < 512 && globals < 4095; i++) {new WebAssembly.Global({value: "i32"}); globals++;} return {list: [{globals}]};},',
    'category() {const failures = []; for (let i = 0; i < 2; i++) {try {new WebAssembly.Instance(compiled);} catch (e) {failures.push(/handle budget/i.test(e.message));}} const a = wasm.instantiate(bytes); const b = wasm.instantiate(bytes); let limited = false; try {wasm.instantiate(bytes);} catch (e) {limited = /reservation budget/i.test(e.message);} a.close(); b.close(); return {list: [{failures, limited}]};},',
    'search() {return {list: []};}});',
  ].join('\n');
  const client = await start(t, source);
  for (let i = 1; i <= 8; i++) assert.deepEqual(row(await client.request('home')), {globals: Math.min(4095, i * 512)});
  assert.deepEqual(row(await client.request('category')), {failures: [true, true], limited: true});
});

test('Android lowercase wasm API keeps signatures, copy-based memory, grow, and explicit close', async (t) => {
  const client = await start(t, spider([
    `const arithmetic = wasm.instantiate(Uint8Array.from(${JSON.stringify(math)}), {env: {bump: x => x + 5}});`,
    `const memory = wasm.instantiate(Uint8Array.from(${JSON.stringify(memory)}));`,
    'const value = arithmetic.call("calc", 6, 7); const signatures = arithmetic.exports;',
    'const initial = [...memory.read(4, 4)]; const copy = memory.read(4, 4); copy[0] = 99;',
    'const unchanged = [...memory.read(4, 4)]; memory.write(0, Uint8Array.from([7,0,0,0]));',
    'const loaded = memory.call("load", 0); const before = memory.byteLength; const previous = memory.grow(1); const after = memory.byteLength;',
    'let bounds = false; try {memory.read(after, 1);} catch (e) {bounds = true;}',
    'memory.close(); memory.close(); let closed = false; try {memory.call("load", 0);} catch (e) {closed = /closed/i.test(e.message);}',
    'arithmetic.close(); return {list: [{value, signatures, initial, unchanged, loaded, before, previous, after, bounds, closed}]};',
  ].join('\n')));
  assert.deepEqual(row(await client.request('home')), {value: 18, signatures: {calc: {params: ['i32', 'i32'], results: ['i32']}}, initial: [42,0,0,0], unchanged: [42,0,0,0], loaded: 7, before: 65536, previous: 1, after: 131072, bounds: true, closed: true});
});

test('Android lowercase wasm reads unexported memory and rejects argument, transfer, and option limits', async (t) => {
  const hidden = moduleBytes([[5, vector([[1, 1, 2]])]]);
  const client = await start(t, spider([
    `const hidden = wasm.instantiate(Uint8Array.from(${JSON.stringify(hidden)}));`,
    `const bytes = Uint8Array.from(${JSON.stringify(math)}); const numeric = wasm.instantiate(bytes, {env: {bump: x => x}});`,
    'hidden.write(0, Uint8Array.from([11])); const value = hidden.read(0, 1)[0]; const results = {};',
    'for (const [key, call] of Object.entries({args: () => numeric.call("calc", 1), read: () => hidden.read(0, 16777217), offset: () => hidden.read(-1, 1), timeout: () => wasm.instantiate(bytes, {}, {timeoutMs: 30001})})) {try {call();} catch (e) {results[key] = true;}}',
    'return {list: [{value, results, signatures: hidden.exports}]};',
  ].join('\n')));
  assert.deepEqual(row(await client.request('home')), {value: 11, results: {args: true, read: true, offset: true, timeout: true}, signatures: {}});
});

test('Android lowercase wasm close releases private sessions and respects the 64-session cap', async (t) => {
  const client = await start(t, spider([
    `const bytes = Uint8Array.from(${JSON.stringify(math)}); const imports = {env: {bump: x => x}};`,
    'const sessions = []; for (let i = 0; i < 64; i++) sessions.push(wasm.instantiate(bytes, imports));',
    'let limited = false; try {wasm.instantiate(bytes, imports);} catch (e) {limited = /session budget/i.test(e.message);}',
    'for (const session of sessions) session.close(); const reopened = wasm.instantiate(bytes, imports); const value = reopened.call("calc", 2, 3); reopened.close();',
    'return {list: [{limited, value}]};',
  ].join('\n')));
  assert.deepEqual(row(await client.request('home')), {limited: true, value: 5});
});

test('Android lowercase wasm per-instance timeout is bounded by the shared call budget', async (t) => {
  const client = await start(t, spider([
    `const instance = wasm.instantiate(Uint8Array.from(${JSON.stringify(looping)}), {env: {started: () => log("compat-loop")}}, {timeoutMs: 30});`,
    'instance.call("loop"); return {list: [{late: true}]};',
  ].join('\n')));
  assert.equal((await client.request('home')).error?.code, 'SPIDER_TIMEOUT');
});

test('Android lowercase wasm can release a timed-out session in finally before the next call', async (t) => {
  const source = [
    `const bytes = Uint8Array.from(${JSON.stringify(looping)}); const imports = {env: {started: () => {}}}; const loop = wasm.instantiate(bytes, imports, {timeoutMs: 20});`,
    'module.exports.__jsEvalReturn = () => ({home() { try {loop.call("loop");} finally {loop.close();} }, category() {return {list: []};}, search() { const sessions = []; for (let i = 0; i < 64; i++) sessions.push(wasm.instantiate(bytes, imports)); for (const session of sessions) session.close(); return {list: [{ok: true}]}; }});',
  ].join('\n');
  const client = await start(t, source);
  assert.equal((await client.request('home')).error?.code, 'SPIDER_TIMEOUT');
  assert.deepEqual(row(await client.request('search')), {ok: true});
});

test('Android lowercase wasm defers close inside an import callback until native work returns', async (t) => {
  const callbackMemory = moduleBytes([
    [1, vector([signature([0x7f], [0x7f]), signature([0x7f, 0x7f], [0x7f])])],
    [2, vector([[...text('env'), ...text('bump'), 0, 0]])], [3, vector([[1]])], [5, vector([[0, 1]])],
    [7, vector([exported('calc', 0, 1)])], [10, vector([body([0x20, 0, 0x20, 1, 0x6a, 0x10, 0])])],
  ]);
  const client = await start(t, spider([
    `const bytes = Uint8Array.from(${JSON.stringify(callbackMemory)}); const idle = {env: {bump: x => x}}; let deferred = false; let current;`,
    'const other = wasm.instantiate(bytes, idle); current = wasm.instantiate(bytes, {env: {bump: x => {current.close(); try {wasm.instantiate(bytes, idle);} catch (e) {deferred = /budget/i.test(e.message);} return x;}}});',
    'const value = current.call("calc", 2, 3); const reopened = wasm.instantiate(bytes, idle); reopened.close(); other.close(); return {list: [{value, deferred}]};',
  ].join('\n')));
  assert.deepEqual(row(await client.request('home')), {value: 5, deferred: true});
});

test('WASM numeric arithmetic and imported callbacks work through sync and async APIs', async (t) => {
  const client = await start(t, spider([
    `const bytes = Uint8Array.from(${JSON.stringify(math)});`,
    'const mod = new WebAssembly.Module(bytes);',
    'const inst = new WebAssembly.Instance(mod, {env: {bump: x => x + 5}});',
    'const other = await WebAssembly.instantiate(await WebAssembly.compile(bytes), {env: {bump: x => x + 1}});',
    'const direct = await WebAssembly.instantiate(bytes, {env: {bump: x => x + 2}});',
    'return {list: [{sync: inst.exports.calc(6, 7), async: other.exports.calc(2, 3), bytes: direct.instance.exports.calc(3, 4), valid: WebAssembly.validate(bytes), imports: WebAssembly.Module.imports(mod), exports: WebAssembly.Module.exports(mod)}]};',
  ].join('\n')));
  assert.deepEqual(row(await client.request('home')), {sync: 18, async: 6, bytes: 9, valid: true, imports: [{module: 'env', name: 'bump', kind: 'function'}], exports: [{name: 'calc', kind: 'function'}]});
});

test('WASM memory data segments, imports, mutable globals, grow, and bounds remain real', async (t) => {
  const client = await start(t, spider([
    `const instance = new WebAssembly.Instance(new WebAssembly.Module(Uint8Array.from(${JSON.stringify(memory)})));`,
    'const before = instance.exports.load(4); instance.exports.store(0, 1234);',
    'const view = new Uint32Array(instance.exports.memory.buffer); const fromView = view[0];',
    'const previous = instance.exports.memory.grow(1); const denied = instance.exports.grow(1);',
    'let trapped = false; try { instance.exports.load(131072); } catch (e) { trapped = e instanceof WebAssembly.RuntimeError; }',
    'const imported = new WebAssembly.Memory({initial: 1, maximum: 2}); new Uint32Array(imported.buffer)[0] = 10;',
    "const global = new WebAssembly.Global({value: 'i32', mutable: true}, 3);",
    `const second = new WebAssembly.Instance(new WebAssembly.Module(Uint8Array.from(${JSON.stringify(importedMemory)})), {env: {memory: imported, base: global}});`,
    'const read = second.exports.read(0); global.value = 5;',
    'return {list: [{before, fromView, previous, denied, trapped, pages: instance.exports.memory.buffer.byteLength / 65536, read, changed: second.exports.read(0), sameMemory: second.exports.memory === imported, sameGlobal: second.exports.base === global}]};',
  ].join('\n')));
  assert.deepEqual(row(await client.request('home')), {before: 42, fromView: 1234, previous: 1, denied: -1, trapped: true, pages: 2, read: 13, changed: 15, sameMemory: true, sameGlobal: true});
});

test('WASM selected views are snapshotted and numeric i64/f64/multivalue results survive wrapping', async (t) => {
  const client = await start(t, spider([
    `const original = Uint8Array.from(${JSON.stringify(numeric)}); const padded = new Uint8Array(original.length + 6); padded.set(original, 3);`,
    'const module = new WebAssembly.Module(new DataView(padded.buffer, 3, original.length)); padded.fill(0);',
    'const instance = new WebAssembly.Instance(module); const global = new WebAssembly.Global({value: "i64"});',
    'return {list: [{wide: String(instance.exports.wide(9007199254740993n, 2n)), float: instance.exports.float(1.5, 4), pair: instance.exports.pair(), zero: String(global.value)}]};',
  ].join('\n')));
  assert.deepEqual(row(await client.request('home')), {wide: '9007199254740995', float: 6, pair: [5, 8], zero: '0'});
});

test('WASM validation is side-effect-free and module byte reservations reject a fourth large module', async (t) => {
  const client = await start(t, spider([
    'const bytes = new Uint8Array(8 * 1024 * 1024 + 13); bytes.set([0,97,115,109,1,0,0,0,0,128,128,128,4]);',
    'let valid = true; for (let i = 0; i < 5; i++) valid = WebAssembly.validate(bytes) && valid;',
    'let compiled = 0; for (let i = 0; i < 3; i++) { new WebAssembly.Module(bytes); compiled++; }',
    'let limited = false; try { new WebAssembly.Module(bytes); } catch (e) { limited = /budget|limit/i.test(e.message); }',
    'return {list: [{valid, compiled, limited}]};',
  ].join('\n')));
  assert.deepEqual(row(await client.request('home')), {valid: true, compiled: 3, limited: true});
});

test('WASM trap and uncaught resource failure use existing error envelopes', async (t) => {
  const source = [
    `const instance = new WebAssembly.Instance(new WebAssembly.Module(Uint8Array.from(${JSON.stringify(memory)})));`,
    'module.exports.__jsEvalReturn = () => ({home() { new WebAssembly.Memory({initial: 1025}); return {list: []}; }, search() {instance.exports.load(999999); return {list: []};}, category() {return {list: []};}});',
  ].join('\n');
  const client = await start(t, source);
  assert.equal((await client.request('home')).error?.code, 'SPIDER_RESOURCE_LIMIT');
  const trapped = await client.request('search'); assert.equal(trapped.error?.code, 'SPIDER_PARSE_ERROR'); assert.match(trapped.error.message, /out of bounds/);
});

test('WASM handle accounting rejects excess retained globals without growing memory', async (t) => {
  const client = await start(t, spider([
    'let limited = false; try { for (let i = 0; i < 512; i++) { new WebAssembly.Global({value: "i32"}); created++; } } catch (e) { limited = /handle budget/i.test(e.message); }',
    'return {list: [{created, limited}]};',
  ].join('\n'), 'let created = 0;'));
  for (let i = 1; i <= 8; i++) assert.deepEqual(row(await client.request('home')), {created: 512 * i, limited: false});
  assert.deepEqual(row(await client.request('home')), {created: 4096, limited: true});
});

test('WASM function tables support indirect calls and bounded JS table operations', async (t) => {
  const client = await start(t, spider([
    `const instance = new WebAssembly.Instance(new WebAssembly.Module(Uint8Array.from(${JSON.stringify(table)})));`,
    "const table = new WebAssembly.Table({element: 'anyfunc', initial: 1, maximum: 2});",
    'table.set(0, instance.exports.seven); const previous = table.grow(1, instance.exports.seven);',
    'return {list: [{indirect: instance.exports.indirect(0), fromTable: instance.exports.table.get(0)(), copied: table.get(1)(), previous, length: table.length}]};',
  ].join('\n')));
  assert.deepEqual(row(await client.request('home')), {indirect: 7, fromTable: 7, copied: 7, previous: 1, length: 2});
});

test('WASM imported tables retain callable signatures and memory.grow obeys rewritten maxima', async (t) => {
  const client = await start(t, spider([
    `const source = new WebAssembly.Instance(new WebAssembly.Module(Uint8Array.from(${JSON.stringify(table)})));`,
    `const imported = new WebAssembly.Instance(new WebAssembly.Module(Uint8Array.from(${JSON.stringify(importedTable)})), {env: {table: source.exports.table}});`,
    `const memory = new WebAssembly.Instance(new WebAssembly.Module(Uint8Array.from(${JSON.stringify(clampedGrowth)})));`,
    'return {list: [{call: imported.exports.call(0), same: imported.exports.table === source.exports.table, denied: memory.exports.grow(1024), pages: memory.exports.memory.buffer.byteLength / 65536}]};',
  ].join('\n')));
  assert.deepEqual(row(await client.request('home')), {call: 7, same: true, denied: -1, pages: 1});
});

test('WASM rejects asynchronous numeric imports instead of coercing a Promise to zero', async (t) => {
  const client = await start(t, spider([
    `const module = new WebAssembly.Module(Uint8Array.from(${JSON.stringify(math)}));`,
    'let rejected = false; try { new WebAssembly.Instance(module, {env: {bump: async x => x + 1}}).exports.calc(2, 3); } catch (e) { rejected = /synchronous|numeric/i.test(e.message); }',
    'return {list: [{rejected}]};',
  ].join('\n')));
  assert.deepEqual(row(await client.request('home')), {rejected: true});
});

test('WASM malformed bytes, input caps, unsupported shared memory, and streaming fail explicitly', async (t) => {
  const client = await start(t, spider([
    'const result = {};',
    'try { new WebAssembly.Module(Uint8Array.from([0, 1, 2])); } catch (e) { result.malformed = e.name; }',
    'result.invalid = WebAssembly.validate(Uint8Array.from([0, 1, 2]));',
    "try { new WebAssembly.Module(new Uint8Array(new SharedArrayBuffer(8))); } catch (e) { result.sharedBytes = /shared/i.test(e.message); }",
    'try { new WebAssembly.Module(new Uint8Array(16 * 1024 * 1024 + 1)); } catch (e) { result.input = /budget|limit/i.test(e.message); }',
    `try { new WebAssembly.Module(Uint8Array.from(${JSON.stringify(sharedMemory)})); } catch (e) { result.shared = /shared|unsupported/i.test(e.message); }`,
    'try { new WebAssembly.Memory({initial: 1025}); } catch (e) { result.memory = /budget|limit/i.test(e.message); }',
    'try { await WebAssembly.instantiateStreaming({}); } catch (e) { result.streaming = /unsupported/i.test(e.message); }',
    'return {list: [result]};',
  ].join('\n')));
  assert.deepEqual(row(await client.request('home')), {malformed: 'CompileError', invalid: false, sharedBytes: true, input: true, shared: true, memory: true, streaming: true});
});

test('WASM memory and table reservation budgets cover internal growth and repeated instances', async (t) => {
  const client = await start(t, spider([
    `const module = new WebAssembly.Module(Uint8Array.from(${JSON.stringify(unboundedMemory)}));`,
    'const a = new WebAssembly.Instance(module); const b = new WebAssembly.Instance(module);',
    'let moduleBudget = false; try { new WebAssembly.Instance(module); } catch (e) { moduleBudget = /budget|limit/i.test(e.message); }',
    'let internalBound = false; try { a.exports.memory.grow(1024); } catch (e) { internalBound = true; }',
    "new WebAssembly.Table({element: 'anyfunc', initial: 0, maximum: 32768}); new WebAssembly.Table({element: 'anyfunc', initial: 0, maximum: 32768});",
    "let tableBudget = false; try { new WebAssembly.Table({element: 'anyfunc', initial: 0, maximum: 1}); } catch (e) { tableBudget = /budget|limit/i.test(e.message); }",
    'return {list: [{moduleBudget, internalBound, tableBudget, isolated: b.exports.memory.buffer !== a.exports.memory.buffer}]};',
  ].join('\n')));
  assert.deepEqual(row(await client.request('home')), {moduleBudget: true, internalBound: true, tableBudget: true, isolated: true});
});

function loopingSpider() {
  return [
    `const loop = new WebAssembly.Instance(new WebAssembly.Module(Uint8Array.from(${JSON.stringify(looping)})), {env: {started: () => log('wasm-loop-start')}}).exports.loop;`,
    'module.exports.__jsEvalReturn = () => ({home() {return {list: [{ok: true}]};}, category() {return {list: []};}, search() { loop(); return {list: [{late: true}]}; }});',
  ].join('\n');
}
test('WASM infinite execution times out and the worker remains usable', async (t) => {
  const client = await start(t, loopingSpider());
  const response = await client.request('search');
  assert.equal(response.error?.code, 'SPIDER_TIMEOUT', JSON.stringify(response));
  assert.deepEqual(row(await client.request('home')), {ok: true});
});

test('WASM a caught native timeout cannot be returned as a successful call', async (t) => {
  const source = loopingSpider().replace('loop(); return {list: [{late: true}]};', 'try { loop(); } catch (_) {} return {list: [{late: true}]};');
  const client = await start(t, source);
  assert.equal((await client.request('search')).error?.code, 'SPIDER_TIMEOUT');
  assert.deepEqual(row(await client.request('home')), {ok: true});
});

test('WASM native work in the module start function is also bounded', async (t) => {
  const starting = moduleBytes([
    [1, vector([signature([], [])])], [3, vector([[0]])], [8, [0]],
    [10, vector([body([0x03, 0x40, 0x0c, 0, 0x0b])])],
  ]);
  const client = await start(t, spider([
    `new WebAssembly.Instance(new WebAssembly.Module(Uint8Array.from(${JSON.stringify(starting)})));`,
    'return {list: [{late: true}]};',
  ].join('\n')));
  assert.equal((await client.request('home')).error?.code, 'SPIDER_TIMEOUT');
});
test('WASM respects the host deadline and drops late results', async (t) => {
  const client = await start(t, loopingSpider());
  const response = await client.request('search', {}, {deadlineMs: 80, id: 'deadline'});
  assert.equal(response.error?.code, 'SPIDER_TIMEOUT', JSON.stringify(response));
  assert.deepEqual(row(await client.request('home')), {ok: true});
  assert.equal(client.frames.filter((f) => f.id === 'deadline').length, 1);
});
test('WASM cancellation interrupts bounded work without contaminating the next call', async (t) => {
  const client = await start(t, loopingSpider());
  const response = client.request('search', {}, {id: 'cancelled'}); await client.waitForLog('wasm-loop-start');
  client.send({jsonrpc: '2.0', method: '$/cancelRequest', params: {id: 'cancelled'}});
  const heartbeat = await client.request('heartbeat'); assert.equal(heartbeat.result?.ok, true);
  assert.equal((await response).error?.code, 'SPIDER_CANCELLED');
  assert.deepEqual(row(await client.request('home')), {ok: true});
  assert.equal(client.frames.filter((f) => f.id === 'cancelled').length, 1);
});

test('WASM mutable memory is isolated between sidecar sessions', async (t) => {
  const source = spider('const view = new Uint32Array(instance.exports.memory.buffer); const previous = view[0]; view[0] = previous + 1; return {list: [{previous}]};', `const instance = new WebAssembly.Instance(new WebAssembly.Module(Uint8Array.from(${JSON.stringify(memory)})));`);
  const a = await start(t, source); const b = await start(t, source);
  assert.deepEqual(row(await a.request('home')), {previous: 0}); assert.deepEqual(row(await a.request('home')), {previous: 1}); assert.deepEqual(row(await b.request('home')), {previous: 0});
});

test('WASM work can be shut down while running without a late success response', async (t) => {
  const client = await start(t, loopingSpider());
  const running = client.request('search', {}, {id: 'closing'}).catch(() => null); await client.waitForLog('wasm-loop-start');
  const exited = once(client.child, 'exit');
  assert.deepEqual((await client.request('destroy')).result, {ok: true});
  await exited; await running;
  assert.equal(client.child.exitCode, 0); assert.equal(client.frames.some((f) => f.id === 'closing' && f.result), false);
});

test('legacy TVBox ESM, base64, storage, async JSON, and network scheme guards remain intact', async (t) => {
  const client = await start(t, [
    'export default {',
    "async home() { local.set('wasm-test', 'stored'); let network = false; try { req('file:///not-accessed'); } catch (e) { network = /file:/.test(e.message); } return JSON.stringify({list: [{text: base64Decode(base64Encode('local fixture')), storage: local.get('wasm-test'), network, process: typeof process, require: typeof require, buffer: typeof Buffer, timers: typeof setTimeout}]}); },",
    'category() {return {list: []};}, search() {return {list: []};}',
    '};',
  ].join('\n'));
  assert.deepEqual(row(await client.request('home')), {text: 'local fixture', storage: 'stored', network: true, process: 'undefined', require: 'undefined', buffer: 'undefined', timers: 'undefined'});
});
test('legacy node runtime keeps disabled native WASM and synchronous JS semantics', async (t) => {
  const client = await start(t, [
    "function homeContent() { let disabled = false; try { new WebAssembly.Module(Uint8Array.from([0,97,115,109,1,0,0,0])); } catch (e) { disabled = e instanceof WebAssembly.CompileError; } setItem('a', 'old'); return {list: [{disabled, stored: getItem('a'), tvbox: typeof base64Encode}]}; }",
    'function searchContent() { return Promise.resolve({list: []}); }',
  ].join('\n'), 'node');
  assert.deepEqual(row(await client.request('home')), {disabled: true, stored: 'old', tvbox: 'undefined'});
  const error = await client.request('search'); assert.equal(error.error?.code, 'SPIDER_PARSE_ERROR'); assert.match(error.error.message, /Promise/);
});
