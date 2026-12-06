// @stdout: echoes: 4 completed
// @stdout: stolen: yes
// @stdout: bytes back: 24
// @exit: 0
// @serial
// @skip-js: the io engine is C backend only
// @skip-raiser: design limit: pins the C runtime work stealing; the Raiser runs tasks on one OS thread, as JS does, until a parallel VM is reopened after typed-memory step 9
// note: a send and a read an actor awaits on a visit a pool worker stole are settled by that worker's io engine, which frees each request on its own thread; the count the request held is dropped as the actor's job, so TSan sees no second thread decrement the future's count

import { createSocket, bind, listen, accept, connect, send, recv, close, recvAsync, sendAsync, msIoRunOnce } from "std/net";
@include("runtime/actor/actor.h");
extern function msActorStolenVisits(): int64;

actor Echo {
	echo(fd: int32): int32 {
		const got = await recvAsync(fd, 4096);
		const sent = await sendAsync(fd, got);
		return sent;
	}
}
actor Burner {
	burn(rounds: int64): uint64 {
		let x: uint64 = 1;
		for (let i: int64 = 0; i < rounds; i++) { x = x ^ (x << 13); x = x ^ (x >> 7); x = x ^ (x << 17); }
		return x;
	}
}

function freePort(): int32 {
	let port = (20000 + Date.now() % 20000) as int32;
	while (true) {
		const fd = createSocket();
		const ok = bind(fd, "127.0.0.1", port) >= 0;
		close(fd);
		if (ok) return port;
		port = port + 1;
	}
}

const N = 4;
const port = freePort();
const lfd = createSocket();
bind(lfd, "127.0.0.1", port);
listen(lfd, 16);
const cfds: int32[] = [];
const sfds: int32[] = [];
for (let i = 0; i < N; i++) {
	const c = createSocket();
	connect(c, "127.0.0.1", port);
	cfds.push(c);
	sfds.push(accept(lfd));
}
const echoes: Echo[] = [];
const burners: Burner[] = [];
for (let i = 0; i < N; i++) { echoes.push(new Echo()); burners.push(new Burner()); }

const burns: Promise<uint64>[] = [];
for (let i = 0; i < N; i++) burns.push(burners[i].burn(80000000));
const sent: Promise<int32>[] = [];
for (let i = 0; i < N; i++) sent.push(echoes[i].echo(sfds[i]));
for (let i = 0; i < N; i++) send(cfds[i], "hello" + i);
let done = 0;
for (let i = 0; i < N; i++) sent[i].then((n: int32) => { done++; });
const start = Date.now();
while (done < N && Date.now() - start < 10000) msIoRunOnce(5);
console.log(`echoes: ${done} completed`);
console.log(`stolen: ${msActorStolenVisits() > 0 ? "yes" : "no"}`);
let back: number = 0;
for (let i = 0; i < N; i++) back += recv(cfds[i], 4096).length;
console.log(`bytes back: ${back}`);
await Promise.all(burns);
