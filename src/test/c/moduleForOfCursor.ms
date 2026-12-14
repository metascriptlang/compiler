import { compileToC } from "../helpers";

const SHAPES = "class Shape { area(): float64 { return 0.0; } }\n"
	+ "class Circle extends Shape { r: float64 = 1.0; area(): float64 { return this.r * this.r * 3.0; } }\n"
	+ "class Sq extends Circle { area(): float64 { return this.r * this.r; } }\n"
	+ "const shapes: Shape[] = [new Circle(), new Sq()];\n";

function increfs(code: string): int32 {
	return (code.split("Incref(").length - 1) as int32;
}

function heldBy(decls: string, loop: string): int32 {
	const bare = compileToC(decls + "let total = 0.0;\nconsole.log(total);\n");
	if (!bare.ok) throw new Error(bare.error);
	const looped = compileToC(decls + "let total = 0.0;\n" + loop + "console.log(total);\n");
	if (!looped.ok) throw new Error(looped.error);
	return increfs(looped.value) - increfs(bare.value);
}

test "moduleForOfCursor: a module-level for-of over class references lends each element to a call of an overridden method" {
	assert heldBy(SHAPES, "for (const s of shapes) total += s.area();\n") == 0;
}

test "moduleForOfCursor: a module-level for-of over nullable class references lends each element" {
	assert heldBy(SHAPES + "const maybe: (Shape | null)[] = [new Circle(), null];\n", "for (const s of maybe) { if (s != null) total += s.area(); }\n") == 0;
}

test "moduleForOfCursor: a store into the array in the loop body makes the loop hold each element by a count" {
	assert heldBy(SHAPES, "for (const s of shapes) { shapes[0] = new Circle(); total += s.area(); break; }\n") >= 1;
}
