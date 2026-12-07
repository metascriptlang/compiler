// @stdout: maybe 20 5
// @stdout: t0,t1,null,t3
// @stdout: named 20
// @stdout: n3 n-1 fzf
// @stdout: n1!boom2n3
// note: a call to a callee that takes or returns a block (a Maybe, a struct) runs on the Raiser's direct call and return paths; the block comes back whole through a loop, a return inside try/finally, a raise after the block was built.

struct Named { name: string; n: int64 }
let trail = "";

function pick(i: int64): int64 | null {
	return (i & 1) == 0 ? i : null;
}

function pickText(i: int64): string | null {
	return i == 2 ? null : "t" + i.toString();
}

function make(i: int64): Named {
	const t: Named = { name: "n" + i.toString(), n: i };
	return t;
}

function guarded(i: int64): Named {
	try {
		if (i > 0) return make(i);
		trail += "z";
	} finally {
		trail += "f";
	}
	return make(-1);
}

function boom(i: int64): Named {
	const t = make(i);
	if (i == 2) throw new Error("boom" + i.toString());
	return t;
}

let total: int64 = 0;
let nulls = 0;
for (let i: int64 = 0; i < 10; i = i + 1) {
	const m = pick(i);
	if (m !== null) total = total + m;
	else nulls = nulls + 1;
}
console.log("maybe " + total.toString() + " " + nulls.toString());

const texts: string[] = [];
for (let i: int64 = 0; i < 4; i = i + 1) {
	const t = pickText(i);
	texts.push(t === null ? "null" : t);
}
console.log(texts.join(","));

let named: int64 = 0;
for (let i: int64 = 0; i < 5; i = i + 1) {
	const t: Named = make(i);
	named = named + t.n + t.name.length;
}
console.log("named " + named.toString());

console.log(guarded(3).name + " " + guarded(0).name + " " + trail);

let out = "";
for (let i: int64 = 1; i < 4; i = i + 1) {
	try {
		out += boom(i).name;
	} catch (e) {
		out += "!" + e.message;
	}
}
console.log(out);
