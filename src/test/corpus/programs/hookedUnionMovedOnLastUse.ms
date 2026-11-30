// @stdout: a:xxx|2
// @stdout: b:3
// @stdout: destroyed=2
// @skip-js: JS has no lifecycle hooks, so onDestroy never runs there

// A union that declares onDestroy and no onCopy is moved on its last use, never copied: each held value is destroyed once, on C and the Raiser alike.
struct A { kind: "a"; s: string; }
struct B { kind: "b"; v: int32[]; }
type U = A | B;
struct Holder { u: U; n: int32; }
let destroyed = 0;
function onDestroy(this u: U): void { destroyed += 1; }
function describe(u: U): string {
	if (u.kind == "a") return "a:" + u.s;
	return "b:" + u.v.length.toString();
}
function make(n: int32): U {
	if (n == 0) return { kind: "a", s: "x".repeat(3) } as A;
	return { kind: "b", v: [1, 2, 3] } as B;
}
function take(u: U): int32 { console.log(describe(u)); return 1; }
function run(): void {
	const a = make(0);
	const h: Holder = { u: a, n: 2 };
	console.log(describe(h.u) + "|" + h.n);
	const b = make(1);
	take(b);
}
run();
console.log("destroyed=" + destroyed.toString());
