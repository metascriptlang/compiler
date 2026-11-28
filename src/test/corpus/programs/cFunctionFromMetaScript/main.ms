// A `.ms` file spells a plain C function pointer as CFunction<F>, with no header: a module-level
// function reaches libc's qsort and a thread start routine as its C symbol, a struct field typed
// `CFunction<F> | null` has C's layout (C reads and calls it, and sees NULL once it is set to
// null), a C function pointer read back as Ptr<void> is called through `as CFunction<F>`, a
// generic function is instantiated into the slot, and a raise inside a function C calls back
// reaches the try around the C call.
//
// @skip-js: binds the C fixture cfn.c and libc's qsort; the JS backend has no C linkage
// @skip-raiser: qsort and the fixture call back into compiled code, which the Raiser's host bridge does not
// @stdout: 9,7,5,3,1|40 true -40|70|1|42|5 12|caught
// @exit: 0
@include("./cfn.h")
@compile("./cfn.c")

type Destroy = CFunction<(p: Ptr<void> | null) => void>;
type Start = CFunction<(arg: Ptr<void> | null) => Ptr<void> | null>;
type Compare = CFunction<(a: Ptr<void>, b: Ptr<void>) => int32>;
type Unary = CFunction<(n: int32) => int32>;

extern function qsort(base: Ptr<void>, count: uint64, size: uint64, compare: Compare): void;
extern function corpusCfnCallSlot(slot: Ptr<void>): int32;
extern function corpusCfnRunThread(start: Start, arg: Ptr<void> | null): int32;
extern function corpusCfnPlusTwenty(): Ptr<void>;
extern function corpusCfnApply(f: Unary, x: int32): int32;

struct Slot { destroy: Destroy | null; k: int32; }

function descending(a: Ptr<void>, b: Ptr<void>): int32 {
	return (b as Ptr<int32>)[0] - (a as Ptr<int32>)[0];
}
function refuse(n: int32): int32 {
	throw new Error("no answer");
}
function timesTen(p: Ptr<void> | null): void {
	if (p === null) return;
	const cell = p as Ptr<int32>;
	cell[0] = cell[0] * 10;
}
function echo(arg: Ptr<void> | null): Ptr<void> | null { return arg; }
function same<T>(x: T): T { return x; }
function addSeven(n: int32): int32 { return n + 7; }

const xs: int32[] = [5, 3, 9, 1, 7];
qsort(xs as Span<int32> as Ptr<void>, 5, 4, descending);

let slot: Slot = { destroy: timesTen, k: 4 };
const called = corpusCfnCallSlot(slot as Ptr<Slot> as Ptr<void>);
const filled = slot.destroy !== null;
slot.destroy = null;
const cleared = corpusCfnCallSlot(slot as Ptr<Slot> as Ptr<void>);

const cell: int32[] = [7];
const fallback: Destroy = slot.destroy ?? timesTen;
fallback(cell as Span<int32> as Ptr<void>);

const threaded = corpusCfnRunThread(echo, cell as Span<int32> as Ptr<void>);
const plusTwenty = (corpusCfnPlusTwenty() as Unary)(22);
const instantiated: Unary = same;

let raised = "not caught";
try {
	corpusCfnApply(refuse, 1);
} catch (e) {
	raised = "caught";
}
console.log(`${xs.join(",")}|${called} ${filled} ${cleared}|${cell[0]}|${threaded}|${plusTwenty}|${instantiated(5)} ${corpusCfnApply(addSeven, 5)}|${raised}`);
