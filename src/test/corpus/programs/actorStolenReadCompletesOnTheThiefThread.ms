// @stdout: reads: 4 completed
// @stdout: stolen: yes
// @stdout: awaited reads: 4 completed
// @exit: 0
// @serial
// @skip-js: the io engine is C backend only
// @skip-raiser: design limit: pins the C runtime work stealing; the Raiser runs tasks on one OS thread, as JS does, until a parallel VM is reopened after typed-memory step 9
// note: a read an actor starts on a visit a pool worker stole registers on that worker's io engine, which the worker polls between tasks and parks in while the read is pending; the pending read keeps the program's await from ending as unsettled (old runtime with the steal wake alone: one of four reads never completed)

import { createSocket, bind, listen, accept, connect, send, close, recvAsync, msIoRunOnce } from "std/net";
@include("runtime/actor/actor.h");
extern function msActorStolenVisits(): int64;

actor Reader {
	read(fd: int32): int32 {
		const got = await recvAsync(fd, 4096);
		return got.length as int32;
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
const readers: Reader[] = [];
const burners: Burner[] = [];
for (let i = 0; i < N; i++) { readers.push(new Reader()); burners.push(new Burner()); }

const burns: Promise<uint64>[] = [];
for (let i = 0; i < N; i++) burns.push(burners[i].burn(80000000));
const reads: Promise<int32>[] = [];
for (let i = 0; i < N; i++) reads.push(readers[i].read(sfds[i]));
for (let i = 0; i < N; i++) send(cfds[i], "hello" + i);
let done = 0;
for (let i = 0; i < N; i++) reads[i].then((n: int32) => { done++; });
const start = Date.now();
while (done < N && Date.now() - start < 10000) msIoRunOnce(5);
console.log(`reads: ${done} completed`);
console.log(`stolen: ${msActorStolenVisits() > 0 ? "yes" : "no"}`);
await Promise.all(burns);

const laterBurns: Promise<uint64>[] = [];
for (let i = 0; i < N; i++) laterBurns.push(burners[i].burn(80000000));
const later: Promise<int32>[] = [];
for (let i = 0; i < N; i++) later.push(readers[i].read(sfds[i]));
setTimeout(() => { for (let i = 0; i < N; i++) send(cfds[i], "again" + i); }, 100);
const sizes = await Promise.all(later);
console.log(`awaited reads: ${sizes.length} completed`);
await Promise.all(laterBurns);
