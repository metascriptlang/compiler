// A failing lookup's reason is formatted into a buffer of its own call: two threads resolving while
// a third formats another code through the C library's gai_strerror each get the text a lone lookup
// gets, every time.
//
// @stdout: refused alone: true
// @stdout: every lookup refused with the lone reason: true
// @skip-js: std/net is a .cms module, C backend only
// @skip-raiser: std/net is a .cms module, C backend only

import { resolveHost } from "std/net";

when (windows) {
	@include("winsock2.h");
	@include("ws2tcpip.h");
	extern function otherReason(code: int32): cstring from "gai_strerrorA";
} else {
	@include("netdb.h");
	extern function otherReason(code: int32): cstring from "gai_strerror";
}

const HOSTNAME = "no-such-host.invalid";
const LOOKUPS = 1500;
const OTHER_CODE: int32 = 10022;

function formatOthers(times: int32): int32 {
	for (let i = 0; i < times; i++) otherReason(OTHER_CODE);
	return times;
}

function firstStrayReason(expected: string): string {
	for (let i = 0; i < LOOKUPS; i++) {
		const r = resolveHost(HOSTNAME);
		const error = r.ok ? "resolved" : r.error;
		if (error != expected) return error;
	}
	return "";
}

async function run(): Promise<void> {
	const alone = resolveHost(HOSTNAME);
	const expected = alone.ok ? "" : alone.error;
	console.log(`refused alone: ${!alone.ok}`);
	const others = spawn(() => formatOthers(LOOKUPS * 20));
	const a = spawn(() => firstStrayReason(expected));
	const b = spawn(() => firstStrayReason(expected));
	const strays = await Promise.all([a, b]);
	await others;
	console.log(`every lookup refused with the lone reason: ${strays[0] == "" && strays[1] == ""}`);
	if (strays[0] != "") console.log(`stray: ${JSON.stringify(strays[0])}`);
	if (strays[1] != "") console.log(`stray: ${JSON.stringify(strays[1])}`);
}
await run();
