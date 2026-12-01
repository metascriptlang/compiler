// @stdout: accepted connection has TCP_NODELAY: true
// @exit: 0
// @skip-js: the io engine is C backend only
// @skip-raiser: the Raiser VM has no io engine
// @skip-windows: the option is read through the POSIX socket headers
// @serial
// note: the async engine's accept sets TCP_NODELAY on each connection, as its C did with `&flag`.
//   The MetaScript port passed `flag as Ptr<int32>`, the address 1, so the option was never set.

@include("sys/socket.h");
@include("netinet/in.h");
@include("netinet/tcp.h");

import { createSocket, bind, listen, connect, close, acceptAsync } from "std/net";

extern const IPPROTO_TCP: int32;
extern const TCP_NODELAY: int32;
extern function getsockopt(fd: int32, level: int32, name: int32, ref value: int32, ref length: uint32): int32;

function listenFree(from: int32): int32[] {
	let port = from;
	while (true) {
		const fd = createSocket();
		if (bind(fd, "127.0.0.1", port) >= 0 && listen(fd, 4) >= 0) return [fd, port];
		close(fd);
		port = port + 1;
	}
}

const bound = listenFree((30000 + Date.now() % 20000) as int32);
const listener = bound[0];
const port = bound[1];
const dialer = spawn((): int32 => { const fd = createSocket(); connect(fd, "127.0.0.1", port); return fd; });
const accepted = await acceptAsync(listener);
let value: int32 = 0;
let length: uint32 = 4;
const rc = getsockopt(accepted, IPPROTO_TCP, TCP_NODELAY, value, length);
console.log(`accepted connection has TCP_NODELAY: ${rc == 0 && value != 0}`);
close(accepted);
close(await dialer);
close(listener);
