// E2E C: a loop that pushes at most once per step onto a fresh array presizes it and writes by index or cursor
// (NIM-REF TR-41); runtime results across grow, shrink and raise: corpus presizedPushBuild.

import { compileToC, builtModuleC } from "../helpers";
import { hostTargetInfo } from "../../checker/types";

function emitted(body: string, danger: boolean): string {
	const c = compileToC(`
function f(a: int32[]): int32[] {
	${body}
}
const xs: int32[] = [1, 2, 3];
console.log(f(xs).length);`, hostTargetInfo(), false, true, danger);
	return c.ok ? c.value : "error: " + c.error;
}

function builtC(name: string, body: string, danger: boolean): string {
	const source = `function f(a: int32[]): int32[] {\n\t${body}\n}\nconst xs: int32[] = [1, 2, 3];\nconsole.log(f(xs).length);\n`;
	return builtModuleC("presizedPushEmit", name, source, danger ? ["--danger"] : []);
}

const SET_LEN = "msGenericArraySetLen(";
const SET_LEN_UNINIT = "msGenericArraySetLenUninit(";

function presizedForOverwrite(c: string): boolean {
	return c.split(SET_LEN_UNINIT).length == 2 && c.split(SET_LEN).length == 2;
}

test "presized push: a mapped toArray sizes its result and cuts it on shrink" {
	const c = builtC("maptoarray", "return a.values().map((x) => x * 2).toArray();", true);
	assert !c.startsWith("error:"), c.slice(0, 400);
	assert presizedForOverwrite(c), "expected the presize and the cut";
}

test "presized push: a for-of push loop onto a fresh array is presized" {
	const c = emitted("const out: int32[] = []; for (const x of a) out.push(x * 3); return out;", true);
	assert !c.startsWith("error:"), c.slice(0, 400);
	assert presizedForOverwrite(c), "expected the presize and the cut";
}

test "presized push: elements that hold a reference are presized zeroed" {
	const c = emitted("const out: string[] = []; for (const x of a) out.push(`${x}`); console.log(out.join(\",\")); return a;", true);
	assert !c.startsWith("error:"), c.slice(0, 400);
	assert !c.includes(SET_LEN_UNINIT), "a string array grew without zeroing its slots";
	assert c.includes("ArraySetLen("), "the string push loop was not presized";
}

test "presized push: a filter writes its kept elements through a cursor and fits the capacity it holds" {
	for (const [name, body] of [
		["filtertoarray", "return a.values().filter((x) => x > 1).toArray();"],
		["arrayfilter", "return a.filter((x) => x > 1);"],
		["forofif", "const out: int32[] = []; for (const x of a) { if (x > 1) out.push(x); } return out;"],
	]) {
		const c = builtC(name, body, true);
		assert !c.startsWith("error:"), c.slice(0, 400);
		assert presizedForOverwrite(c), `${name}: expected the presize and the cut`;
		assert c.includes("dollark_") && c.includes("msGenericArrayFitCap("), `${name}: expected the cursor and the capacity fit`;
	}
}

test "presized push: a checked for-of that pushes under a test writes its kept elements through a span" {
	const c = builtC("forofifchecked", "const out: int32[] = []; for (const x of a) { if (x > 1) out.push(x); } return out;", false);
	assert !c.startsWith("error:"), c.slice(0, 400);
	assert presizedForOverwrite(c), "expected the presize and the cut";
	assert c.includes("msSpanAccess(dollarspan_"), "the checked presized loop does not store through a span";
	assert !c.includes("msSpanAccessUnchecked(") || c.includes("msBlockRoomSpan("), "the checked presized loop drops a bound check outside a block that checked the room";
}

test "presized push: a test of the counter that wraps the whole step joins the fast loop's condition" {
	for (const [name, body] of [
		["arrayfilterguard", "return a.filter((x) => x > 1);"],
		["handguard", "const out: int32[] = []; const n = a.length as int64; let i: int64 = 0; while (i < n) { if (i < (a.length as int64)) { const x = a[i]; if (x > 1) out.push(x); } i += 1; } return out;"],
	]) {
		const c = builtC(name, body, true);
		assert !c.startsWith("error:"), c.slice(0, 400);
		assert presizedForOverwrite(c), `${name}: expected the presize and the cut`;
		const fast = c.slice(c.indexOf(SET_LEN_UNINIT), c.indexOf(SET_LEN));
		assert fast.includes(".len)))) break;"), `${name}: the fast loop's condition does not test the source length`;
		assert !fast.includes(".len)) {"), `${name}: the fast loop still tests the source length inside its step`;
	}
}

test "presized push: two pushes on one path keep the push loop" {
	const c = emitted("const out: int32[] = []; for (const x of a) { if (x > 1) out.push(x); out.push(x); } return out;", true);
	assert !c.startsWith("error:"), c.slice(0, 400);
	assert !c.includes(SET_LEN), "a step that can push twice was presized";
}

test "presized push: a body that reads the array it builds keeps the push loop" {
	const c = emitted("const out: int32[] = []; for (const x of a) out.push(x + out.length); return out;", true);
	assert !c.startsWith("error:"), c.slice(0, 400);
	assert !c.includes(SET_LEN), "a loop that reads its result was presized";
}

const TWO_STEPS = "const out: int32[] = []; let i: int64 = 0; while (i < a.length) { out.push(a[i]); i++; i++; } return out;";

test "presized push: a while loop stepping its counter through a checked increment is presized" {
	const c = emitted("const out: int32[] = []; let i: int64 = 0; while (i < a.length) { out.push(a[i]); i++; } return out;", false);
	assert !c.startsWith("error:"), c.slice(0, 400);
	assert presizedForOverwrite(c), "expected the presize and the cut";
}

test "presized push: a counter stepped twice keeps the push loop" {
	const c = emitted(TWO_STEPS, true);
	assert !c.startsWith("error:"), c.slice(0, 400);
	assert !c.includes(SET_LEN), "a loop that steps its counter twice was presized";
}

test "presized push: a counter stepped twice through checked increments keeps the push loop" {
	const c = emitted(TWO_STEPS, false);
	assert !c.startsWith("error:"), c.slice(0, 400);
	assert !c.includes(SET_LEN), "a checked second step of the counter went unseen";
}

test "presized push: a loop inside a try keeps the push loop" {
	const c = emitted("const out: int32[] = []; try { for (const x of a) out.push(x); } catch (e) {} return out;", true);
	assert !c.startsWith("error:"), c.slice(0, 400);
	assert !c.includes(SET_LEN), "a loop whose partial result a catch can read was presized";
}

test "presized push: a checked build presizes too" {
	const c = builtC("checkedtoarray", "return a.values().map((x) => x * 2).toArray();", false);
	assert !c.startsWith("error:"), c.slice(0, 400);
	assert presizedForOverwrite(c), "a checked build kept the push loop";
}
