import { compileToC, withoutReachHooks } from "../helpers";
import { hostTargetInfo } from "../../checker/types";

struct CycleShape {
	declarations: string;
	field: string;
	cyclic: boolean;
}

test "array fields are cycle edges only when their element graph reaches the owner" {
	const cases: CycleShape[] = [
		{ declarations: "class Node { other: Node | null = null; kids: Node[] = []; } const a = new Node(); const b = new Node(); a.kids.push(b); b.kids.push(a);", field: "kids", cyclic: true },
		{ declarations: "class Grid { cells: Grid[][] = []; } const a = new Grid(); const b = new Grid(); a.cells.push([b]); b.cells.push([a]);", field: "cells", cyclic: true },
		{ declarations: "class Leaf { name: string = \"\"; } class Holder { leaves: Leaf[] = []; } const h = new Holder(); h.leaves.push(new Leaf());", field: "leaves", cyclic: false },
	];
	for (const c of cases) {
		const result = compileToC(c.declarations);
		assert result.ok, result.ok ? "" : result.error;
		assert withoutReachHooks(result.value).contains(`msOrcTraceRef((&((*self_p0).${c.field})), callback_p1);`) == c.cyclic, c.field + " trace";
		assert result.value.contains(`msDecrefCyclicEdge(self_p0, (*self_p0).${c.field})`) == c.cyclic, c.field + " release";
	}
}

function declaresItemArrayOp(c: string, op: string, params: string): boolean {
	for (const line of c.split("\n")) {
		const open = line.indexOf("(");
		if (!line.startsWith("void Item__") || open < 0 || !line.endsWith(params)) continue;
		const name = line.substring(0, open);
		if (name.endsWith(op) && name.contains("Array_")) return true;
	}
	return false;
}

test "hook discovery traverses tuple and generic element containers to the managed leaf" {
	for (const container of ["[Vec<Item>, int32]", "Pair<Vec<Item>>"]) {
		const result = compileToC(`
struct Item { s: string; n: int32; }
struct Pair<T> { a: T; k: int32; }
function rows(): Vec<${container}> { return []; }
const r = rows();
console.log(r.length);
`);
		assert result.ok, result.ok ? "" : result.error;
		assert declaresItemArrayOp(result.value, "Destroy", "Array* self_p0);"), container + " destroy ABI";
		if (container == "[Vec<Item>, int32]") {
			assert declaresItemArrayOp(result.value, "Sink", "Array* src_p1);"), container + " sink ABI";
		} else {
			assert declaresItemArrayOp(result.value, "Copy", "Array* src_p1);"), container + " copy ABI";
		}
	}
}

test "a union-of-literals field is a string with string hooks in a struct that has no other string" {
	const result = compileToC(`
type Fmt = "a" | "b";
struct Slot { k: Fmt; n: int32; }
struct Outer { slot: Slot; tag: int32; }
function dup(o: Outer): Outer { const t = o; return t; }
function run(): int32 { const grid: Slot[2] = [{ k: "a", n: 1 }, { k: "b", n: 2 }]; return dup({ slot: grid[0], tag: 1 }).tag; }
console.log(run());
`);
	assert result.ok, result.ok ? "" : result.error;
	assert result.value.contains("msStringDecref((*self_p0).k);"), "owner destroy releases the union field";
	assert result.value.contains("msStringCopy((&((*dest_p0).k)), (*src_p1).k);"), "owner copy retains the union field";
	assert result.value.contains("Destroy((&((*self_p0).slot)));"), "a struct in a struct runs the field's hooks";
	assert result.value.contains("Destroy((&(grid_1_)));"), "a sized array of the struct is destroyed with its owner";
}

test "a literal member beside null or another type makes its owner a string owner too" {
	for (const field of ["\"a\" | \"b\" | null", "\"a\" | \"b\" | int32", "\"a\""]) {
		const result = compileToC(`
struct Slot { k: ${field}; n: int32; }
function dup(s: Slot): Slot { const t = s; return t; }
console.log(dup({ k: "a", n: 1 }).n);
`);
		assert result.ok, result.ok ? "" : result.error;
		assert result.value.contains("Copy((&(dollarborrow_"), field + " copy hook";
	}
}

test "the hooks of a struct holding a string in a scalar union call each runtime routine under its own operation" {
	for (const danger of [false, true]) {
		const result = compileToC(`
struct Cell { v: int32 | string; n: int32; }
function pick(cells: Cell[], i: int32): Cell { return cells[i]; }
const cells: Cell[] = [{ v: ["a", "b"].join(""), n: 1 }, { v: 2, n: 2 }];
let kept = pick(cells, 0);
const copy = kept;
kept = pick(cells, 1);
let moved: Cell = { v: 7, n: 3 };
const taken = move moved;
moved = { v: "c", n: 4 };
console.log(kept.n, copy.n, taken.n, moved.n);
`, hostTargetInfo(), false, false, danger);
		assert result.ok, result.ok ? "" : result.error;
		assert result.value.contains("msStringWasMoved(") && result.value.contains("msStringIncref("), "the union's move and copy hooks are lifted";
	}
}
