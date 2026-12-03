import { compileToCWithStd, compileToJSWithStd } from "../helpers";

const PRELUDE = `
struct W { s: Readonly<Span<int32>>; n: int32; }
struct Q { items: int32[]; n: int32; }
struct R { q: Q; }
function fill(n: int32, base: int32): int32[] { const a: int32[] = []; for (let i = 0; i < n; i++) a.push(base + i); return a; }
function view(q: Q): W { return { s: q.items, n: q.n }; }
function viewR(r: R): W { return { s: r.q.items, n: r.q.n }; }
`;
const VIEW = "cannot borrow";

function outcome(js: boolean, body: string): string {
	const source = PRELUDE + "function f(): int32 {\n" + body + "\n}\n";
	const result = js ? compileToJSWithStd(source) : compileToCWithStd(source);
	return result.ok ? "compiled" : result.error;
}

const Q0 = "let q: Q = { items: fill(64, 7), n: 1 };";
const R0 = "let r: R = { q: { items: fill(64, 7), n: 1 } };";

test "viewOfValueStruct: replacing the storage a call's view reads from a value struct ends the view" {
	const cases = [
		{ name: "a field of the argument", body: Q0 + " const w = view(q); q.items = fill(64, 500); return w.s[3];" },
		{ name: "a field of a nested struct", body: R0 + " const w = viewR(r); r.q.items = fill(64, 500); return w.s[3];" },
		{ name: "the whole argument", body: Q0 + " const w = view(q); q = { items: fill(64, 500), n: 2 }; return w.s[3];" },
	];
	for (const js of [false, true]) {
		for (const c of cases) {
			const got = outcome(js, c.body);
			assert got.contains(VIEW), (js ? "js " : "c ") + c.name + ": " + got;
		}
	}
}

test "viewOfValueStruct: the same write after the view's last read, and a write to a scalar sibling, compile" {
	const cases = [
		{ name: "after the last read", body: Q0 + " const w = view(q); const x = w.s[3]; q.items = fill(64, 500); return x;" },
		{ name: "nested, after the last read", body: R0 + " const w = viewR(r); const x = w.s[3]; r.q.items = fill(64, 500); return x;" },
		{ name: "a scalar sibling field", body: Q0 + " const w = view(q); q.n = 2; return w.s[3] + q.n;" },
		{ name: "a scalar sibling in a nested struct", body: R0 + " const w = viewR(r); r.q.n = 2; return w.s[3] + r.q.n;" },
	];
	for (const js of [false, true]) {
		for (const c of cases) {
			const got = outcome(js, c.body);
			assert got == "compiled", (js ? "js " : "c ") + c.name + ": " + got;
		}
	}
}
