// A kept `{…} satisfies T` value reaches the extension functions and the overload sets whose parameter is
// Readonly<T> as a named value does, and is refused by a writable T with the write-back hint.
import { hasError, strictErrorCount, SHAPE, READONLY_PARAM } from "./helpers";

test "satisfiesKeptValueCalls: an extension reading Readonly<T> is found on the value, on its copy and on a generic instance" {
	const source = SHAPE +
		"function describe(this s: Readonly<Shape>): string { return s.kind + s.size; }\n" +
		"interface Box<T> { v: T }\n" +
		"function first<T>(this x: Readonly<Box<T>>): T { return x.v; }\n" +
		"const p = { kind: \"circle\", size: 2 } satisfies Shape;\n" +
		"const k = p;\n" +
		"const q: Shape = { kind: \"square\", size: 3 };\n" +
		"const b = { v: 5 } satisfies Box<number>;\n" +
		"console.log(p.describe(), k.describe(), q.describe(), b.first() + 1);";
	assert strictErrorCount(source) == 0;
}

test "satisfiesKeptValueCalls: an extension taking a writable T is refused on the value with the write-back wording" {
	const source = SHAPE +
		"function grow(this s: Shape): void { s.size = 3; }\n" +
		"const p = { kind: \"circle\", size: 2 } satisfies Shape;\n" +
		"p.grow();";
	assert hasError(source, "Argument type mismatch in 'grow' receiver");
	assert hasError(source, READONLY_PARAM);
}

test "satisfiesKeptValueCalls: an extension of an unrelated interface is not found on the value" {
	const far = SHAPE + "interface Other { name: string }\nfunction nm(this o: Readonly<Other>): string { return o.name; }\nconst p = { kind: \"circle\", size: 2 } satisfies Shape;\np.nm();";
	assert hasError(far, "Property 'nm' does not exist");
}

test "satisfiesKeptValueCalls: an extension of Readonly<T> is not found on a plain literal without satisfies" {
	const plain = SHAPE + "function describe(this s: Readonly<Shape>): string { return s.kind; }\nconst q = { kind: \"circle\", size: 2 };\nq.describe();";
	assert hasError(plain, "Property 'describe' does not exist");
}

test "satisfiesKeptValueCalls: two overloads whose this both admit the value are ambiguous, as for a named receiver's explicit call" {
	const source = "interface Named { mode: \"a\" | \"b\" }\ninterface Aged { mode: \"a\" | \"b\"; age: number }\n" +
		"function who(this x: Readonly<Named>): string { return x.mode; }\n" +
		"function who(this x: Readonly<Aged>): string { return x.mode; }\n" +
		"const a = { mode: \"a\", age: 3 } satisfies Aged;\n" +
		"a.who();";
	assert hasError(source, "Ambiguous call to overloaded extension method 'who'");
}

const OVERLOADS = SHAPE + "interface Base { kind: Kind }\ninterface Box { w: number; h: number }\n";

const KEPT = "const p = { kind: \"circle\", size: 2 } satisfies Shape;\n";

test "satisfiesKeptValueCalls: an overloaded function takes the value where a single function does" {
	assert strictErrorCount(OVERLOADS + "function who(s: Readonly<Shape>): string { return s.kind; }\n" + KEPT + "who(p);") == 0;
	assert strictErrorCount(OVERLOADS + "function who(s: Readonly<Shape>): string;\nfunction who(s: string): string;\nfunction who(s: Readonly<Shape> | string): string { return \"k\"; }\n" + KEPT + "who(p); who(\"x\");") == 0;
	assert strictErrorCount(OVERLOADS + "function who(s: Readonly<Shape>): string { return \"s\"; }\nfunction who(s: Readonly<Box>): string { return \"b\"; }\n" + KEPT + "who(p);") == 0;
	assert strictErrorCount(OVERLOADS + "function who(s: Readonly<Shape>): string;\nfunction who(s: Readonly<Base>): string;\nfunction who(s: Readonly<Shape> | Readonly<Base>): string { return \"k\"; }\n" + KEPT + "who(p);") == 0;
}

test "satisfiesKeptValueCalls: an overload set takes a held value, its copy and a generic instance" {
	const held = "type Item = { id: string | number };\nfunction who(s: Readonly<Item>): string { return \"i\"; }\nfunction who(s: string): string { return \"s\"; }\nconst p = { id: 7 } satisfies Item;\nconst c = p;\nwho(p); who(c);";
	assert strictErrorCount(held) == 0;
	const generic = "type Box2<T> = { value: T; tag: \"box\" | \"bag\" };\nfunction who<T>(s: Readonly<Box2<T>>): string;\nfunction who(s: string): string;\nfunction who<T>(s: Readonly<Box2<T>> | string): string { return \"k\"; }\nconst p = { value: 1.5, tag: \"box\" } satisfies Box2<number>;\nwho(p);";
	assert strictErrorCount(generic) == 0;
}

test "satisfiesKeptValueCalls: an overload set takes a value of a tagged union or a nullable carrier" {
	const tagged = "type A = { tag: \"a\"; v: number }; type B = { tag: \"b\"; s: string };\ntype U = A | B;\ninterface Box { w: number; h: number }\nfunction who(s: Readonly<U>): string { return \"u\"; }\nfunction who(s: Readonly<Box>): string { return \"b\"; }\nconst p = { tag: \"a\", v: 1 } satisfies U;\nwho(p);";
	assert strictErrorCount(tagged) == 0;
	const nullable = "type Item = { id: string | number };\ninterface Box { w: number; h: number }\nfunction who(s: Readonly<Item> | null): string { return \"i\"; }\nfunction who(s: Readonly<Box>): string { return \"b\"; }\nconst p = { id: 7 } satisfies Item;\nwho(p);";
	assert strictErrorCount(nullable) == 0;
}

test "satisfiesKeptValueCalls: an overload set of writable parameters still refuses the value, naming the write-back" {
	const source = OVERLOADS + "function who(s: Shape): string { return \"s\"; }\nfunction who(s: string): string { return \"t\"; }\n" + KEPT + "who(p);";
	assert hasError(source, "No matching overload for 'who'");
	assert hasError(source, READONLY_PARAM + "Shape>");
}

test "satisfiesKeptValueCalls: the hint names a writable signature once and never wraps a read-only parameter in Readonly again" {
	const source = OVERLOADS + "function who(s: Shape): string;\nfunction who(s: string): string;\nfunction who(s: Readonly<Shape> | string): string { return \"k\"; }\n" +
		"const q = { kind: \"circle\", size: \"x\" } satisfies { kind: Kind; size: string };\nwho(q);";
	assert hasError(source, READONLY_PARAM + "Shape> to only read it");
	assert !hasError(source, READONLY_PARAM + "Readonly<Shape>");
}
