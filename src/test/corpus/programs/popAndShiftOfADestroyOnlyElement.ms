// @skip-js: C-only by design: onDestroy counts the DRC's destroys; JS frees nothing
// @stdout: vec 5 3 1 4 closed=0 | arr 8 6 1 7 | emptied 9 0 | closed 3,5,4,6,8,7,9
struct Handle { fd: int32; }
let closed: int32[] = [];
function onDestroy(this ref h: Handle): void { if (h.fd != 0) closed.push(h.fd); }
function make(fd: int32): Handle { return { fd }; }
function viaVec(): string {
	let list: Vec<Handle> = [];
	list.push(make(3));
	list.push(make(4));
	list.push(make(5));
	const last = list.pop();
	const first = list.shift();
	return `vec ${last.fd} ${first.fd} ${list.length} ${list[0].fd} closed=${closed.length}`;
}
function viaArr(): string {
	let list: Handle[] = [make(6), make(7), make(8)];
	const last = list.pop();
	const first = list.shift();
	return `arr ${last.fd} ${first.fd} ${list.length} ${list[0].fd}`;
}
function emptied(): string {
	let list: Vec<Handle> = [make(9)];
	const only = list.pop();
	return `emptied ${only.fd} ${list.length}`;
}
console.log([viaVec(), viaArr(), emptied(), `closed ${closed.join(",")}`].join(" | "));
