import http from 'node:http';
import net from 'node:net';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { promises as fs, constants } from 'node:fs';
import { spawn, spawnSync } from 'node:child_process';
import { randomBytes, randomUUID, createHash, timingSafeEqual } from 'node:crypto';

const ROOT = path.dirname(fileURLToPath(import.meta.url));
const DATA_DIR = process.env.DATA_DIR || '/data';
function integerEnv(name, fallback, min, max) {
  const value = Number(process.env[name] ?? fallback);
  if (!Number.isInteger(value) || value < min || value > max) throw new Error(name + ' 必须是 ' + min + ' 至 ' + max + ' 之间的整数');
  return value;
}
const PORT = integerEnv('PORT', 18787, 1, 65535);
const PORT_START = integerEnv('CDP_PORT_START', 19222, 1, 55535);
const PORT_END = integerEnv('CDP_PORT_END', 19240, PORT_START, 55535);
const API_TOKEN = (process.env.API_TOKEN || '').trim();
const profiles = new Map(), reservedPorts = new Set(), locks = new Map();
const delay = ms => new Promise(resolve => setTimeout(resolve, ms));
let saving = Promise.resolve(), shuttingDown = false, chromiumPath = null, chromiumVersion = null;
const fail = (message, status = 400) => Object.assign(new Error(message), { status });
function log(i, stream, message) {
  for (const line of String(message).split(/\r?\n/).filter(Boolean)) i.logs.push({ id: randomUUID(), timestamp: new Date().toISOString(), stream, message: line });
  i.logs = i.logs.slice(-500);
}
function viewport(value = {}) {
  if (!value || typeof value !== 'object' || Array.isArray(value)) throw fail('视口格式无效');
  const width = value.width ?? 1440, height = value.height ?? 900;
  if (![width, height].every(n => Number.isInteger(n) && n >= 200 && n <= 7680)) throw fail('视口宽高必须是 200 至 7680 之间的整数');
  return { width, height };
}
function string(value, label, fallback, max = 10000) {
  if (value === undefined && fallback !== undefined) return fallback;
  if (typeof value !== 'string' || value.length > max) throw fail(label + '格式无效');
  return value;
}
function browserURL(value = 'about:blank') {
  const text = string(value, '网址', 'about:blank').trim();
  try { if (!['http:', 'https:', 'about:', 'data:'].includes(new URL(text).protocol)) throw new Error(); }
  catch { throw fail('请输入完整的 http://、https://、about: 或 data: 网址'); }
  return text;
}
function config(body) {
  const name = string(body.name, '实例名称', undefined, 200).trim();
  if (!name) throw fail('实例名称不能为空');
  return { id: randomUUID(), name, group: string(body.group, '分组', '', 200), initialURL: browserURL(body.initialURL), viewport: viewport(body.viewport), proxy: string(body.proxy, '代理', '', 2000), userAgent: string(body.userAgent, 'User-Agent', '', 2000) };
}
function runtime(config) {
  return { config, status: 'stopped', process: null, debugPort: null, internalPort: null, proxy: null, proxySockets: new Set(), clients: new Set(), logs: [], targets: [], wsUrl: null, lastError: null, startedAt: null };
}
function publicInstance(i) {
  return { ...Object.fromEntries(['id', 'name', 'group', 'initialURL', 'viewport'].map(key => [key, i.config[key]])), status: i.status, pid: i.process?.pid ?? null, debugPort: i.debugPort, cdpHttpUrl: i.debugPort ? 'http://127.0.0.1:' + i.debugPort : null, wsUrl: i.wsUrl, targets: i.targets, lastError: i.lastError, startedAt: i.startedAt, logCount: i.logs.length };
}
function persist() {
  const snapshot = JSON.stringify([...profiles.values()].map(i => i.config), null, 2);
  const write = saving.catch(() => {}).then(async () => {
    const temp = path.join(DATA_DIR, 'profiles.json.tmp');
    await fs.writeFile(temp, snapshot, { mode: 0o600 });
    await fs.rename(temp, path.join(DATA_DIR, 'profiles.json'));
  });
  saving = write;
  return write;
}
function exclusive(i, task) {
  const next = (locks.get(i.config.id) || Promise.resolve()).catch(() => {}).then(task);
  locks.set(i.config.id, next);
  next.finally(() => { if (locks.get(i.config.id) === next) locks.delete(i.config.id); }).catch(() => {});
  return next;
}
function rewrite(text, i, host = '127.0.0.1:' + i.debugPort) {
  return text.replaceAll('127.0.0.1:' + i.internalPort, host).replaceAll('localhost:' + i.internalPort, host);
}
function trackSocket(i, socket) {
  i.proxySockets.add(socket);
  socket.on('error', () => {});
  socket.once('close', () => i.proxySockets.delete(socket));
  return socket;
}
function requestJSON(port, pathname, method = 'GET', timeout = 2000) {
  return new Promise((resolve, reject) => {
    const req = http.request({ hostname: '127.0.0.1', port, path: pathname, method, agent: false }, res => {
      const chunks = [];
      res.on('data', chunk => chunks.push(chunk));
      res.on('error', reject);
      res.on('end', () => {
        try {
          const body = Buffer.concat(chunks).toString();
          if (res.statusCode < 200 || res.statusCode >= 300) throw new Error('Chromium 返回 ' + res.statusCode + '：' + body.slice(0, 200));
          resolve(JSON.parse(body));
        } catch (error) { reject(error); }
      });
    });
    req.setTimeout(timeout, () => req.destroy(new Error('Chromium 连接超时')));
    req.on('error', reject);
    req.end();
  });
}
function makeProxy(i) {
  const proxy = http.createServer((req, res) => {
    if (!isLoopbackHostHeader(req)) {
      res.writeHead(403, { 'content-type': 'application/json; charset=utf-8' });
      res.end(JSON.stringify({ ok: false, error: '禁止访问：Host 头无效' }));
      return;
    }
    if (!isAuthorized(req)) {
      res.writeHead(401, { 'content-type': 'application/json; charset=utf-8' });
      res.end(JSON.stringify({ ok: false, error: '未授权：缺少有效的 API_TOKEN' }));
      return;
    }
    const host = /^[a-zA-Z0-9.\-:[\]]+$/.test(req.headers.host || '') ? req.headers.host : '127.0.0.1:' + i.debugPort;
    const headers = { ...req.headers, host: '127.0.0.1:' + i.internalPort, 'accept-encoding': 'identity' };
    const upstream = http.request({ hostname: '127.0.0.1', port: i.internalPort, path: req.url, method: req.method, headers, agent: false }, source => {
      const chunks = [];
      source.on('data', chunk => chunks.push(chunk));
      source.on('error', error => res.destroy(error));
      source.on('end', () => {
        if (res.destroyed) return;
        let body = Buffer.concat(chunks);
        if ((source.headers['content-type'] || '').includes('json') || /^\/json(?:\/|\?|$)/.test(req.url)) body = Buffer.from(rewrite(body.toString(), i, host));
        const responseHeaders = { ...source.headers, 'content-length': body.length };
        delete responseHeaders['transfer-encoding'];
        delete responseHeaders['access-control-allow-origin'];
        Object.assign(responseHeaders, corsHeaders(req));
        res.writeHead(source.statusCode || 502, responseHeaders);
        res.end(body);
      });
    });
    upstream.on('socket', socket => trackSocket(i, socket));
    upstream.setTimeout(15000, () => upstream.destroy(new Error('CDP 代理超时')));
    upstream.on('error', error => {
      if (!res.headersSent) { res.writeHead(502, { 'content-type': 'application/json; charset=utf-8' }); res.end(JSON.stringify({ ok: false, error: 'CDP 代理连接失败：' + error.message })); }
      else res.destroy(error);
    });
    req.on('aborted', () => upstream.destroy());
    res.on('close', () => { if (!res.writableEnded) upstream.destroy(); });
    req.pipe(upstream);
  });
  proxy.on('connection', socket => trackSocket(i, socket));
  proxy.on('upgrade', (req, socket, head) => {
    if (!isLoopbackHostHeader(req)) { socket.end('HTTP/1.1 403 Forbidden\r\nConnection: close\r\n\r\n'); return; }
    if (!isAuthorized(req)) { socket.end('HTTP/1.1 401 Unauthorized\r\nConnection: close\r\n\r\n'); return; }
    const upstream = trackSocket(i, net.connect(i.internalPort, '127.0.0.1'));
    const destroy = () => { socket.destroy(); upstream.destroy(); };
    socket.on('error', destroy).on('close', destroy);
    upstream.on('error', destroy).on('close', destroy);
    upstream.setTimeout(15000, destroy);
    upstream.once('connect', () => {
      upstream.setTimeout(0);
      const lines = [req.method + ' ' + req.url + ' HTTP/' + req.httpVersion];
      for (let n = 0; n < req.rawHeaders.length; n += 2) if (req.rawHeaders[n].toLowerCase() !== 'host') lines.push(req.rawHeaders[n] + ': ' + req.rawHeaders[n + 1]);
      lines.push('Host: 127.0.0.1:' + i.internalPort, '', '');
      upstream.write(lines.join('\r\n'));
      if (head.length) upstream.write(head);
      socket.pipe(upstream).pipe(socket);
    });
  });
  proxy.on('error', error => log(i, 'system', 'CDP 代理错误：' + error.message));
  return proxy;
}
async function listen(server, port, host) {
  await new Promise((resolve, reject) => {
    const error = e => { server.off('listening', ready); reject(e); };
    const ready = () => { server.off('error', error); resolve(); };
    server.once('error', error).once('listening', ready).listen(port, host);
  });
}
async function allocate(i) {
  for (let port = PORT_START; port <= PORT_END; port++) {
    if (reservedPorts.has(port) || port === PORT || port + 10000 === PORT) continue;
    reservedPorts.add(port); i.debugPort = port; i.internalPort = port + 10000;
    const probe = net.createServer();
    let proxy;
    try {
      await listen(probe, i.internalPort, '127.0.0.1');
      await new Promise(resolve => probe.close(resolve));
      proxy = makeProxy(i);
      await listen(proxy, port, '0.0.0.0');
      i.proxy = proxy;
      return;
    } catch (error) {
      if (probe.listening) await new Promise(resolve => probe.close(resolve));
      if (proxy?.listening) await new Promise(resolve => proxy.close(resolve));
      reservedPorts.delete(port); i.debugPort = null; i.internalPort = null;
      if (error.code !== 'EADDRINUSE' && error.code !== 'EACCES') throw error;
    }
  }
  throw fail('没有可用的 CDP 端口，请先停止其他实例', 409);
}
async function closeProxy(i) {
  for (const client of i.clients) client.close();
  i.clients.clear();
  const closing = i.proxy ? new Promise(resolve => i.proxy.close(resolve)) : Promise.resolve();
  for (const socket of i.proxySockets) socket.destroy();
  i.proxySockets.clear();
  await closing;
  i.proxy = null;
}
async function terminate(child) {
  if (!child || child.exitCode !== null || child.signalCode !== null || !child.pid) return;
  await new Promise(resolve => {
    const timer = setTimeout(() => child.kill('SIGKILL'), 3000);
    child.once('exit', () => { clearTimeout(timer); resolve(); });
    child.kill('SIGTERM');
  });
}
async function cleanup(i) {
  await closeProxy(i);
  await terminate(i.process);
  if (i.debugPort) reservedPorts.delete(i.debugPort);
  i.process = null; i.debugPort = null; i.internalPort = null; i.wsUrl = null; i.targets = []; i.startedAt = null;
}
async function refreshTargets(i) {
  const port = i.internalPort;
  const targets = await requestJSON(port, '/json/list');
  if (i.internalPort === port) i.targets = JSON.parse(rewrite(JSON.stringify(targets), i));
  return targets;
}
async function start(i) {
  if (shuttingDown) throw fail('服务正在关闭', 503);
  if (!profiles.has(i.config.id)) throw fail('实例已删除', 404);
  if (i.status === 'running') return;
  if (!chromiumPath) { i.status = 'error'; i.lastError = '未找到可执行的 Chromium 浏览器，请检查 CHROME_PATH'; throw fail(i.lastError, 503); }
  i.status = 'starting'; i.lastError = null;
  try {
    await allocate(i);
    const dir = path.join(DATA_DIR, 'profiles', i.config.id);
    await fs.mkdir(dir, { recursive: true });
    const defaultUA = 'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36';
    const args = ['--headless=new', '--no-sandbox', '--disable-setuid-sandbox', '--disable-dev-shm-usage', '--disable-gpu', '--disable-blink-features=AutomationControlled', '--remote-debugging-port=' + i.internalPort, '--remote-debugging-address=127.0.0.1', '--remote-allow-origins=*', '--user-data-dir=' + dir, '--window-size=' + i.config.viewport.width + ',' + i.config.viewport.height, '--no-first-run', '--no-default-browser-check', '--disable-sync', '--disable-background-networking', '--disable-popup-blocking'];
    if (i.config.proxy) args.push('--proxy-server=' + i.config.proxy);
    args.push('--user-agent=' + (i.config.userAgent || defaultUA));
    args.push(i.config.initialURL);
    const child = spawn(chromiumPath, args, { stdio: ['ignore', 'pipe', 'pipe'] });
    i.process = child;
    let processError;
    child.on('error', error => { processError = error; log(i, 'system', '浏览器启动失败：' + error.message); });
    for (const stream of ['stdout', 'stderr']) {
      child[stream].setEncoding('utf8');
      child[stream].on('data', chunk => log(i, stream, chunk));
    }
    child.once('exit', (code, signal) => {
      log(i, 'system', '浏览器退出，退出码 ' + (code ?? '无') + '，信号 ' + (signal ?? '无'));
      if (i.status === 'running') {
        i.status = 'error'; i.lastError = '浏览器意外退出（' + (signal || code) + '）';
        exclusive(i, () => cleanup(i)).catch(error => log(i, 'system', error.message));
      }
    });
    const deadline = Date.now() + 12000;
    let version;
    while (Date.now() < deadline) {
      if (shuttingDown) throw fail('服务正在关闭', 503);
      if (processError || child.exitCode !== null || child.signalCode !== null) throw new Error('Chromium 启动失败：' + (processError?.message || i.logs.at(-1)?.message || '进程已退出'));
      try { version = await requestJSON(i.internalPort, '/json/version', 'GET', Math.max(1, Math.min(600, deadline - Date.now()))); break; }
      catch { await delay(150); }
    }
    if (!version) throw new Error('Chromium 在 12 秒内未就绪，请查看日志');
    const targets = await refreshTargets(i);
    if (!targets.some(t => t.type === 'page')) { await requestJSON(i.internalPort, '/json/new?about:blank', 'PUT'); await refreshTargets(i); }
    i.wsUrl = rewrite(version.webSocketDebuggerUrl || '', i) || null;
    if (version.webSocketDebuggerUrl) {
      try {
        const downloadDir = path.join(DATA_DIR, 'downloads', i.config.id);
        await fs.mkdir(downloadDir, { recursive: true });
        const browserUrl = new URL(version.webSocketDebuggerUrl);
        const browserCdp = new CDPClient(i.internalPort, browserUrl.pathname + browserUrl.search);
        i.clients.add(browserCdp);
        try {
          await browserCdp.connect();
          await browserCdp.command('Browser.setDownloadBehavior', { behavior: 'allow', downloadPath: downloadDir, eventsEnabled: false });
          log(i, 'system', '已配置容器下载目录：' + downloadDir);
        } finally {
          browserCdp.close();
          i.clients.delete(browserCdp);
        }
      } catch (error) {
        log(i, 'system', '配置下载目录失败（已跳过）：' + error.message);
      }
    }
    await withPage(i, null, async () => {});
    if (child.exitCode !== null || child.signalCode !== null) throw new Error('Chromium 在启动过程中退出');
    i.status = 'running'; i.startedAt = new Date().toISOString();
    log(i, 'system', '实例已就绪，CDP 端口 ' + i.debugPort);
  } catch (error) {
    await cleanup(i);
    i.status = 'error'; i.lastError = error.message;
    log(i, 'system', error.message);
    throw fail(error.message, error.status || 500);
  }
}
async function stop(i) {
  i.status = 'stopping';
  await cleanup(i);
  i.status = 'stopped';
  log(i, 'system', '实例已停止');
}

// RFC6455：增量解析 TCP 数据，支持分片、粘包与 64 位长度的大截图。
class CDPClient {
  constructor(port, pathname) {
    this.port = port; this.pathname = pathname; this.pending = new Map(); this.nextId = 0;
    this.buffer = Buffer.alloc(0); this.fragments = []; this.fragmentBytes = 0; this.fragmentOpcode = null; this.closed = false;
  }
  connect() {
    return new Promise((resolve, reject) => {
      const key = randomBytes(16).toString('base64');
      const accept = createHash('sha1').update(key + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11').digest('base64');
      const req = http.request({ hostname: '127.0.0.1', port: this.port, path: this.pathname, agent: false, headers: { Connection: 'Upgrade', Upgrade: 'websocket', 'Sec-WebSocket-Version': '13', 'Sec-WebSocket-Key': key } });
      this.request = req;
      const timer = setTimeout(() => req.destroy(new Error('CDP WebSocket 握手超时')), 15000);
      this.cancelConnect = error => { clearTimeout(timer); reject(error); };
      req.once('error', error => { clearTimeout(timer); reject(error); this.close(error); });
      req.once('response', res => { clearTimeout(timer); res.resume(); reject(new Error('CDP WebSocket 握手失败：' + res.statusCode)); this.close(); });
      req.once('upgrade', (res, socket, head) => {
        clearTimeout(timer);
        if (res.headers['sec-websocket-accept'] !== accept || res.headers.upgrade?.toLowerCase() !== 'websocket') {
          socket.destroy(); reject(new Error('CDP WebSocket 握手校验失败')); this.close(); return;
        }
        this.socket = socket;
        socket.on('data', data => this.receive(data));
        socket.on('error', error => this.close(error));
        socket.on('end', () => this.close(new Error('CDP WebSocket 已断开')));
        socket.on('close', () => this.close(new Error('CDP WebSocket 已关闭')));
        if (this.closed) { socket.destroy(); reject(new Error('CDP 连接已关闭')); return; }
        if (head.length) this.receive(head);
        if (this.closed) { reject(new Error('CDP 连接已关闭')); return; }
        this.cancelConnect = null;
        resolve(this);
      });
      req.end();
    });
  }
  sendFrame(opcode, payload = Buffer.alloc(0)) {
    if (this.closed || !this.socket || this.socket.destroyed) throw new Error('CDP WebSocket 未连接');
    const body = Buffer.isBuffer(payload) ? payload : Buffer.from(payload);
    const extra = body.length < 126 ? 0 : body.length <= 65535 ? 2 : 8;
    const frame = Buffer.alloc(2 + extra + 4 + body.length);
    frame[0] = 0x80 | opcode;
    frame[1] = 0x80 | (extra === 0 ? body.length : extra === 2 ? 126 : 127);
    if (extra === 2) frame.writeUInt16BE(body.length, 2);
    if (extra === 8) frame.writeBigUInt64BE(BigInt(body.length), 2);
    const maskOffset = 2 + extra;
    randomBytes(4).copy(frame, maskOffset);
    for (let n = 0; n < body.length; n++) frame[maskOffset + 4 + n] = body[n] ^ frame[maskOffset + (n % 4)];
    this.socket.write(frame);
  }
  receive(data) {
    if (this.closed) return;
    this.buffer = this.buffer.length ? Buffer.concat([this.buffer, data]) : data;
    try {
      while (this.buffer.length >= 2) {
        const b = this.buffer, fin = Boolean(b[0] & 0x80), opcode = b[0] & 0x0f, masked = Boolean(b[1] & 0x80);
        if (b[0] & 0x70) throw new Error('不支持压缩的 WebSocket 帧');
        let length = b[1] & 0x7f, offset = 2;
        if (length === 126) { if (b.length < 4) return; length = b.readUInt16BE(2); offset = 4; }
        else if (length === 127) {
          if (b.length < 10) return;
          const big = b.readBigUInt64BE(2);
          if (big > 64n * 1024n * 1024n) throw new Error('CDP 帧超过 64 MiB 限制');
          length = Number(big); offset = 10;
        }
        if (length > 64 * 1024 * 1024 || this.fragmentBytes + length > 64 * 1024 * 1024) throw new Error('CDP 消息超过 64 MiB 限制');
        const maskOffset = offset;
        if (masked) offset += 4;
        if (b.length < offset + length) return;
        let payload = b.subarray(offset, offset + length);
        if (masked) { payload = Buffer.from(payload); for (let n = 0; n < length; n++) payload[n] ^= b[maskOffset + (n % 4)]; }
        this.buffer = b.subarray(offset + length);
        if (opcode >= 8) {
          if (!fin || length > 125) throw new Error('无效的 WebSocket 控制帧');
          if (opcode === 8) { this.sendFrame(8, payload); this.close(new Error('CDP 连接已关闭')); return; }
          if (opcode === 9) this.sendFrame(10, payload);
          else if (opcode !== 10) throw new Error('未知的 WebSocket 控制帧');
          continue;
        }
        if (opcode === 1 || opcode === 2) {
          if (this.fragmentOpcode !== null) throw new Error('WebSocket 分片顺序错误');
          this.fragmentOpcode = opcode;
        } else if (opcode !== 0 || this.fragmentOpcode === null) throw new Error('无效的 WebSocket 分片');
        this.fragments.push(payload); this.fragmentBytes += payload.length;
        if (fin) {
          const message = Buffer.concat(this.fragments, this.fragmentBytes), type = this.fragmentOpcode;
          this.fragments = []; this.fragmentBytes = 0; this.fragmentOpcode = null;
          if (type === 1) this.message(message.toString('utf8'));
        }
      }
    } catch (error) { this.close(error); }
  }
  message(text) {
    const response = JSON.parse(text), pending = this.pending.get(response.id);
    if (!pending) return;
    this.pending.delete(response.id); clearTimeout(pending.timer);
    if (response.error) pending.reject(new Error('CDP 操作失败：' + response.error.message));
    else pending.resolve(response.result || {});
  }
  command(method, params = {}) {
    if (this.closed) return Promise.reject(new Error('CDP 连接已关闭'));
    return new Promise((resolve, reject) => {
      const id = ++this.nextId;
      const timer = setTimeout(() => { this.pending.delete(id); reject(new Error('CDP 操作超时：' + method)); this.close(); }, 15000);
      this.pending.set(id, { resolve, reject, timer });
      try { this.sendFrame(1, JSON.stringify({ id, method, params })); }
      catch (error) { this.close(error); }
    });
  }
  close(error = new Error('CDP 连接已结束')) {
    if (this.closed) return;
    this.closed = true;
    this.cancelConnect?.(error); this.cancelConnect = null;
    this.request?.destroy(); this.socket?.destroy();
    for (const pending of this.pending.values()) { clearTimeout(pending.timer); pending.reject(error); }
    this.pending.clear(); this.buffer = Buffer.alloc(0); this.fragments = [];
  }
}
async function withPage(i, targetId, action) {
  if (!i.process || !i.internalPort) throw fail('请先启动实例', 409);
  const targets = await refreshTargets(i);
  const target = targets.find(t => t.type === 'page' && (!targetId || t.id === targetId));
  if (!target?.webSocketDebuggerUrl) throw fail('没有可操作的页面标签', 404);
  const endpoint = new URL(target.webSocketDebuggerUrl);
  const client = new CDPClient(i.internalPort, endpoint.pathname + endpoint.search);
  i.clients.add(client);
  try { await client.connect(); await setViewport(client, i.config.viewport); return await action(client); }
  finally { client.close(); i.clients.delete(client); }
}
async function navigate(client, url) {
  const result = await client.command('Page.navigate', { url });
  if (result.errorText) throw fail('导航失败：' + result.errorText, 502);
}
async function reload(client) { await client.command('Page.reload', { ignoreCache: false }); }
async function captureScreenshot(client) {
  const { data } = await client.command('Page.captureScreenshot', { format: 'png', captureBeyondViewport: false, fromSurface: true });
  return Buffer.from(data, 'base64');
}
async function evaluateJS(client, expression) {
  const { result = {}, exceptionDetails } = await client.command('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true, userGesture: true });
  const isError = Boolean(exceptionDetails || result.subtype === 'error');
  return { ok: !isError, type: result.type ?? null, valueJSON: result.value === undefined ? (result.unserializableValue ?? null) : JSON.stringify(result.value), description: result.description ?? null, isError, exceptionText: exceptionDetails ? (exceptionDetails.exception?.description || exceptionDetails.text || 'JavaScript 执行失败') : isError ? result.description || 'JavaScript 执行失败' : null };
}
async function dispatchClick(client, x, y) {
  await client.command('Input.dispatchMouseEvent', { type: 'mouseMoved', x, y });
  await client.command('Input.dispatchMouseEvent', { type: 'mousePressed', x, y, button: 'left', buttons: 1, clickCount: 1 });
  await client.command('Input.dispatchMouseEvent', { type: 'mouseReleased', x, y, button: 'left', buttons: 0, clickCount: 1 });
}
async function insertText(client, text, pressEnter) {
  await client.command('Input.insertText', { text });
  if (pressEnter) {
    await client.command('Input.dispatchKeyEvent', { type: 'keyDown', key: 'Enter', code: 'Enter', windowsVirtualKeyCode: 13, nativeVirtualKeyCode: 13, text: '\r', unmodifiedText: '\r' });
    await client.command('Input.dispatchKeyEvent', { type: 'keyUp', key: 'Enter', code: 'Enter', windowsVirtualKeyCode: 13, nativeVirtualKeyCode: 13 });
  }
}
async function setViewport(client, size) { await client.command('Emulation.setDeviceMetricsOverride', { ...size, deviceScaleFactor: 1, mobile: false }); }

function isLoopbackHostHeader(req) {
  return /^(?:127\.0\.0\.1|localhost|\[::1\])(?::\d+)?$/i.test(req.headers.host || '');
}
function corsHeaders(req) {
  const origin = req.headers.origin;
  const base = { 'cache-control': 'no-store', vary: 'Origin' };
  if (!origin) return base;
  try {
    const parsed = new URL(origin);
    if ((parsed.protocol === 'http:' || parsed.protocol === 'https:') && (parsed.hostname === '127.0.0.1' || parsed.hostname === 'localhost')) {
      return {
        ...base,
        'access-control-allow-origin': origin,
        'access-control-allow-methods': 'GET, POST, PUT, DELETE, OPTIONS',
        'access-control-allow-headers': 'Content-Type, Authorization, X-API-Token'
      };
    }
  } catch {}
  return base;
}
function isAuthorized(req) {
  if (!API_TOKEN) return true;
  const auth = req.headers.authorization || '';
  const bearer = auth.startsWith('Bearer ') ? auth.slice(7).trim() : '';
  const headerToken = typeof req.headers['x-api-token'] === 'string' ? req.headers['x-api-token'].trim() : '';
  const provided = bearer || headerToken;
  const expectedBuf = Buffer.from(API_TOKEN);
  const providedBuf = Buffer.from(provided);
  return expectedBuf.length === providedBuf.length && timingSafeEqual(expectedBuf, providedBuf);
}
function json(res, status, body, req = null) {
  if (res.destroyed) return;
  const headers = req ? corsHeaders(req) : { 'cache-control': 'no-store' };
  res.writeHead(status, { ...headers, 'content-type': 'application/json; charset=utf-8' }); res.end(JSON.stringify(body));
}
async function bodyJSON(req) {
  const chunks = []; let size = 0;
  for await (const chunk of req) {
    size += chunk.length;
    if (size > 2 * 1024 * 1024) throw fail('请求体不能超过 2 MiB', 413);
    chunks.push(chunk);
  }
  if (!size) return {};
  try {
    const body = JSON.parse(Buffer.concat(chunks).toString());
    if (!body || typeof body !== 'object' || Array.isArray(body)) throw new Error();
    return body;
  } catch { throw fail('请求体必须是有效的 JSON 对象'); }
}
async function allInstances(action) {
  await Promise.allSettled([...profiles.values()].map(i => exclusive(i, () => action(i))));
  return [...profiles.values()].map(publicInstance);
}
const server = http.createServer(async (req, res) => {
  try {
    if (!isLoopbackHostHeader(req)) throw fail('禁止访问：Host 头无效', 403);
    const url = new URL(req.url, 'http://127.0.0.1'), pathname = url.pathname;
    if (req.method === 'OPTIONS') { res.writeHead(204, corsHeaders(req)); res.end(); return; }
    if (shuttingDown) throw fail('服务正在关闭', 503);
    if (pathname.startsWith('/api/') && pathname !== '/api/health' && !isAuthorized(req)) {
      throw fail('未授权：缺少有效的 API_TOKEN', 401);
    }
    const body = ['POST', 'PUT', 'DELETE'].includes(req.method) ? await bodyJSON(req) : {};
    if (req.method === 'GET' && pathname === '/api/health') {
      json(res, 200, { ok: true, chromiumPath, chromiumVersion, runningCount: [...profiles.values()].filter(i => i.status === 'running').length, totalCount: profiles.size, portRange: { start: PORT_START, end: PORT_END } }, req); return;
    }
    if (pathname === '/api/instances' && req.method === 'GET') {
      await Promise.allSettled([...profiles.values()].filter(i => i.status === 'running').map(refreshTargets));
      json(res, 200, { instances: [...profiles.values()].map(publicInstance) }, req); return;
    }
    if (pathname === '/api/instances' && req.method === 'POST') {
      const i = runtime(config(body)); profiles.set(i.config.id, i);
      try { await persist(); } catch (error) { profiles.delete(i.config.id); throw error; }
      if (body.startImmediately === true) await exclusive(i, () => start(i));
      json(res, 201, { instance: publicInstance(i) }, req); return;
    }
    if (pathname === '/api/instances/batch' && req.method === 'POST') {
      if (!Number.isInteger(body.count) || body.count < 1 || body.count > 19) throw fail('批量数量必须是 1 至 19 之间的整数');
      const startIndex = body.startIndex ?? 1;
      if (!Number.isSafeInteger(startIndex) || startIndex < 0) throw fail('起始编号必须是非负整数');
      const prefix = string(body.namePrefix, '名称前缀', '浏览器', 180);
      const created = Array.from({ length: body.count }, (_, index) => runtime(config({ ...body, name: prefix + ' ' + (startIndex + index) })));
      for (const i of created) profiles.set(i.config.id, i);
      try { await persist(); } catch (error) { for (const i of created) profiles.delete(i.config.id); throw error; }
      if (body.startImmediately === true) await Promise.allSettled(created.map(i => exclusive(i, () => start(i))));
      json(res, 201, { instances: created.map(publicInstance) }, req); return;
    }
    if (req.method === 'POST' && ['/api/instances/start-all', '/api/instances/stop-all'].includes(pathname)) {
      const instances = await allInstances(pathname.endsWith('start-all') ? start : stop);
      json(res, 200, { ok: true, instances }, req); return;
    }
    const match = pathname.match(/^\/api\/instances\/([^/]+)(?:\/([^/]+)(?:\/([^/]+))?)?$/);
    if (match) {
      const i = profiles.get(decodeURIComponent(match[1]));
      if (!i) throw fail('实例不存在', 404);
      const action = match[2];
      const subParam = match[3] ? decodeURIComponent(match[3]) : null;
      if (!action && req.method === 'DELETE') {
        await exclusive(i, async () => { await stop(i); profiles.delete(i.config.id); await persist(); });
        json(res, 200, { ok: true }, req); return;
      }
      if (req.method === 'POST' && !subParam && ['start', 'stop', 'restart'].includes(action)) {
        await exclusive(i, async () => { if (action !== 'start') await stop(i); if (action !== 'stop') await start(i); });
        json(res, 200, { ok: true, instance: publicInstance(i) }, req); return;
      }
      if (action === 'logs' && !subParam && req.method === 'GET') { json(res, 200, { logs: i.logs }, req); return; }
      if (action === 'downloads' && req.method === 'GET') {
        const downloadDir = path.resolve(DATA_DIR, 'downloads', i.config.id);
        await fs.mkdir(downloadDir, { recursive: true });
        if (!subParam) {
          const entries = await fs.readdir(downloadDir, { withFileTypes: true });
          const files = [];
          for (const entry of entries) {
            if (!entry.isFile() || entry.name.endsWith('.crdownload')) continue;
            const stat = await fs.stat(path.join(downloadDir, entry.name));
            files.push({ name: entry.name, size: stat.size, modifiedAt: stat.mtime.toISOString() });
          }
          files.sort((a, b) => (b.modifiedAt || '').localeCompare(a.modifiedAt || ''));
          json(res, 200, { files }, req); return;
        }
        if (subParam.includes('/') || subParam.includes('\\') || subParam === '.' || subParam === '..' || subParam.includes('..')) {
          throw fail('文件名无效', 400);
        }
        const filePath = path.resolve(downloadDir, subParam);
        if (!filePath.startsWith(downloadDir + path.sep)) throw fail('文件路径无效', 403);
        const stat = await fs.stat(filePath).catch(() => null);
        if (!stat || !stat.isFile()) throw fail('下载文件不存在', 404);
        const fileData = await fs.readFile(filePath);
        if (!res.destroyed) {
          res.writeHead(200, {
            ...corsHeaders(req),
            'content-type': 'application/octet-stream',
            'content-disposition': `attachment; filename*=UTF-8''${encodeURIComponent(subParam)}`,
            'content-length': fileData.length
          });
          res.end(fileData);
        }
        return;
      }
      if (action === 'screenshot' && !subParam && req.method === 'GET') {
        const png = await withPage(i, url.searchParams.get('targetId'), captureScreenshot);
        if (!res.destroyed) { res.writeHead(200, { ...corsHeaders(req), 'content-type': 'image/png', 'content-length': png.length }); res.end(png); }
        return;
      }
      if (req.method === 'POST' && !subParam) {
        if (action === 'navigate') {
          if (body.url === undefined) throw fail('网址不能为空');
          const dest = browserURL(body.url); await withPage(i, body.targetId, client => navigate(client, dest));
        } else if (action === 'reload') await withPage(i, body.targetId, reload);
        else if (action === 'eval') {
          const expression = string(body.expression, 'JavaScript 表达式', undefined, 1024 * 1024);
          json(res, 200, await withPage(i, body.targetId, client => evaluateJS(client, expression)), req); return;
        } else if (action === 'click') {
          if (![body.x, body.y].every(n => typeof n === 'number' && Number.isFinite(n) && n >= 0)) throw fail('点击坐标必须是非负数');
          await withPage(i, body.targetId, client => dispatchClick(client, body.x, body.y));
        } else if (action === 'type') {
          const text = string(body.text, '输入文本', undefined, 1024 * 1024);
          await withPage(i, body.targetId, client => insertText(client, text, body.pressEnter === true));
        } else if (action === 'viewport') {
          const size = viewport(body.viewport ?? body);
          await withPage(i, body.targetId, client => setViewport(client, size)); i.config.viewport = size; await persist();
        } else throw fail('接口不存在', 404);
        json(res, 200, { ok: true }, req); return;
      }
      throw fail('不支持的请求方法或接口', 405);
    }
    if (req.method === 'GET' && ['/', '/index.html'].includes(pathname)) {
      const html = await fs.readFile(path.join(ROOT, 'public', 'index.html'));
      res.writeHead(200, { ...corsHeaders(req), 'content-type': 'text/html; charset=utf-8', 'content-length': html.length }); res.end(html); return;
    }
    throw fail('接口不存在', 404);
  } catch (error) { json(res, error.status || 500, { ok: false, error: error.status ? error.message : '操作失败：' + error.message }, req); }
});
server.requestTimeout = 30000;
server.on('clientError', (_, socket) => socket.end('HTTP/1.1 400 Bad Request\r\nConnection: close\r\n\r\n'));
async function main() {
  await fs.mkdir(path.join(DATA_DIR, 'profiles'), { recursive: true });
  for (const candidate of [...new Set([process.env.CHROME_PATH, '/usr/bin/chromium-browser', '/usr/bin/chromium', '/usr/bin/google-chrome'].filter(Boolean))]) {
    try {
      await fs.access(candidate, constants.X_OK);
      const result = spawnSync(candidate, ['--version'], { encoding: 'utf8', timeout: 5000 });
      if (result.status !== 0) continue;
      chromiumPath = candidate; chromiumVersion = result.stdout.trim() || result.stderr.trim(); break;
    } catch { /* 尝试下一个引擎路径 */ }
  }
  try {
    const saved = JSON.parse(await fs.readFile(path.join(DATA_DIR, 'profiles.json'), 'utf8'));
    if (!Array.isArray(saved)) throw new Error('配置文件必须是数组');
    for (const row of saved) {
      if (!row || !/^[a-zA-Z0-9_-]{1,100}$/.test(row.id) || profiles.has(row.id)) throw new Error('配置中的实例标识无效或重复');
      const restored = { ...config(row), id: row.id }; profiles.set(restored.id, runtime(restored));
    }
  } catch (error) { if (error.code !== 'ENOENT') throw new Error('读取持久化配置失败：' + error.message); }
  await listen(server, PORT, '0.0.0.0');
  console.log('HeadlessHub 已启动：http://127.0.0.1:' + PORT + '，Chromium：' + (chromiumVersion || '未找到'));
}
async function shutdown() {
  if (shuttingDown) return;
  shuttingDown = true;
  for (const i of profiles.values()) for (const client of i.clients) client.close();
  const closing = new Promise(resolve => server.close(resolve));
  const forcedExit = setTimeout(() => process.exit(1), 20000); forcedExit.unref();
  await Promise.allSettled([...profiles.values()].map(i => exclusive(i, () => stop(i))));
  server.closeAllConnections(); await closing; await saving.catch(() => {});
  clearTimeout(forcedExit); process.exit(0);
}
process.on('SIGTERM', shutdown); process.on('SIGINT', shutdown);
main().catch(error => { console.error('服务启动失败：' + error.message); process.exit(1); });
