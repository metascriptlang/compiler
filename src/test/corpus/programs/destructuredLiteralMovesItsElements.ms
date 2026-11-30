// @skip-js: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: pair: R2 R1
// @stdout: nested: R4 R3 R2 R1
// @stdout: last use: R5 R4
// @stdout: elided: R7 R6
// @stdout: held: R2 R1
// @stdout: throws: R8 caught
// @stdout: copied: kkm
struct R { id: int32; }
struct Held { r: R; label: string; }
struct Name { text: string; }

let seen: string = "";

function onDestroy(this r: R): void {
	if (r.id != 0) seen += ` R${r.id}`;
}

function show(label: string): void {
	console.log(`${label}:${seen}`);
	seen = "";
}

function mk(id: int32): R { return { id: id }; }
function hold(id: int32): Held {
	return { r: mk(id), label: "h".repeat(id) };
}
function named(text: string): Name { return { text: text.repeat(1) }; }
function under(id: int32, limit: int32): R {
	if (id > limit) throw new Error("over the limit");
	return mk(id);
}

function pair(): void {
	const [a, b] = [mk(1), mk(2)];
	console.log(a.id + b.id);
}

function nested(): void {
	const [[a, b], [c, d]] = [[mk(1), mk(2)], [mk(3), mk(4)]];
	console.log(a.id + b.id + c.id + d.id);
}

function lastUse(): void {
	const x = mk(4);
	const [a, b] = [x, mk(5)];
	console.log(a.id + b.id);
}

function elided(): void {
	const [, d] = [mk(6), mk(7)];
	console.log(d.id);
}

function held(): void {
	const [p, q] = [hold(1), hold(2)];
	console.log(p.label + q.label);
}

function throws(): void {
	try {
		const [a, b] = [mk(8), under(9, 1)];
		console.log(a.id + b.id);
	} catch (err) {
		seen += " caught";
	}
}

function copied(): void {
	const k = named("k");
	const [m, n] = [k, named("m")];
	seen = ` ${k.text}${m.text}${n.text}`;
}

pair();
show("pair");
nested();
show("nested");
lastUse();
show("last use");
elided();
show("elided");
held();
show("held");
throws();
show("throws");
copied();
show("copied");
