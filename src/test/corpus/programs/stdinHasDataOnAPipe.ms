// @skip-js: the JS tier has no pollable stdin
// @serial
// @stdout: data true ab
// @stdout: empty false
// @stdout: closed true 0
// @exit: 0
// The child asks only after the parent has done its side (written, closed or left the pipe open) and created the go file, and the parent keeps the pipe open until it has read the child's line, so no case depends on how fast the child starts.
// std/io stdinHasData answers without consuming input: true for a pipe holding bytes or closed by its writer, false for an open pipe with nothing in it.
import { argv, selfCommand, spawn, ChildStream, exit } from "std/process";
import { readBytes, stdinHasData } from "std/io";
import { exists, writeFile, remove } from "std/fs";

if (argv.length > 3 && argv[1] == "child") {
	while (!exists(argv[3])) {}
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

function ask(mode: string, input: string, closeAtOnce: boolean): string {
	const self = selfCommand();
	const go = `stdinHasData-${argv[0].replaceAll("\\", "/").split("/").slice(-2).join("-")}.${mode}.go`;
	remove(go);
	const started = spawn(self[0], [...self.slice(1), "child", mode, go]);
	if (!started.ok) return "child failed";
	const child = started.value;
	if (input != "") child.write(input, 5000);
	if (closeAtOnce) child.closeStdin();
	writeFile(go, "go");
	let text = "";
	while (true) {
		const got = child.read(ChildStream.Stdout, 20000);
		if (!got.ok || got.value.ended) break;
		text += got.value.data;
	}
	child.closeStdin();
	child.wait(5000);
	child.close();
	remove(go);
	return text.trim();
}

const data = ask("data", "ab", true);
const empty = ask("empty", "", false);
const closed = ask("closed", "", true);
if (data == "child failed" || empty == "child failed" || closed == "child failed") {
	console.log("child failed");
	exit(1);
}
console.log(data);
console.log(empty);
console.log(closed);
