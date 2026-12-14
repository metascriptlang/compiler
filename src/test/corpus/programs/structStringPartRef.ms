// @stdout: abababab | set!set! | xxxx
// note: a string part of a struct held in a class field, of a ref parameter and of a local is passed as a ref and as an out string, the callee replaces it, and the caller sees the new string with every old one released

struct Tag { name: string; n: int64; }
class Holder { t: Tag = { name: "a", n: 0 }; }

function grow(ref s: string): void { s = s + s; }
function setIt(out s: string): void { s = "set" + "!"; }
function viaParam(ref t: Tag): void { grow(t.name); }

function main(): void {
	const h = new Holder();
	h.t.name = "ab";
	grow(h.t.name);
	grow(h.t.name);
	const first = h.t.name;
	setIt(h.t.name);
	viaParam(h.t);
	let l: Tag = { name: "x", n: 1 };
	grow(l.name);
	viaParam(l);
	console.log(first, "|", h.t.name, "|", l.name);
}
main();
