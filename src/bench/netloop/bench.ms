// The async I/O engine over loopback, one thread: a request-reply round trip on an open connection, and an accept
// storm (connect, accept, close). Run one binary at a time: a parallel job moves every number.

import { createSocket, bind, listen, accept, connect, close, acceptAsync, recvAsync, sendAsync } from "std/net";
import { benchAsync } from "../harness";

function must(ok: boolean, what: string): void {
	if (!ok) throw new Error(what);
}

const listener = createSocket();
let port = (20000 + Date.now() % 20000) as int32;
while (bind(listener, "127.0.0.1", port) < 0) port++;
must(listen(listener, 128) >= 0, "listen");

const client = createSocket();
must(connect(client, "127.0.0.1", port) >= 0, "connect");
const server = accept(listener);
must(server >= 0, "accept");

const payload = "x".repeat(64);

await benchAsync("echo round trip 64 B", 0, async (): Promise<void> => {
	await sendAsync(client, payload);
	const got = await recvAsync(server, 4096);
	must(got.length == 64, "request length");
	await sendAsync(server, payload);
	const back = await recvAsync(client, 4096);
	must(back.length == 64, "reply length");
});

await benchAsync("accept storm", 0, async (): Promise<void> => {
	const c = createSocket();
	must(connect(c, "127.0.0.1", port) >= 0, "storm connect");
	const s = await acceptAsync(listener);
	must(s >= 0, "storm accept");
	close(c);
	close(s);
});

close(client);
close(server);
close(listener);
