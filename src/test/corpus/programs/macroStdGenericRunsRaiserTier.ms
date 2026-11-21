// @stdout: ir glsl
// @exit: 0
// note: a macro body slices and splices an array of sized numbers, and calls a module function that slices an array of a class. The build's std declares `slice` and `splice` for those elements in its native tier; the compile-time engine runs them through the same generics of its own tier. Before, with std checked from source, the engine lowered the native body, whose `growEmpty` it cannot resolve, and the checker segfaulted (exit 139).
import { Node, error } from "std/meta";

class Cell { v: int32 = 0; }

function rest(cs: Cell[]): Cell[] { return cs.slice(1); }

macro numbers(form: Node): Node {
	const xs: int32[] = [1, 2, 3, 4];
	const ys = xs.slice(1);
	ys.splice(0, 1);
	const bytes: uint8[] = [5, 6];
	const copy = bytes.slice(0);
	if (ys.length != 2 || ys[0] != 3 || copy.length != 2) error("sized-number slice or splice gave a wrong array", form);
	return form;
}

macro cells(form: Node): Node {
	const cs: Cell[] = [new Cell(), new Cell()];
	cs[1].v = 7;
	const ds = rest(cs);
	cs.splice(0, 1);
	if (ds.length != 1 || ds[0].v != 7 || cs.length != 1) error("class slice or splice gave a wrong array", form);
	return form;
}

console.log(numbers("ir") + " " + cells("glsl"));
