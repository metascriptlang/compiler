import { compileToCWithStd, compileToJSWithStd } from "../helpers";

test "a @comptime block runs a std generic on sized numbers and on a class through its Raiser tier, on C and JS" {
	const source = `class Cell { v: int32 = 0; }
const a = @comptime {
	const xs: int32[] = [1, 2, 3, 4];
	const ys = xs.slice(1);
	ys.splice(0, 1);
	const cs: Cell[] = [new Cell(), new Cell()];
	cs[1].v = 7;
	const ds = cs.slice(1);
	return (ys.length * 10 + ys[0]) * 100 + ds[0].v;
};
console.log(a);`;
	for (const result of [compileToCWithStd(source), compileToJSWithStd(source)]) {
		assert result.ok, result.ok ? "" : result.error;
		if (result.ok) assert result.value.contains("2307"), result.value;
	}
}

test "a macro body and the module function it calls run a std generic on a class array through its Raiser tier" {
	const source = `import { Node } from "std/meta";
class Cell { v: int32 = 0; }
function rest(cs: Cell[]): Cell[] { return cs.slice(1); }
macro stage(form: Node): Node {
	const xs: uint8[] = [1, 2];
	const ys = xs.slice(0);
	const cs: Cell[] = [new Cell(), new Cell()];
	const ds = rest(cs);
	cs.splice(0, 1);
	return form;
}
console.log(stage("ir"));`;
	for (const result of [compileToCWithStd(source), compileToJSWithStd(source)]) assert result.ok, result.ok ? "" : result.error;
}
