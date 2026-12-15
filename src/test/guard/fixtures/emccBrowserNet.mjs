// Builds an --os=emcc fixture, runs it against a local WebSocket and HTTP echo server, and prints what it printed.
//
//   node emccBrowserNet.mjs <msc> <fixture.ms> <outDir> node|chrome [extra msc build args…]
//
// The fixture names the server as 127.0.0.1:ECHO_PORT; the copy built here carries the port of the server this
// script started. `node` runs the bundle under node, which has a WebSocket and no XMLHttpRequest; `chrome` runs it
// in headless Chrome through src/test/wasmmix/browser/runPage.mjs (CHROME names the binary), the page's origin
// being another port, so the server answers CORS. The fixture prints END last; the output names the port PORT.
import { createServer } from 'node:http';
import { createHash } from 'node:crypto';
import { execFileSync, spawn } from 'node:child_process';
import { mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { basename, dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const [msc, fixture, outDir, engine, ...buildArgs] = process.argv.slice(2);
const here = dirname(fileURLToPath(import.meta.url));

const cors = {
	'access-control-allow-origin': '*',
	'access-control-allow-headers': 'authorization, content-type',
	'access-control-allow-methods': 'GET, POST',
	'access-control-expose-headers': 'x-echo',
};

const server = createServer((req, res) => {
	let body = '';
	req.on('data', (c) => body += c);
	req.on('end', () => {
		if (req.method === 'OPTIONS') return res.writeHead(204, cors).end();
		if (req.url === '/redirect') return res.writeHead(302, { ...cors, location: '/echo' }).end();
		if (req.url === '/missing') return res.writeHead(404, { ...cors, 'content-type': 'text/plain' }).end('none');
		res.writeHead(200, { ...cors, 'content-type': 'text/plain', 'x-echo': 'yes' });
		res.end(`${req.method} ${req.url} auth=${req.headers.authorization ?? ''} body=${body}`);
	});
});

// RFC 6455 server side: the first offered subprotocol is chosen; text is echoed with a prefix, binary as is,
// a close is answered with the same code and reason.
server.on('upgrade', (req, sock) => {
	const accept = createHash('sha1').update(req.headers['sec-websocket-key'] + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11').digest('base64');
	const offered = (req.headers['sec-websocket-protocol'] ?? '').split(',').map((s) => s.trim()).filter(Boolean);
	const chosen = offered.length ? `Sec-WebSocket-Protocol: ${offered[0]}\r\n` : '';
	sock.write(`HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: ${accept}\r\n${chosen}\r\n`);
	const frame = (opcode, p) => Buffer.concat([
		p.length < 126 ? Buffer.from([0x80 | opcode, p.length]) : Buffer.from([0x80 | opcode, 126, p.length >> 8, p.length & 255]), p,
	]);
	let buf = Buffer.alloc(0);
	sock.on('error', () => {});
	sock.on('data', (d) => {
		buf = Buffer.concat([buf, d]);
		while (buf.length >= 2) {
			const op = buf[0] & 15;
			let len = buf[1] & 127;
			let off = 2;
			if (len === 126) { len = buf.readUInt16BE(2); off = 4; }
			if (buf.length < off + 4 + len) return;
			const mask = buf.subarray(off, off + 4);
			const payload = Buffer.from(buf.subarray(off + 4, off + 4 + len));
			for (let i = 0; i < len; i++) payload[i] ^= mask[i & 3];
			buf = buf.subarray(off + 4 + len);
			if (op === 8) { sock.end(frame(8, payload)); return; }
			if (op === 1) sock.write(frame(1, Buffer.from('echo:' + payload.toString())));
			if (op === 2) sock.write(frame(2, payload));
		}
	});
});

await new Promise((r) => server.listen(0, '127.0.0.1', r));
const port = server.address().port;
mkdirSync(outDir, { recursive: true });
const name = basename(fixture, '.ms');
const source = join(dirname(resolve(fixture)), `.${name}.port.ms`);
writeFileSync(source, readFileSync(fixture, 'utf8').replaceAll('ECHO_PORT', String(port)));
const bundle = join(outDir, `${name}.js`);
try {
	execFileSync(msc, ['build', source, '--os=emcc', `--output=${bundle}`, ...buildArgs], { stdio: 'pipe' });
} catch (e) {
	process.stdout.write(`BUILD FAILED\n${e.stdout ?? ''}${e.stderr ?? ''}`);
	process.exit(1);
} finally {
	rmSync(source, { force: true });
}

let out;
if (engine === 'node') {
	const jspi = typeof WebAssembly.Suspending === 'function' ? [] : ['--experimental-wasm-jspi'];
	out = await run(process.execPath, [...jspi, bundle]);
} else {
	writeFileSync(join(outDir, `${name}.entry.mjs`), `await new Promise((resolve, reject) => {
	globalThis.Module = { print: (t) => { console.log(t); if (t === 'END') resolve(); }, printErr: (t) => console.log(t) };
	const s = document.createElement('script');
	s.src = './${name}.js';
	s.onerror = () => reject(new Error('${name}.js did not load'));
	document.head.append(s);
});
`);
	out = await run(process.execPath, [join(here, '../../wasmmix/browser/runPage.mjs'), outDir, `${name}.entry.mjs`, '--timeout-ms', '30000']);
}
server.close();
process.stdout.write(out.replaceAll(`127.0.0.1:${port}`, '127.0.0.1:PORT'));

// The server answers from this process, so the program runs beside it rather than blocking it.
function run(cmd, args) {
	return new Promise((r) => {
		const child = spawn(cmd, args, { stdio: ['ignore', 'pipe', 'pipe'] });
		let text = '';
		child.stdout.on('data', (d) => text += d);
		child.stderr.on('data', (d) => text += d);
		const timer = setTimeout(() => { text += 'TIMEOUT\n'; child.kill(); }, 60000);
		child.on('close', () => { clearTimeout(timer); r(text); });
	});
}
