import { compileToJS } from "../helpers";

test "heldMemberPlaces: an out argument of a kept member is the field's place" {
	const r = compileToJS(`type T = { v: string | number };
const it = { v: 7 } satisfies T;
function setN(out x: number): void { x = 9; }
setN(it.v);
console.log(it.v * 2);
`);
	assert r.ok;
	if (r.ok) { assert r.value.contains(", \"v\"]);"), r.value; }
}
