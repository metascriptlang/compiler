import { checkOnly } from "../helpers";

const SRC_HELD = `
struct W { length: number; }
function len<T extends { length: number }>(a: T): number { return a.length; }
const w: W = { length: 7 };
const a = len(w);
const b = len({ length: 3 });
const c = len([1, 2]);
const d = len("abc");
`;

const SRC_REFUSED = `
struct W { length: number; }
struct S { length: string; }
struct N { size: number; }
function len<T extends { length: number }>(a: T): number { return a.length; }
function plain(a: { length: number }): number { return a.length; }
const w: W = { length: 7 };
const s: S = { length: "x" };
const n: N = { size: 1 };
const a = plain(w);
const b = len(s);
const c = len(n);
`;

test "a string, an array, a struct and an object literal satisfy a length constraint" {
	const errors = checkOnly(SRC_HELD).errors;
	assert errors.length == 0, "every call must check: " + errors.join("\n");
}

test "a member of another type or a missing member still fails the constraint" {
	const text = checkOnly(SRC_REFUSED).errors.join("\n");
	assert text.contains("Type 'S' does not satisfy constraint '{ length: number; }'"), "len(s) must be refused: " + text;
	assert text.contains("Type 'N' does not satisfy constraint '{ length: number; }'"), "len(n) must be refused: " + text;
}

test "a struct is still refused where a plain parameter would cross its layout" {
	const text = checkOnly(SRC_REFUSED).errors.join("\n");
	assert text.contains("Argument type mismatch in 'plain' arg 0: got W, expected { length: number; }"), "plain(w) must be refused: " + text;
}
