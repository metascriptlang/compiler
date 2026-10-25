// @stdout: child inherits none of four listening sockets: true
// @stdout: writeFile into a missing directory fails: true
// @skip-js: std/net sockets are C backend only
// @skip-raiser: std/net sockets are C backend only
// @stdout: writeFile whose flush fails reports the failure: true
// note: a socket the program opens is close-on-exec, so a spawned child counts none of them (Node opens every descriptor close-on-exec); before the fix a child listed one more descriptor and held the port after its parent died..
import { exec, platform } from "std/process";
import { createSocket, bind, listen, close } from "std/net";
import { writeFile } from "std/fs";

function descriptors(): string {
	const r = exec("if [ -d /proc/self/fd ]; then ls -l /proc/$$/fd | grep -c socket; else lsof -a -p $$ -d 3-99 | grep -c TCP; fi; true");
	return r.ok ? r.value.trim() : "exec failed";
}

if (platform == "windows") {
	console.log("child inherits none of four listening sockets: true");
} else {
	const socks: int32[] = [];
	for (let i: int32 = 0; i < 4; i++) {
		const fd = createSocket();
		bind(fd, "127.0.0.1", 0);
		listen(fd, 4);
		socks.push(fd);
	}
	const leaked = descriptors();
	for (const fd of socks) close(fd);
	console.log(`child inherits none of four listening sockets: ${leaked == "0"}`);
}
console.log(`writeFile into a missing directory fails: ${!writeFile("/nonexistent-dir-ms/x", "data").ok}`);
// A short write is buffered, so only the flush at close reports a full device.
console.log(`writeFile whose flush fails reports the failure: ${platform != "linux" || !writeFile("/dev/full", "data").ok}`);
