import { compileToCWithStd, compileToJSWithStd } from "../helpers";

const PRELUDE = `
class O { data: int32[] = []; }
function fill(n: int32, base: int32): int32[] { const a: int32[] = []; for (let i = 0; i < n; i++) a.push(base + i); return a; }
function clobber(a: Span<int32[]>): void { a[0] = fill(64, 500); }
function clobberOwner(a: Span<O>): void { a[0].data = fill(64, 500); }
function pass(a: Span<int32[]>): void { clobber(a); }
function passOwner(a: Span<O>): void { clobberOwner(a); }
function reads(a: Span<int32[]>): int32 { return a[0][1]; }
`;
const VIEW = "cannot borrow";

function outcome(js: boolean, body: string): string {
	const source = PRELUDE + "function f(): int32 {\n" + body + "\n}\n";
	const result = js ? compileToJSWithStd(source) : compileToCWithStd(source);
	return result.ok ? "compiled" : result.error;
}

const ROWS = "const rows: int32[][] = [fill(64, 0)]; const v: Readonly<Span<int32>> = rows[0];";
const OWNERS = "const rows: O[] = [new O()]; rows[0].data = fill(64, 0); const v: Readonly<Span<int32>> = rows[0].data;";

test "spanElementReplace: a callee replacing an element through a Span argument ends the caller's view of it" {
	const cases = [
		{ name: "replace an array element", body: ROWS + " clobber(rows); return v[3];" },
		{ name: "replace a field of a class element", body: OWNERS + " clobberOwner(rows); return v[3];" },
		{ name: "through a second call", body: ROWS + " pass(rows); return v[3];" },
		{ name: "class element through a second call", body: OWNERS + " passOwner(rows); return v[3];" },
	];
	for (const js of [false, true]) {
		for (const c of cases) {
			const got = outcome(js, c.body);
			assert got.contains(VIEW), (js ? "js " : "c ") + c.name + ": " + got;
		}
	}
}

test "spanElementReplace: the same call after the view's last read, and a callee that only reads, compile" {
	const cases = [
		{ name: "replace an array element", body: ROWS + " const r = v[3]; clobber(rows); return r;" },
		{ name: "replace a field of a class element", body: OWNERS + " const r = v[3]; clobberOwner(rows); return r;" },
		{ name: "through a second call", body: ROWS + " const r = v[3]; pass(rows); return r;" },
		{ name: "a callee that only reads", body: ROWS + " const r = reads(rows); return r + v[3];" },
	];
	for (const js of [false, true]) {
		for (const c of cases) {
			const got = outcome(js, c.body);
			assert got == "compiled", (js ? "js " : "c ") + c.name + ": " + got;
		}
	}
}
