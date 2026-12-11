// @stdout: abc|abc|abc|abc

function f(): string {
	let s = "abc";
	let out = "";
	for (const ch of s) { out += ch; s = "xyz"; }
	return out;
}
function g(): string {
	let s = "abc";
	let out = "";
	for (const ch of s) { out += ch; s += "d"; }
	return out;
}
function h(): string {
	let s = "abc";
	let out = "";
	for (const ch of s) { out += ch; s = ""; }
	return out;
}
let gs = "abc";
function k(): string {
	let out = "";
	for (const ch of gs) { out += ch; gs = "q"; }
	return out;
}
function run(fn: () => string): string { try { return fn(); } catch (e) { return "threw:" + e.message; } }
console.log(run(f) + "|" + run(g) + "|" + run(h) + "|" + run(k));
