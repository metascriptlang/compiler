// @skip-js: std/net is a .cms module, C backend only
// @skip-raiser: std/net is a .cms module, C backend only
// @stdout: refused: true
// @stdout: names the resolver's EAI_ code: true
// @stdout: carries the resolver's text: true

when (windows) {
	@passC("-DUNICODE -D_UNICODE");
}
import { resolveHost } from "std/net";

const hostname = "no-such-host.invalid";
const r = resolveHost(hostname);
const error = r.ok ? "" : r.error;
const marker = `${hostname}: `;
const at = error.indexOf(marker);
console.log(`refused: ${!r.ok}`);
console.log(`names the resolver's EAI_ code: ${error.startsWith("getaddrinfo EAI_")}`);
console.log(`carries the resolver's text: ${at >= 0 && error.length - at - marker.length > 1}`);
