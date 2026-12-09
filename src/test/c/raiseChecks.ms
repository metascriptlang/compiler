import { compileToC } from "../helpers";
import { hostTargetInfo } from "../../checker/types";

function functionBody(code: string, name: string): string {
	for (const line of code.split("\n")) {
		const at = line.indexOf(" " + name + "__");
		if (at < 0 || !line.endsWith(" {") || line.indexOf("(", at) < 0) continue;
		const start = code.indexOf(line + "\n");
		const end = code.indexOf("\n}", start);
		if (end >= 0) return code.slice(start, end);
	}
	return "";
}

function checksIn(code: string, name: string): int32 {
	const body = functionBody(code, name);
	if (body == "") return -1;
	return (body.split("if (MS_UNLIKELY(msErr)) goto").length - 1) as int32;
}

const RAISES_SRC = `
function pure(n: int32): int32 { return n + 1; }
function chain(n: int32): int32 { return pure(n) * 2; }
function useChain(n: int32): int32 {
	const a = chain(n);
	const b = chain(a);
	return a + b;
}
function thrower(n: int32): int32 {
	if (n > 5) throw new Error("big");
	return n;
}
function viaChain(n: int32): int32 {
	const v = thrower(n);
	return v + 1;
}
function outer(n: int32): int32 {
	const v = viaChain(n);
	return v * 3;
}
function caught(n: int32): int32 {
	try { return thrower(n); } catch (e) { return -1; }
}
function useCaught(n: int32): int32 {
	const v = caught(n);
	return v + 2;
}
function recur(n: int32): int32 { return n <= 0 ? 0 : recur(n - 1) + pure(n); }
function useRecur(n: int32): int32 {
	const v = recur(n);
	return v + 1;
}
function ping(n: int32): int32 { return n <= 0 ? 0 : pong(n - 1); }
function pong(n: int32): int32 {
	if (n == 7) throw new Error("seven");
	return ping(n);
}
function usePing(n: int32): int32 {
	const v = ping(n);
	return v + 1;
}
function callback(f: (x: int32) => int32): int32 {
	const r = f(9);
	return r + 1;
}
function binaryValue(n: int32): int32 {
	const y = pure(1) + thrower(n);
	console.log("after");
	return y;
}
console.log(String(useChain(1) + outer(2) + useCaught(3) + useRecur(4) + usePing(2) + callback(pure) + binaryValue(1)));
`;

test "raiseChecks: a call to a routine that cannot raise, through a chain, carries no error-flag check" {
	const result = compileToC(RAISES_SRC);
	assert result.ok, result.error;
	assert checksIn(result.value, "useChain") == 0;
}

test "raiseChecks: a call to a routine that raises, directly or through a chain, keeps its check" {
	const result = compileToC(RAISES_SRC);
	assert result.ok, result.error;
	assert checksIn(result.value, "viaChain") == 1;
	assert checksIn(result.value, "outer") == 1;
}

test "raiseChecks: a raise caught inside a routine keeps the check there and none at its callers" {
	const result = compileToC(RAISES_SRC);
	assert result.ok, result.error;
	assert checksIn(result.value, "caught") >= 1;
	assert checksIn(result.value, "useCaught") == 0;
}

test "raiseChecks: recursion raises only when a routine of its cycle raises" {
	const result = compileToC(RAISES_SRC);
	assert result.ok, result.error;
	assert checksIn(result.value, "useRecur") == 0;
	assert checksIn(result.value, "usePing") == 1;
}

test "raiseChecks: a statement whose value holds a raising call below its top is checked" {
	const result = compileToC(RAISES_SRC);
	assert result.ok, result.error;
	assert checksIn(result.value, "binaryValue") == 1;
}

test "raiseChecks: a call through a routine value keeps its check" {
	const result = compileToC(RAISES_SRC);
	assert result.ok, result.error;
	assert checksIn(result.value, "callback") == 1;
}

const DISPATCH_SRC = `
class Shape { area(): int32 { return 1; } }
class Square extends Shape { area(): int32 { return 4; } }
class Point { x: int32 = 2; twice(): int32 { return this.x * 2; } }
function useShape(s: Shape): int32 {
	const a = s.area();
	return a + 1;
}
function usePoint(p: Point): int32 {
	const t = p.twice();
	return t + 1;
}
console.log(String(useShape(new Square()) + usePoint(new Point())));
`;

test "raiseChecks: a dispatched method keeps its check, a method with no override is a plain call" {
	const result = compileToC(DISPATCH_SRC);
	assert result.ok, result.error;
	assert checksIn(result.value, "useShape") == 1;
	assert checksIn(result.value, "usePoint") == 0;
}

const CLOSURE_HOLD_SRC = `
function holdsClosure(x: int32): int32 {
	const g = () => x + 1;
	return x + 2;
}
function holdsBare(x: int32): int32 {
	const g = () => 7;
	return x + 2;
}
function useHolds(n: int32): int32 {
	const a = holdsClosure(n);
	const b = holdsBare(a);
	return a + b;
}
console.log(String(useHolds(1)));
`;

test "raiseChecks: a closure value destroyed at scope exit does not make its routine raise" {
	const result = compileToC(CLOSURE_HOLD_SRC);
	assert result.ok, result.error;
	assert checksIn(result.value, "useHolds") == 0;
	assert checksIn(result.value, "holdsClosure") == 0;
	assert checksIn(result.value, "holdsBare") == 0;
}

const IIFE_SRC = `
function plain(x: int32): int32 { return x + 1; }
function boom(x: int32): int32 {
	if (x > 100) throw new Error("big");
	return x + 1;
}
function iifeQuiet(x: int32): int32 { return (() => plain(x))(); }
function iifeBare(): int32 { return (() => plain(3))(); }
function iifeWithArg(x: int32): int32 { return ((y: int32) => plain(y + x))(2); }
function iifeNested(x: int32): int32 { return (() => (() => plain(x))())(); }
function iifeRaises(x: int32): int32 { return (() => boom(x))(); }
function iifeThrows(x: int32): int32 {
	return (() => { if (x > 100) throw new Error("big"); return x; })();
}
function iifeNestedRaises(x: int32): int32 { return (() => (() => boom(x))())(); }
function useQuiet(n: int32): int32 {
	const a = iifeQuiet(n);
	const b = iifeBare();
	const c = iifeWithArg(a);
	const d = iifeNested(c);
	return a + b + c + d;
}
function useRaises(n: int32): int32 {
	const a = iifeRaises(n);
	return a + 1;
}
function useThrows(n: int32): int32 {
	const a = iifeThrows(n);
	return a + 1;
}
function useNestedRaises(n: int32): int32 {
	const a = iifeNestedRaises(n);
	return a + 1;
}
console.log(String(useQuiet(1) + useRaises(2) + useThrows(3) + useNestedRaises(4)));
`;

test "raiseChecks: a closure called where it is written takes its routine's verdict" {
	const result = compileToC(IIFE_SRC);
	assert result.ok, result.error;
	assert checksIn(result.value, "useQuiet") == 0;
	assert checksIn(result.value, "iifeQuiet") == 0;
	assert checksIn(result.value, "iifeNested") == 0;
}

test "raiseChecks: a closure called where it is written keeps the check when its body raises, nested or not" {
	const result = compileToC(IIFE_SRC);
	assert result.ok, result.error;
	assert checksIn(result.value, "useRaises") == 1;
	assert checksIn(result.value, "useThrows") == 1;
	assert checksIn(result.value, "useNestedRaises") == 1;
}

const MANUAL_IIFE_SRC = `
function plain(x: int32): int32 { return x + 1; }
function boom(x: int32): int32 {
	if (x > 100) throw new Error("big");
	return x + 1;
}
function bareQuiet(): int32 { return (() => plain(2))(); }
function bareRaises(n: int32): int32 { return (() => boom(n))(); }
function tryQuiet(): Result<int32, string> {
	const v = try (() => {
		const r: Result<int32, string> = Result.ok(plain(1));
		return r;
	})();
	return Result.ok(v + 1);
}
function useBareQuiet(): int32 {
	const a = bareQuiet();
	return a + 1;
}
function useBareRaises(n: int32): int32 {
	const a = bareRaises(n);
	return a + 1;
}
function useTryQuiet(): int32 {
	const a = tryQuiet();
	return a.ok ? 1 : 0;
}
console.log(String(useBareQuiet() + useBareRaises(1) + useTryQuiet()));
`;

test "raiseChecks: under manual memory a closure called where it is written takes its routine's verdict" {
	const result = compileToC(MANUAL_IIFE_SRC, hostTargetInfo(), true);
	assert result.ok, result.error;
	assert result.value.indexOf("env = NULL }.env") >= 0;
	assert checksIn(result.value, "bareQuiet") == 0;
	assert checksIn(result.value, "tryQuiet") == 0;
	assert checksIn(result.value, "useBareQuiet") == 0;
	assert checksIn(result.value, "useTryQuiet") == 0;
}

test "raiseChecks: under manual memory a closure called where it is written keeps the check when its body raises" {
	const result = compileToC(MANUAL_IIFE_SRC, hostTargetInfo(), true);
	assert result.ok, result.error;
	assert checksIn(result.value, "useBareRaises") == 1;
}

const NEW_SRC = `
class Quiet { v: int32; constructor(v: int32) { this.v = v; } }
class Loud { v: int32; constructor(v: int32) { if (v > 5) throw new Error("big"); this.v = v; } }
function makeQuiet(n: int32): Quiet { return new Quiet(n); }
function useQuiet(n: int32): int32 {
	const q = makeQuiet(n);
	return q.v + 1;
}
function makeLoud(n: int32): Loud {
	const l = new Loud(n);
	return l;
}
function useLoud(n: int32): int32 {
	const l = makeLoud(n);
	return l.v + 1;
}
class Link { next: Link | null; constructor(next: Link | null, bad: boolean) { if (bad) throw new Error("bad"); this.next = next; } }
function makeLink(prev: Link | null, bad: boolean): Link { return new Link(prev, bad); }
console.log(String(useQuiet(1) + useLoud(2)) + (makeLink(null, false).next == null ? "" : "!"));
`;

test "raiseChecks: a new of a constructor that cannot raise adds no check to it or its callers" {
	const result = compileToC(NEW_SRC);
	assert result.ok, result.error;
	assert checksIn(result.value, "useQuiet") == 0;
	assert !functionBody(result.value, "makeQuiet").contains("msErr");
}

test "raiseChecks: a new of a constructor that raises frees the half-built object before it leaves" {
	const result = compileToC(NEW_SRC);
	assert result.ok, result.error;
	assert functionBody(result.value, "makeLoud").contains("if (MS_UNLIKELY(msErr)) { msDecref(_new");
	assert checksIn(result.value, "useLoud") == 1;
}

test "raiseChecks: a half-built object whose class can form a cycle is released through the cycle collector" {
	const result = compileToC(NEW_SRC);
	assert result.ok, result.error;
	assert functionBody(result.value, "makeLink").contains("if (MS_UNLIKELY(msErr)) { msDecrefCyclic(_new");
}

const THROWS_SRC = `
@throws
function freeQuiet(n: int32): int32 { return n + 1; }
class Holder {
	@throws
	keep(n: int32): int32 { return n + 2; }
	@throws
	static skeep(n: int32): int32 { return n + 3; }
	plain(n: int32): int32 { return n + 4; }
}
function useFree(n: int32): int32 {
	const v = freeQuiet(n);
	return v + 1;
}
function useKeep(h: Holder, n: int32): int32 {
	const v = h.keep(n);
	return v + 1;
}
function useStatic(n: int32): int32 {
	const v = Holder.skeep(n);
	return v + 1;
}
function usePlain(h: Holder, n: int32): int32 {
	const v = h.plain(n);
	return v + 1;
}
const h = new Holder();
console.log(String(useFree(1) + useKeep(h, 2) + useStatic(3) + usePlain(h, 4)));
`;

test "raiseChecks: @throws on a method makes its callers check as it does on a free function" {
	const result = compileToC(THROWS_SRC);
	assert result.ok, result.error;
	assert checksIn(result.value, "useFree") == 1;
	assert checksIn(result.value, "useKeep") == 1;
	assert checksIn(result.value, "useStatic") == 1;
	assert checksIn(result.value, "usePlain") == 0;
}

const HELD_SRC = `
function quietHeld(xs: int32[]): int32 {
	const dbl = (x: int32): int32 => x * 2;
	let s: int32 = 0;
	for (const x of xs) s += dbl(x);
	return s;
}
function* mapped(xs: int32[], f: (x: int32) => int32): Iterator<int32> {
	for (const x of xs) yield f(x);
}
function quietChain(xs: int32[]): int32 {
	let s: int32 = 0;
	for (const v of mapped(xs, (x: int32): int32 => x * 2)) s += v;
	return s;
}
function raisingHeld(xs: int32[]): int32 {
	const bad = (x: int32): int32 => { if (x > 100) throw new Error("big"); return x; };
	let s: int32 = 0;
	for (const x of xs) s += bad(x);
	return s;
}
function rebound(xs: int32[]): int32 {
	let f = (x: int32): int32 => x * 2;
	if (xs.length > 3) f = (x: int32): int32 => { if (x > 100) throw new Error("big"); return x; };
	let s: int32 = 0;
	for (const x of xs) s += f(x);
	return s;
}
const xs: int32[] = [1, 2, 3];
console.log(String(quietHeld(xs) + quietChain(xs) + raisingHeld(xs) + rebound(xs)));
`;

test "raiseChecks: a local written once with a closure takes its routine's verdict, a rebound one keeps its check" {
	const result = compileToC(HELD_SRC);
	assert result.ok, result.error;
	assert checksIn(result.value, "quietHeld") == 0, functionBody(result.value, "quietHeld");
	assert checksIn(result.value, "quietChain") == 0, functionBody(result.value, "quietChain");
	assert checksIn(result.value, "raisingHeld") == 1, functionBody(result.value, "raisingHeld");
	assert checksIn(result.value, "rebound") == 2, functionBody(result.value, "rebound");
}

const HOOKED_RELEASE_SRC = `
class Shape { area(): int32 { return 1; } }
class Square extends Shape { area(): int32 { return 4; } }
class Hooked { s: Shape = new Square(); }
function onDestroy(this h: Hooked): void { console.log(String(h.s.area())); }
struct Plate { s: Shape; }
function onDestroy(this p: Plate): void { console.log(String(p.s.area())); }
function dropHooked(n: int32, sink h: Hooked): int32 {
	return n + 1;
}
function dropPlate(n: int32, sink p: Plate): int32 {
	return n + 2;
}
function dropHookedArray(n: int32, sink xs: Hooked[]): int32 {
	return n + 3;
}
function dropNullable(n: int32, sink h: Hooked | null): int32 {
	return n + 4;
}
class Silent { v: int32 = 1; }
function onDestroy(this s: Silent): void { s.v = 0; }
function mayThrow(n: int32): int32 {
	if (n > 9) throw new Error("big");
	return n;
}
function holdsHookedAcrossRaise(n: int32): int32 {
	const h = new Hooked();
	return mayThrow(n);
}
function holdsSilentAcrossRaise(n: int32): int32 {
	const s = new Silent();
	return mayThrow(n);
}
console.log(String(dropHooked(1, new Hooked()) + dropPlate(1, { s: new Square() }) + dropHookedArray(1, [new Hooked()]) + dropNullable(1, new Hooked()) + holdsHookedAcrossRaise(1) + holdsSilentAcrossRaise(1)));
`;

test "raiseChecks: the release of a type whose destroy hook calls a dispatched method carries no check" {
	const result = compileToC(HOOKED_RELEASE_SRC);
	assert result.ok, result.error;
	assert checksIn(result.value, "dropHooked") == 0, functionBody(result.value, "dropHooked");
	assert checksIn(result.value, "dropPlate") == 0, functionBody(result.value, "dropPlate");
	assert checksIn(result.value, "dropHookedArray") == 0, functionBody(result.value, "dropHookedArray");
	assert checksIn(result.value, "dropNullable") == 0, functionBody(result.value, "dropNullable");
}

test "raiseChecks: unwinding clears the error flag around a release only when the hook it runs reads the flag" {
	const result = compileToC(HOOKED_RELEASE_SRC);
	assert result.ok, result.error;
	const hooked = functionBody(result.value, "holdsHookedAcrossRaise");
	const silent = functionBody(result.value, "holdsSilentAcrossRaise");
	assert hooked.contains("msErr = MS_FALSE;"), hooked;
	assert !silent.contains("msErr = MS_FALSE;"), silent;
}

const HELD_NEW_SRC = `
class Held { v: int32 = 1; }
function onDestroy(this h: Held): void { console.log("d"); }
class Picky { v: int32; constructor(v: int32) { if (v > 5) throw new Error("big"); this.v = v; } }
function onDestroy(this p: Picky): void { console.log("p"); }
function same(n: int32): int32 { return n; }
let seen: int32 = 0;
function holdsQuietNew(n: int32): void {
	const h = new Held();
	seen = same(n) == 1 ? h.v : n;
}
function holdsRaisingNew(n: int32): void {
	const p = new Picky(n);
	seen = same(n) == 1 ? p.v : n;
}
holdsQuietNew(1);
holdsRaisingNew(2);
console.log(String(seen));
`;

test "raiseChecks: a scope holding an object whose constructor and calls cannot raise gets no unwinding scaffold" {
	const result = compileToC(HELD_NEW_SRC);
	assert result.ok, result.error;
	const quiet = functionBody(result.value, "holdsQuietNew");
	assert quiet != "" && !quiet.contains("msErr"), quiet;
}

test "raiseChecks: a scope holding an object whose constructor raises keeps its unwinding scaffold" {
	const result = compileToC(HELD_NEW_SRC);
	assert result.ok, result.error;
	assert functionBody(result.value, "holdsRaisingNew").contains("msErr"), functionBody(result.value, "holdsRaisingNew");
}

const REBOUND_MODULE_SRC = `
type Pick = (n: int32) => int32;
let picker: Pick = (n: int32): int32 => n + 1;
function rebind(f: Pick): void { picker = f; }
function viaPicker(n: int32): int32 { return picker(n); }
function useViaPicker(n: int32): int32 {
	const v = viaPicker(n);
	return v + 1;
}
let other: Pick = (n: int32): int32 => n + 2;
function viaOther(n: int32): int32 { return other(n); }
function useViaOther(n: int32): int32 {
	const v = viaOther(n);
	return v + 1;
}
function picky(n: int32): int32 {
	if (n > 5) throw new Error("big");
	return n;
}
rebind(picky);
other = (n: int32): int32 => { if (n > 5) throw new Error("big"); return n; };
console.log(String(useViaPicker(1) + useViaOther(1)));
`;

test "raiseChecks: a module closure rebound after its declaration keeps the check of a call through it" {
	const result = compileToC(REBOUND_MODULE_SRC);
	assert result.ok, result.error;
	assert checksIn(result.value, "useViaPicker") == 1, functionBody(result.value, "useViaPicker");
	assert checksIn(result.value, "useViaOther") == 1, functionBody(result.value, "useViaOther");
}

const NO_THROW_SRC = `
type Visit = CFunction<(p: Ptr<void>) => void>;
type Quiet = NoThrow<Visit>;
struct Q { f: Quiet; }
struct P { f: Visit; }
function calm(p: Ptr<void>): void { }
function viaField(q: Q, p: Ptr<void>): int32 { q.f(p); return 1; }
function viaParam(f: Quiet, p: Ptr<void>): int32 { f(p); return 1; }
function viaLocal(q: Q, p: Ptr<void>): int32 { const f = q.f; f(p); return 1; }
function viaCast(raw: Visit, p: Ptr<void>): int32 { (raw as Quiet)(p); return 1; }
function viaBang(f: Quiet | null, p: Ptr<void>): int32 { f!(p); return 1; }
function viaNarrowed(f: Quiet | null, p: Ptr<void>): int32 { if (f != null) { f(p); } return 1; }
function viaResult(q: Q, p: Ptr<void>): int32 { const g = (): Quiet => q.f; g()(p); return 1; }
function plainField(q: P, p: Ptr<void>): int32 { q.f(p); return 1; }
function plainParam(f: Visit, p: Ptr<void>): int32 { f(p); return 1; }
function outerQuiet(q: Q, p: Ptr<void>): int32 { const a = viaField(q, p); return a + 1; }
function outerPlain(q: P, p: Ptr<void>): int32 { const a = plainField(q, p); return a + 1; }
function quietClosure(f: NoThrow<(n: int32) => int32>, n: int32): int32 { const r = f(n); return r + 1; }
function outerClosure(n: int32): int32 { const a = quietClosure((x: int32): int32 => x + 1, n); return a + 1; }
function plainClosure(f: (n: int32) => int32, n: int32): int32 { const r = f(n); return r + 1; }
const q: Q = { f: calm };
const pl: P = { f: calm };
const none = null as Ptr<void>;
console.log(String(viaField(q, none) + viaParam(calm, none) + viaLocal(q, none) + viaCast(calm, none) + viaBang(calm, none) + viaNarrowed(calm, none) + viaResult(q, none)
	+ plainField(pl, none) + plainParam(calm, none) + outerQuiet(q, none) + outerPlain(pl, none) + outerClosure(1) + plainClosure((x: int32): int32 => x, 2)));
`;

test "raiseChecks: a call through a NoThrow function value carries no error-flag check, by field, parameter, local, cast, narrowing and call result" {
	const result = compileToC(NO_THROW_SRC);
	assert result.ok, result.error;
	for (const name of ["viaField", "viaParam", "viaLocal", "viaCast", "viaBang", "viaNarrowed", "viaResult"]) {
		assert checksIn(result.value, name) == 0, name + ": " + functionBody(result.value, name);
	}
}

test "raiseChecks: a call through the same function type without NoThrow keeps its check" {
	const result = compileToC(NO_THROW_SRC);
	assert result.ok, result.error;
	assert checksIn(result.value, "plainField") == 1, functionBody(result.value, "plainField");
	assert checksIn(result.value, "plainParam") == 1, functionBody(result.value, "plainParam");
	assert checksIn(result.value, "plainClosure") == 1, functionBody(result.value, "plainClosure");
}

test "raiseChecks: a function whose only call is through a NoThrow value does not make its caller check" {
	const result = compileToC(NO_THROW_SRC);
	assert result.ok, result.error;
	assert checksIn(result.value, "outerQuiet") == 0, functionBody(result.value, "outerQuiet");
	assert checksIn(result.value, "outerPlain") == 1, functionBody(result.value, "outerPlain");
}

test "raiseChecks: a call through a NoThrow closure type carries no check and does not make its caller check" {
	const result = compileToC(NO_THROW_SRC);
	assert result.ok, result.error;
	assert checksIn(result.value, "quietClosure") == 0, functionBody(result.value, "quietClosure");
	assert checksIn(result.value, "outerClosure") == 0, functionBody(result.value, "outerClosure");
}

const NO_THROW_PARAM_SRC = `
type Visit = CFunction<(p: Ptr<void>) => void>;
type Quiet = NoThrow<Visit>;
type Reduce = CFunction<(acc: int32, x: int32) => int32>;
type QuietReduce = NoThrow<Reduce>;
extern function runPlain(f: Visit, p: Ptr<void>): int32 from "cRun";
extern function runQuiet(f: Quiet, p: Ptr<void>): int32 from "cRun";
extern function foldPlain(f: Reduce, n: int32): int32 from "cFold";
extern function foldQuiet(f: QuietReduce, n: int32): int32 from "cFold";
function calm(p: Ptr<void>): void { }
function add(acc: int32, x: int32): int32 { return acc + x; }
function convPlain(p: Ptr<void>): int32 { runPlain(calm, p); return 1; }
function convQuiet(p: Ptr<void>): int32 { runQuiet(calm, p); return 1; }
function castQuiet(raw: Visit, p: Ptr<void>): int32 { runQuiet(raw as Quiet, p); return 1; }
function passPlain(raw: Visit, p: Ptr<void>): int32 { runPlain(raw, p); return 1; }
function exprQuiet(n: int32): int32 { return foldQuiet(add, n) + foldQuiet(add, n + 1) + 1; }
function exprPlain(n: int32): int32 { return foldPlain(add, n) + 1; }
function outerQuiet(p: Ptr<void>): int32 { const a = convQuiet(p); return a + 1; }
function outerPlain(p: Ptr<void>): int32 { const a = convPlain(p); return a + 1; }
const none = null as Ptr<void>;
console.log(String(convPlain(none) + convQuiet(none) + castQuiet(calm, none) + passPlain(calm, none) + exprQuiet(1) + exprPlain(1) + outerQuiet(none) + outerPlain(none)));
`;

test "raiseChecks: an extern call whose function-typed parameter is NoThrow carries no error-flag check, by conversion, cast and result in an expression" {
	const result = compileToC(NO_THROW_PARAM_SRC);
	assert result.ok, result.error;
	for (const name of ["convQuiet", "castQuiet", "exprQuiet", "outerQuiet"]) {
		assert checksIn(result.value, name) == 0, name + ": " + functionBody(result.value, name);
	}
}

test "raiseChecks: an extern call whose function-typed parameter is a plain CFunction keeps its check" {
	const result = compileToC(NO_THROW_PARAM_SRC);
	assert result.ok, result.error;
	for (const name of ["convPlain", "passPlain", "exprPlain", "outerPlain"]) {
		assert checksIn(result.value, name) == 1, name + ": " + functionBody(result.value, name);
	}
}

const EMIT_SRC = `
function barrier(v: uint32): uint32 {
	@emit(\`/* ordering only */ __asm__("" : "+r"(\${v}));\`);
	return v;
}
function boom(v: uint32): uint32 {
	if (v == 0) throw new Error("zero");
	return v;
}
function holdsRaising(v: uint32): uint32 {
	@emit(\`__asm__("" : "+r"(\${boom(v)}));\`);
	return v;
}
function besideRaising(v: uint32): uint32 {
	const w = boom(v);
	@emit(\`__asm__("" : "+r"(\${w}));\`);
	return w;
}
function useBarrier(v: uint32): uint32 {
	const a = barrier(v);
	return a + 1;
}
function useHoldsRaising(v: uint32): uint32 {
	const a = holdsRaising(v);
	return a + 1;
}
function useBesideRaising(v: uint32): uint32 {
	const a = besideRaising(v);
	return a + 1;
}
console.log(String(useBarrier(3) + useHoldsRaising(5) + useBesideRaising(6)));
`;

test "raiseChecks: a routine whose only effect is an @emit cannot raise, so its caller carries no error-flag check" {
	const result = compileToC(EMIT_SRC);
	assert result.ok, result.error;
	assert checksIn(result.value, "useBarrier") == 0, functionBody(result.value, "useBarrier");
}

test "raiseChecks: an @emit that holds a raising call, or sits beside one, keeps its callers' check" {
	const result = compileToC(EMIT_SRC);
	assert result.ok, result.error;
	assert checksIn(result.value, "useHoldsRaising") == 1, functionBody(result.value, "useHoldsRaising");
	assert checksIn(result.value, "useBesideRaising") == 1, functionBody(result.value, "useBesideRaising");
}
