// @stdout: 30,40,50 30,40,50 30,40,50
// @exit: 0
// note: a macro that takes a function argument apart and splices it where no context types its parameters keeps the parameter types the checker gave it, including the extra parameter the argument slot padded onto it. The C build used to stop with "unresolved type (kind=48) reached codegen" while JS ran. Written annotations, contextual parameters, and a function expression.

import { Node } from "std/meta";

macro fuse(e: Node): Node {
	const g: Node = e.arguments[0];
	const inner: Node = e.callee.object;
	const f: Node = inner.arguments[0];
	const src: Node = inner.callee.object;
	return quote { ((): int32[] => {
		const out: int32[] = [];
		for (const v of ${src}) { const m = (${f})(v, 0); if ((${g})(m, 0)) out.push(m); }
		return out;
	})() };
}

const xs: int32[] = [1, 2, 3, 4, 5];
const annotated = fuse(xs.map((x: int32): int32 => x * 10).filter((y: int32): boolean => y > 20));
const contextual = fuse(xs.map((x) => x * 10).filter((y) => y > 20));
const expression = fuse(xs.map(function (x) { return x * 10; }).filter(function (y) { return y > 20; }));
console.log(annotated.join(",") + " " + contextual.join(",") + " " + expression.join(","));
