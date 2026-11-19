// @stdout: 7 9|0 -1|6|none:4 b:4|10 0 4 0|6|a1.5
// note: a module pass that returns its module untouched must hand back every flag the parser wrote and every arrow default, because the checker reads them: an extension call after `?.` (the chain flags), `?.[` and `?.(` links, an optional arrow parameter (its null default), an abstract class with an optional field, `import type`, and a template step. Before, all of these were lost on the macro wire, so the chain rejected `read()` and the arrow wanted both arguments.

import type { Shape } from "./lib";
import { area } from "./lib";

interface Leaf {
	n: int32;
}

interface Outer {
	leaf: Leaf;
}

function read(this leaf: Leaf): int32 {
	return leaf.n;
}

function plus(this leaf: Leaf, k: int32): int32 {
	return leaf.n + k;
}

function chained(value: Outer | null): string {
	return `${value?.leaf.read() ?? 0} ${value?.leaf.plus(2) ?? -1}`;
}

const pick = (x: number, mods?: number): number => x + (mods ?? 0);

abstract class Base {
	label?: string;
	abstract size(): int32;
	describe(): string {
		return `${this.label ?? "none"}:${this.size()}`;
	}
}

class Box extends Base {
	size(): int32 {
		return 4;
	}
}

function callFirst(list: ((n: int32) => int32)[] | null): int32 {
	return list?.[0](5) ?? 0;
}

function callMaybe(f: ((n: int32) => int32) | null): int32 {
	return f?.(3) ?? 0;
}

const shape: Shape = { w: 2, h: 3 };
const box = new Box();
box.label = "b";
const fns: ((n: int32) => int32)[] = [(n: int32): int32 => n * 2];
const step = 1.5;
console.log(`${chained({ leaf: { n: 7 } })}|${chained(null)}|${pick(1) + pick(2, 3)}|${new Box().describe()} ${box.describe()}|${callFirst(fns)} ${callFirst(null)} ${callMaybe((n: int32): int32 => n + 1)} ${callMaybe(null)}|${area(shape)}|a${step}`);
