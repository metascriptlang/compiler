// @skip-js: std/net is a .cms module, C backend only
// @skip-raiser: std/net is a .cms module, C backend only
// @stdout: bind on a name: -1
// @stdout: bind on 127.0.0.1: 0
// @stdout: empty send: 0
// @stdout: recv of 0 bytes: 0 timedOut false
// @stdout: recv with nothing waiting: 0 timedOut true
// @stdout: recv past the 8 KiB scratch: 20000
// @stdout: send on an unconnected socket: -1
// @stdout: connect to a refused port: -1

import { accept, bind, close, connect, createSocket, listen, recv, recvTimedOut, send, setNonBlocking, setTimeout } from "std/net";

console.log(`bind on a name: ${bind(createSocket(), "not an address", 0)}`);
const server = createSocket();
let port = (20000 + Date.now() % 20000) as int32;
while (bind(server, "127.0.0.1", port) < 0) port = port + 1;
console.log("bind on 127.0.0.1: 0");
listen(server, 4);
const client = createSocket();
connect(client, "127.0.0.1", port);
const peer = accept(server);
console.log(`empty send: ${send(client, "")}`);
console.log(`recv of 0 bytes: ${recv(peer, 0).length} timedOut ${recvTimedOut()}`);
setNonBlocking(peer);
console.log(`recv with nothing waiting: ${recv(peer, 16).length} timedOut ${recvTimedOut()}`);
send(client, "x".repeat(20000));
setTimeout(peer, 2000);
let got: number = 0;
while (got < 20000) {
	const part = recv(peer, 65536);
	if (part.length == 0) break;
	got += part.length;
}
console.log(`recv past the 8 KiB scratch: ${got}`);
close(peer);
close(client);
let failed = 0;
for (let i = 0; i < 50 && failed >= 0; i++) failed = send(createSocket(), "x");
console.log(`send on an unconnected socket: ${failed}`);
const refused = createSocket();
const closed = createSocket();
let unheard = port + 1;
while (bind(closed, "127.0.0.1", unheard) < 0) unheard = unheard + 1;
console.log(`connect to a refused port: ${connect(refused, "127.0.0.1", unheard)}`);
