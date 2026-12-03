// @skip-js: the JS tier has no pollable stdin
// @skip-windows: the child is fed through a POSIX shell pipe
// @skip-raiser: prints 'child failed' because argv[0] is the script, so the self-spawn fails (card .inbox/compiler/2026-10-27-raiser-argv0-is-the-script-so-a-self-spawn-fails); on Windows the cell did not end within 60 s
// @serial
// @stdout: data true ab
// @stdout: empty false
// @stdout: closed true 0
// @exit: 0
// std/io stdinHasData answers without consuming input: true for a pipe holding bytes or closed by its writer, false for an open pipe with nothing in it.
import { argv, execPath, exec, exit } from "std/process";
import { readBytes, stdinHasData } from "std/io";

if (argv.length > 2 && argv[1] == "child") {
	const has = stdinHasData();
	if (argv[2] == "data") {
		const got = readBytes(2);
		console.log(`data ${has} ${got.asString()}`);
	} else if (argv[2] == "closed") {
		console.log(`closed ${has} ${readBytes(2).length}`);
	} else {
		console.log(`empty ${has}`);
	}
	exit(0);
}

const self = argv[0].endsWith("js") ? `${execPath} ${argv[0]}` : argv[0];
const data = exec(`printf ab | ${self} child data`);
const empty = exec(`sleep 1 | ${self} child empty`);
const closed = exec(`: | ${self} child closed`);
if (!data.ok || !empty.ok || !closed.ok) {
	console.log("child failed");
	exit(1);
}
console.log(data.value.trim());
console.log(empty.value.trim());
console.log(closed.value.trim());
