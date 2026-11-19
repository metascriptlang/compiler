// An array built by a loop that pushes at most once per step keeps the push loop's result when the source grows,
// shrinks or a callback raises midway, for plain and counted elements, pushed on every step, under a branch
// (filter) or under a test of the counter that wraps the step; a body that reads the array it builds keeps pushing (NIM-REF TR-41). The stdout is Node's.
//
// @stdout: 2,4,6|1,2,3,11,12,13|1,2,3|ab-,cd-,ef-|boom 2|3,6,9|2,3|1,3,5|0|p1,p2,p3|x,x,y|1,3,5|1,2,3,4,5
// @stdout: 1,3|10,20,40,50|1,3,5|0|ab-,ef-
// @stdout: 1,2|1,2,4

class P { v: string; constructor(v: string) { this.v = v; } }

function doubled(): string { const a: int32[] = [1, 2, 3]; return a.values().map((x) => x * 2).toArray().join(","); }
function grown(): string { const a: int32[] = [1, 2, 3]; return a.values().map((x) => { if (a.length < 6) a.push(x + 10); return x; }).toArray().join(","); }
function shrunk(): string { const a: int32[] = [1, 2, 3, 4, 5]; return a.values().map((x) => { a.pop(); return x; }).toArray().join(","); }
function strings(): string {
	const a: string[] = ["ab", "cd"];
	return a.values().map((s) => { if (a.length < 3) a.push("ef"); return s + "-heap-string-long-enough-xx"; }).toArray().map((s) => s.slice(0, 3)).join(",");
}
function raised(): string {
	const out: int32[] = [];
	const a: int32[] = [1, 2, 3, 4];
	try {
		for (const x of a) {
			if (x == 3) throw new Error("boom");
			out.push(x * 10);
		}
	} catch (e) {
		return "boom " + String(out.length);
	}
	return "none";
}
function forOf(): string { const a: int32[] = [1, 2, 3]; const out: int32[] = []; for (const x of a) out.push(x * 3); return out.join(","); }
function filtered(): string { const a: int32[] = [1, 2, 3]; return a.values().filter((x) => x > 1).toArray().join(","); }
function readsOut(): string { const a: int32[] = [1, 2, 3]; const out: int32[] = []; for (const x of a) out.push(x + out.length); return out.join(","); }
function empty(): string { const a: int32[] = []; return String(a.values().map((x) => x + 1).toArray().length); }
function objects(): string { const a: int32[] = [1, 2, 3]; return a.values().map((x) => new P("p" + String(x))).toArray().map((p) => p.v).join(","); }
function oneStep(): string {
	const a: int32[] = [1, 2, 3, 4, 5];
	const out: int32[] = [];
	let i: int64 = 0;
	while (i < a.length) { out.push(a[i]); i++; }
	return out.join(",");
}

function twoSteps(): string {
	const a: int32[] = [1, 2, 3, 4, 5];
	const out: int32[] = [];
	let i: int64 = 0;
	while (i < a.length) { out.push(a[i]); i++; i++; }
	return out.join(",");
}

function raisedInChain(): string {
	const a: string[] = ["x", "x", "y", "z"];
	let seen = "";
	try {
		a.values().map((s) => { if (s == "z") throw new Error("z"); seen += s; return s; }).toArray();
	} catch (e) {
		return seen.split("").join(",");
	}
	return "none";
}
console.log([doubled(), grown(), shrunk(), strings(), raised(), forOf(), filtered(), readsOut(), empty(), objects(), raisedInChain(), twoSteps(), oneStep()].join("|"));

function filterGrows(): string { const a: int32[] = [1, 2, 3]; return a.filter((x) => { if (a.length < 5) a.push(x + 10); return x != 2; }).join(","); }
function forOfIf(): string { const a: int32[] = [1, 2, 3, 4, 5, 6]; const out: int32[] = []; for (const x of a) { if (x % 3 != 0) out.push(x * 10); } return out.join(","); }
function chainFilterGrows(): string { const a: int32[] = [1, 2, 3]; return a.values().filter((x) => { if (a.length < 6) a.push(x + 3); return x % 2 == 1; }).toArray().join(","); }
function filterNone(): string { const a: int32[] = [1, 2, 3]; return String(a.filter((x) => x > 9).length); }
function filterStrings(): string { const a: string[] = ["ab", "cd", "ef"]; return a.filter((s) => s != "cd").map((s) => s + "-").join(","); }
console.log([filterGrows(), forOfIf(), chainFilterGrows(), filterNone(), filterStrings()].join("|"));

function guardedShrinks(): string {
	const a: int32[] = [1, 2, 3, 4, 5, 6];
	const out: int32[] = [];
	const n = a.length as int64;
	let i: int64 = 0;
	while (i < n) {
		if (i < (a.length as int64)) { const x = a[i]; if (x == 2) { a.pop(); a.pop(); a.pop(); } if (x != 3) out.push(x); }
		i += 1;
	}
	return out.join(",");
}
function guardedBelowALocal(): string {
	const a: int32[] = [1, 2, 3, 4, 5];
	const out: int32[] = [];
	let m: int64 = 4;
	let i: int64 = 0;
	while (i < (a.length as int64)) {
		if (i < m) { const x = a[i]; if (x == 2) m = 3; if (x != 3) out.push(x); }
		i += 1;
	}
	out.push(a[3]);
	return out.join(",");
}
console.log([guardedShrinks(), guardedBelowALocal()].join("|"));
