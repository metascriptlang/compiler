// @stdout: sockets and accepted descriptors open in the parent: closed in the child
// @stdout: every descriptor the runtime holds, its event selector included: closed in the child
// @exit: 0
// @skip-js: raw descriptors are C backend only
// @xfail(raiser): the Raiser VM has no io engine
// @serial
// note: a child started after the runtime opened a socket, accepted a connection (blocking and through the io engine) or read and wrote a file inherits none of those descriptors, nor any other the program opened by then (the event selector, its wake descriptor, the io_uring ring); descriptors it inherited at start are its launcher's and not counted. Each descriptor stays open in the parent while the child checks its number through /dev/fd.

import { execFileCapture } from "std/process";
import { readFile, writeFile, removeAll, ensureDir, readDir } from "std/fs";
import { createSocket, bind, listen, accept, connect, close, acceptAsync } from "std/net";

function listenFree(from: int32): int32[] {
	let port = from;
	while (true) {
		const fd = createSocket();
		if (bind(fd, "127.0.0.1", port) >= 0 && listen(fd, 4) >= 0) return [fd, port];
		close(fd);
		port = port + 1;
	}
}

function openInChild(fds: int32[]): string {
	const r = execFileCapture("sh", ["-c", "for fd in \"$@\"; do [ -e /dev/fd/$fd ] && printf '%s ' $fd; done; true", "sh", ...fds.map((fd) => fd.toString())]);
	return r.ok ? r.value.trim() : "spawn failed";
}

function openDescriptors(): int32[] {
	return readDir("/dev/fd").map((name) => parseInt(name) as int32).filter((fd) => fd > 2);
}

const inherited = openDescriptors();
const root = "/tmp/mscorpusCloexec-" + (Date.now() as int64).toString();
removeAll(root);
ensureDir(root);
writeFile(`${root}/a.txt`, "x");
readFile(`${root}/a.txt`);

const bound = listenFree((30000 + Date.now() % 20000) as int32);
const listenFd = bound[0];
const port = bound[1];

const blockingClient = createSocket();
connect(blockingClient, "127.0.0.1", port);
const blocking = accept(listenFd);

const asyncClient = createSocket();
connect(asyncClient, "127.0.0.1", port);
const readiness = await acceptAsync(listenFd);

writeFile(`${root}/b.txt`, "y");
readFile(`${root}/b.txt`);

const leaked = openInChild([listenFd, blockingClient, blocking, asyncClient, readiness]);
console.log(leaked == "" ? "sockets and accepted descriptors open in the parent: closed in the child" : `leaked into the child: ${leaked}`);
const held = openDescriptors().filter((fd) => !inherited.includes(fd));
const heldLeaked = openInChild(held);
console.log(heldLeaked == "" ? "every descriptor the runtime holds, its event selector included: closed in the child" : `leaked into the child: ${heldLeaked}`);
for (const fd of [blockingClient, blocking, asyncClient, readiness, listenFd]) close(fd);
removeAll(root);
