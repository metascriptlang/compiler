// Runs a bundle's entry module in a headless browser and prints its console.log lines as node would.
//
//   node runPage.mjs <dir> <entry.mjs> [--timeout-ms N]
//
// <dir> is served on a free localhost port; <entry.mjs> is a path inside it. The page imports the
// entry, then signals done; lines printed after that, from promise callbacks and timers, are kept
// until SETTLE_MS pass without one, because a page has no empty event loop to exit on as node does.
// An uncaught error or a timeout prints FAIL on stderr and exits 1.
// WASMMIX_BROWSER picks the engine: 1 or chrome is Chrome (CHROME overrides its path), firefox is
// Firefox (FIREFOX overrides its path). Chrome is read over its DevTools port; Firefox no longer
// speaks CDP, so its page POSTs each line, error and the done signal back to the server instead.
// Console-only: Chrome's page gets no GPU (--disable-gpu).
import { spawn } from 'node:child_process';
import { createServer } from 'node:http';
import { mkdtempSync, readFileSync, rmSync, statSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { extname, join, resolve, sep } from 'node:path';

const types = {
	'.html': 'text/html', '.js': 'text/javascript', '.mjs': 'text/javascript', '.wasm': 'application/wasm',
	'.json': 'application/json', '.css': 'text/css', '.png': 'image/png', '.txt': 'text/plain',
};

const pageScript = (entry, post) => `
const show = (v) => typeof v === 'string' ? v
	: typeof v === 'bigint' ? v + 'n'
	: Object.is(v, -0) ? '-0'
	: v !== null && typeof v === 'object' ? (() => { try { return JSON.stringify(v); } catch { return String(v); } })()
	: String(v);
const post = ${post};
let chain = Promise.resolve();
const report = (kind, text) => {
	if (!post) return kind === 'line' ? window.__wasmmixLine(text) : kind === 'error' ? window.__wasmmixError(text) : undefined;
	chain = chain.then(() => fetch('/__' + kind, { method: 'POST', body: text, keepalive: true }));
};
console.log = (...args) => report('line', args.map(show).join(' '));
window.addEventListener('error', (e) => report('error', String(e.error?.stack ?? e.message)));
window.addEventListener('unhandledrejection', (e) => report('error', String(e.reason?.stack ?? e.reason)));
try {
	await import(${JSON.stringify('./' + entry)});
	window.__wasmmixDone = true;
} catch (e) {
	report('error', String(e?.stack ?? e));
}
report('done', '');
`;

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const SETTLE_MS = 500;
const PAGE_TARGET_WAIT_MS = 30000;
const FIREFOX_START_WAIT_MS = 120000;
const firefox = process.env.WASMMIX_BROWSER === 'firefox';

export async function runPage(dir, entry, timeoutMs = 30000) {
	const root = resolve(dir);
	const lines = [];
	let error = null;
	let fxDone = false;
	let fxRequested = false;
	const server = createServer((req, res) => {
		const path = decodeURIComponent(new URL(req.url, 'http://x').pathname);
		if (req.method === 'POST') {
			let body = '';
			req.on('data', (d) => { body += d; });
			req.on('end', () => {
				if (path === '/__line') lines.push(body);
				else if (path === '/__error') error ??= body;
				else if (path === '/__done') fxDone = true;
				res.writeHead(204).end();
			});
			return;
		}
		if (path === '/__wasmmix.html') {
			fxRequested = true;
			res.writeHead(200, { 'content-type': 'text/html' });
			res.end(`<!doctype html><meta charset="utf-8"><script type="module">${pageScript(entry, firefox)}</script>`);
			return;
		}
		const file = resolve(root, '.' + path);
		if (!file.startsWith(root + sep) || !statSync(file, { throwIfNoEntry: false })?.isFile()) {
			res.writeHead(404).end();
			return;
		}
		res.writeHead(200, { 'content-type': types[extname(file)] ?? 'application/octet-stream' });
		res.end(readFileSync(file));
	});
	await new Promise((r) => server.listen(0, '127.0.0.1', r));
	const profile = mkdtempSync(join(tmpdir(), 'wasmmix-page-'));
	const pageUrl = `http://127.0.0.1:${server.address().port}/__wasmmix.html`;
	const chrome = process.env.CHROME || 'C:/Program Files/Google/Chrome/Application/chrome.exe';
	const fx = process.env.FIREFOX || '/Applications/Firefox.app/Contents/MacOS/firefox';
	const browser = firefox
		? spawn(fx, ['--headless', '--no-remote', '--profile', profile, pageUrl], { stdio: 'ignore' })
		: spawn(chrome, [
			'--headless=new', '--disable-gpu', '--remote-debugging-port=0', `--user-data-dir=${profile}`,
			'--no-first-run', 'about:blank',
		], { stdio: 'ignore' });
	try {
		if (firefox) {
			for (let waited = 0; !fxRequested; waited += 100) {
				if (waited >= FIREFOX_START_WAIT_MS) throw new Error(`Firefox did not request the page within ${FIREFOX_START_WAIT_MS} ms of launch`);
				if (browser.exitCode !== null) throw new Error(`Firefox exited with code ${browser.exitCode} before requesting the page`);
				await sleep(100);
			}
			for (let waited = 0; waited < timeoutMs && !fxDone; waited += 50) await sleep(50);
			if (!fxDone) error ??= `timeout after ${timeoutMs} ms without done`;
			for (let quiet = 0, seen = lines.length; fxDone && quiet < SETTLE_MS;) {
				await sleep(50);
				quiet = lines.length === seen ? quiet + 50 : 0;
				seen = lines.length;
			}
			return { lines, error };
		}
		let port = null;
		for (let i = 0; i < 200 && port === null; i++) {
			try { port = Number(readFileSync(join(profile, 'DevToolsActivePort'), 'utf8').split('\n')[0]); } catch { await sleep(100); }
		}
		if (port === null) throw new Error('Chrome did not open its DevTools port');
		let page = null;
		let targets = 'no /json/list answer';
		for (let waited = 0; waited < PAGE_TARGET_WAIT_MS && page === null; waited += 100) {
			try {
				const list = await (await fetch(`http://127.0.0.1:${port}/json/list`)).json();
				targets = `targets [${list.map((t) => t.type).join(',')}]`;
				page = list.find((t) => t.type === 'page') ?? null;
			} catch {}
			if (page === null) await sleep(100);
		}
		if (page === null) throw new Error(`Chrome has no page target within ${PAGE_TARGET_WAIT_MS} ms of its DevTools port (${targets}; Chrome ${browser.exitCode === null ? 'still running' : `exited ${browser.exitCode}`})`);
		const ws = new WebSocket(page.webSocketDebuggerUrl);
		let next = 1;
		const pending = new Map();
		ws.onmessage = (event) => {
			const msg = JSON.parse(event.data);
			if (msg.id && pending.has(msg.id)) { pending.get(msg.id)(msg); pending.delete(msg.id); }
			else if (msg.method === 'Runtime.bindingCalled') {
				if (msg.params.name === '__wasmmixLine') lines.push(msg.params.payload);
				else error ??= msg.params.payload;
			} else if (msg.method === 'Runtime.exceptionThrown') {
				const d = msg.params.exceptionDetails;
				error ??= d.exception?.description ?? d.text;
			}
		};
		let closing = false;
		ws.onclose = () => {
			if (!closing) error ??= 'Chrome closed its DevTools connection';
			for (const r of pending.values()) r({});
			pending.clear();
		};
		const send = (method, params = {}) => new Promise((r) => {
			if (ws.readyState !== WebSocket.OPEN) return r({});
			const id = next++;
			pending.set(id, r);
			ws.send(JSON.stringify({ id, method, params }));
		});
		await new Promise((r, j) => { ws.onopen = r; ws.onerror = j; });
		await send('Runtime.enable');
		await send('Runtime.addBinding', { name: '__wasmmixLine' });
		await send('Runtime.addBinding', { name: '__wasmmixError' });
		await send('Page.navigate', { url: pageUrl });
		let done = false;
		for (let waited = 0; waited < timeoutMs && !done && error === null; waited += 50) {
			await sleep(50);
			done = (await send('Runtime.evaluate', { expression: 'window.__wasmmixDone === true', returnByValue: true })).result?.result?.value === true;
		}
		if (error === null && !done) error = `timeout after ${timeoutMs} ms without __wasmmixDone`;
		for (let quiet = 0, seen = lines.length; done && error === null && quiet < SETTLE_MS;) {
			await sleep(50);
			quiet = lines.length === seen ? quiet + 50 : 0;
			seen = lines.length;
		}
		closing = true;
		await send('Browser.close');
		ws.close();
	} catch (e) {
		error ??= e.message;
	} finally {
		browser.kill();
		await new Promise((r) => (browser.exitCode === null && browser.signalCode === null ? browser.once('exit', r) : r()));
		server.close();
		rmSync(profile, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });
	}
	return { lines, error };
}

const [dir, entry, ...rest] = process.argv.slice(2);
if (!dir || !entry) {
	console.error('usage: node runPage.mjs <dir> <entry.mjs> [--timeout-ms N]');
	process.exit(2);
}
const at = rest.indexOf('--timeout-ms');
const { lines, error } = await runPage(dir, entry, at >= 0 ? Number(rest[at + 1]) : 30000);
for (const line of lines) console.log(line);
if (error !== null) {
	console.error(`FAIL  ${entry}: ${error}`);
	process.exitCode = 1;
}
