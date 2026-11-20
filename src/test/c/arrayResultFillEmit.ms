// E2E C: array methods that write every slot of a fresh result (map, slice) skip the zero fill only for plain data;
// runtime results, a callback that shrinks the source included: lang/arrayIteration.

import { builtModuleC } from "../helpers";

const ZEROED = "msGenericArraySetLen(";
const UNINIT = "msGenericArraySetLenUninit(";

function built(name: string, elem: string, body: string): string {
	const source = `class Box { v: int32 = 0; constructor(v: int32) { this.v = v; } }
function f(a: int32[]): ${elem}[] {
	${body}
}
const xs: int32[] = [1, 2, 3];
console.log(f(xs).length);
`;
	return builtModuleC("arrayResultFillEmit", name, source, ["--release"]);
}

test "array result fill: map and slice of plain data grow their result without zeroing it" {
	for (const [name, body] of [
		["mapint", "return a.map((x) => x * 2);"],
		["sliceint", "return a.slice(1, 3);"],
	]) {
		const c = built(name, "int32", body);
		assert !c.startsWith("error:"), c.slice(0, 400);
		assert c.includes(UNINIT) && !c.includes(ZEROED), `${name}: expected the result grown without its zero fill`;
	}
}

test "array result fill: a result whose elements hold a reference is grown zeroed" {
	for (const [name, elem, body] of [
		["mapstring", "string", "return a.map((x) => `${x}`);"],
		["mapbox", "Box", "return a.map((x) => new Box(x));"],
	]) {
		const c = built(name, elem, body);
		assert !c.startsWith("error:"), c.slice(0, 400);
		assert !c.includes(UNINIT), `${name}: a result of references grew without zeroing its slots`;
	}
}
