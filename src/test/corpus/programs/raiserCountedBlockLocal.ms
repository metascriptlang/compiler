// @stdout: 627
// @stdout: 11 7
// @stdout: 32 7
// @stdout: 14
// @stdout: 10
// @stdout: 12
// @stdout: mid 34
// note: a local value struct whose only uses are its object literals, field reads, destroy and wasMoved holds its string in a frame block and releases it on overwrite, scope exit, early return and a raise leaving the frame; a copy passed by value, a returned one and one stored in an array keep their cell. The program-end audit and the SAN ledger see nothing live.

struct Tag { name: string; n: int64 }
struct Two { a: string; b: string; k: int64 }
const names: string[] = ["ab", "cd"];

function localLoop(): int64 {
	let s: int64 = 0;
	let t: Tag = { name: names[0], n: 0 };
	for (let i: int64 = 0; i < 6; i = i + 1) {
		t = { name: names[i & 1] + "x" + i, n: i };
		s = s + t.name.length + t.n + t.name.charCodeAt(0);
	}
	return s;
}

function passedIn(t: Tag): int64 {
	return t.name.length + t.n;
}

function viaCall(): int64 {
	const t: Tag = { name: "pq" + names[1], n: 5 };
	return passedIn(t) + t.n;
}

function returned(): Tag {
	const t: Tag = { name: "r" + names[0], n: 7 };
	return t;
}

function inArray(): int64 {
	const xs: Tag[] = [];
	const t: Tag = { name: "z" + names[1], n: 9 };
	xs.push(t);
	return xs[0].name.length + xs[0].n;
}

function raiseMid(): int64 {
	const keep = "K" + names[0];
	let w: Two = { a: keep, b: "B" + names[1], k: 0 };
	let seen: int64 = 0;
	for (let i: int64 = 0; i < 6; i = i + 1) {
		w = { a: keep, b: "B" + i + names[i & 1], k: i };
		seen = seen + w.b.length + w.a.length + w.k;
		if (i == 3) throw new Error("mid " + seen);
	}
	return seen;
}

function exits(k: int64): int64 {
	let t: Tag = { name: "e" + k, n: k };
	if (k > 2) return t.name.length + t.n;
	t = { name: "f" + names[k & 1], n: k + 1 };
	return t.name.length * 10 + t.n;
}

function scoped(): int64 {
	let s: int64 = 0;
	for (let i: int64 = 0; i < 5; i = i + 1) {
		const t: Tag = { name: "s" + i, n: i };
		if (i == 1) continue;
		if (i == 4) break;
		s = s + t.name.length + t.n;
	}
	return s;
}

function captured(): int64 {
	const t: Tag = { name: "c" + names[0], n: 4 };
	const f = (): int64 => t.name.length + t.n;
	return f();
}

console.log(localLoop());
console.log(scoped(), captured());
console.log(exits(1), exits(5));
console.log(viaCall());
const r = returned();
console.log(r.name.length + r.n);
console.log(inArray());
try {
	console.log(raiseMid());
} catch (e) {
	console.log((e as Error).message);
}
