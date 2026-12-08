// Atomic<T> is not copyable (the copy hook is declared @error) and its cell is private to std/atomic.
// Each program is built with the compiler under test ($MSC, else `./msc`) on C (--emit=c) and run on the Raiser,
// because the analyzer that refuses a copy runs on both; the JS backend runs no analyzer and accepts the copy.
import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
const REASON = "a copy would be a second cell the others never see";

const COPIES = `import { Atomic } from "std/atomic";
struct Holder { n: Atomic<int32>; }
let g = Atomic.create<int32>(0);
function main(): void {
	let a = Atomic.create<int32>(0);
	let b = a;
	let h: Holder = { n: a };
	let h2 = h;
	const arr: Atomic<int32>[] = [];
	arr.push(a);
	let m = g;
	let f = Atomic.create<boolean>(false);
	let f2 = f;
	console.log(a.load(), b.load(), h.n.load(), h2.n.load(), arr.length, m.load(), f.load(), f2.load());
}
main();
`;

const CONTROLS = `import { Atomic } from "std/atomic";
struct Holder { n: Atomic<int32>; }
function bump(ref a: Atomic<int32>): int32 { return a.fetchAdd(1 as int32); }
function keep(a: Atomic<int32>): int32 { return 5; }
let g = Atomic.create<int32>(7);
function main(): void {
	let h: Holder = { n: Atomic.create<int32>(1) };
	let arr: Atomic<int32>[] = [Atomic.create<int32>(2), Atomic.create<int32>(3)];
	bump(h.n);
	bump(g);
	bump(arr[1]);
	console.log(h.n.load(), g.load(), arr[0].load(), arr[1].load(), keep(h.n));
}
main();
`;

const PRIVATE = `import { Atomic } from "std/atomic";
let a = Atomic.create<int32>(0);
console.log(a.value);
let b: Atomic<int32> = { value: 1 };
`;

const USER_ERROR = `struct S { n: int32; }
@error("not copyable")
function onCopy(this ref d: S, s: S): void { }
`;

class Outcome {
	code: int64 = 0;
	text: string = "";
}

function build(name: string, source: string, raiser: boolean): Outcome {
	const dir = `${root}/out/atomicCopyRefused/${name}`;
	removeAll(dir);
	ensureDir(dir);
	writeFile(`${dir}/p.ms`, source);
	const r = raiser ? execFileResult(msc, ["run", "--target=raiser", "p.ms"], dir) : execFileResult(msc, ["build", "p.ms", "--emit=c"], dir);
	return { code: r.exitCode, text: r.output + r.errorOutput };
}

function count(text: string, needle: string): int32 {
	return text.split(needle).length - 1;
}

function copiesRefused(raiser: boolean): string {
	const r = build(raiser ? "copies-raiser" : "copies-c", COPIES, raiser);
	if (r.code == 0) return "accepted: " + r.text;
	const wants: [string, int32][] = [
		["cannot copy 'a'", 3],
		["cannot copy 'g'", 1],
		["cannot copy 'f'", 1],
		["cannot copy 'h': 'Holder' holds a value of 'Atomic<int32>', and 'Atomic<int32>' cannot be copied", 1],
		[REASON, 6],
	];
	for (const [needle, n] of wants) {
		if (count(r.text, needle) != n) return needle + " x" + n.toString() + ": " + r.text;
	}
	return r.text.contains("onDestroy") ? "names onDestroy: " + r.text : "";
}

function controlsAccepted(raiser: boolean): string {
	const r = build(raiser ? "controls-raiser" : "controls-c", CONTROLS, raiser);
	if (r.code != 0) return r.text;
	return raiser && !r.text.contains("2 8 2 4 5") ? r.text : "";
}

function privateRefused(raiser: boolean): string {
	const r = build(raiser ? "private-raiser" : "private-c", PRIVATE, raiser);
	if (r.code == 0) return "accepted: " + r.text;
	return count(r.text, "'value' is a private field of 'Atomic'") == 2 ? "" : r.text;
}

function userErrorRefused(raiser: boolean): string {
	const r = build(raiser ? "user-raiser" : "user-c", USER_ERROR, raiser);
	if (r.code == 0) return "accepted: " + r.text;
	return r.text.contains("@error is reserved for the standard library") ? "" : r.text;
}

test "atomic copy: every copy of a cell is refused with the declared reason on C" { const why = copiesRefused(false); assert why == "", why; }
test "atomic copy: every copy of a cell is refused with the declared reason on the Raiser" { const why = copiesRefused(true); assert why == "", why; }
test "atomic copy: a ref, a by-value read and create in literals stay accepted on C" { const why = controlsAccepted(false); assert why == "", why; }
test "atomic copy: a ref, a by-value read and create in literals stay accepted on the Raiser" { const why = controlsAccepted(true); assert why == "", why; }
test "atomic value: the cell is private outside std/atomic on C" { const why = privateRefused(false); assert why == "", why; }
test "atomic value: the cell is private outside std/atomic on the Raiser" { const why = privateRefused(true); assert why == "", why; }
test "atomic copy: @error on a user onCopy is refused on C" { const why = userErrorRefused(false); assert why == "", why; }
test "atomic copy: @error on a user onCopy is refused on the Raiser" { const why = userErrorRefused(true); assert why == "", why; }
