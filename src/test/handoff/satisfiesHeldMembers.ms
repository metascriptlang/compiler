// A member `{…} satisfies T` gives one member of a union, nullable or optional field is held: every read takes that
// member, a store and a guard are checked against it, and the value still passes where Readonly<T> is asked for.
import { hasError, strictErrorCount, ITEM, ITEM_VALUE, WRITE_BACK, READONLY_PARAM, NO_WRITE_THROUGH, NEVER_CONVERTS_BACK } from "./helpers";

test "satisfiesHeldMembers: a member that fits one member of its union or nullable field reads as that member" {
	const source = ITEM_VALUE +
		"interface Limits { max: number | null; min?: number }\n" +
		"interface ErrorData { name: string; message?: string | ((p: string) => string) }\n" +
		"const part = { max: 81 } satisfies Limits;\n" +
		"const withFn = { name: \"A\", message: (p: string) => \"got \" + p } satisfies ErrorData;\n" +
		"const withText = { name: \"B\", message: \"plain\" } satisfies ErrorData;\n" +
		"const inline = { value: 4, tag: null } satisfies { value: number | string; tag: string | null };\n" +
		"console.log(it.id * 2, it.label.toUpperCase(), part.max + 1, withFn.message(\"x\"), withText.message.toUpperCase(), inline.value * 2);";
	assert strictErrorCount(source) == 0;
}

test "satisfiesHeldMembers: the kept value reaches Readonly<T>, and a store of its member and a guard on it check against that member" {
	const source = ITEM_VALUE +
		"function show(x: Readonly<Item>): string { return typeof x.id == \"number\" ? \"n\" + x.id : \"s\" + x.id; }\n" +
		"it.id = 8;\n" +
		"if (typeof it.id == \"number\") { it.id = it.id + 1; }\n" +
		"console.log(show(it), it.id + 1);";
	assert strictErrorCount(source) == 0;
}

test "satisfiesHeldMembers: a store the held member does not take is refused" {
	assert hasError(ITEM_VALUE + "it.id = \"s\";", "'string' is not assignable to type 'number'");
	assert hasError("interface Config { port: number | null }\nconst part = { port: 81 } satisfies Config;\npart.port = null;", "'null' is not assignable to type 'number'");
}

test "satisfiesHeldMembers: a value whose members hold nothing narrower keeps type T and still meets a writable T" {
	const source = ITEM + "function getId(): string | number { return 1; }\n" +
		"function take(x: Item): void { x.id = \"s\"; }\n" +
		"const o = { id: getId(), label: null } satisfies Item;\n" +
		"take(o);\n" +
		"console.log(o.label);";
	assert strictErrorCount(source) == 0;
}

test "satisfiesHeldMembers: a union target keeps the member of the matched variant" {
	const variants = "type A = { kind: \"a\"; n: number | string };\ntype B = { kind: \"b\"; s: string };\n";
	const source = variants +
		"const a = { kind: \"a\", n: 3 } satisfies A | B;\n" +
		"console.log(a.n * 2);";
	assert strictErrorCount(source) == 0;
	assert hasError(variants + "function take(x: A | B): void {}\nconst a = { kind: \"a\", n: 3 } satisfies A | B;\ntake(a);", "Argument type mismatch in 'take'");
}

test "satisfiesHeldMembers: a generic target keeps the member of its instance" {
	const source = "type Box<T> = { v: T | null; w: string | number };\n" +
		"const box = { v: 2, w: 5 } satisfies Box<number>;\n" +
		"console.log(box.v + 1, box.w * 2);";
	assert strictErrorCount(source) == 0;
	assert hasError("type Box<T> = { v: T | null; w: string | number };\nfunction take(b: Box<number>): void {}\nconst box = { v: 2, w: 5 } satisfies Box<number>;\ntake(box);", "Argument type mismatch in 'take'");
}

test "satisfiesHeldMembers: `as const` keeps the member of a union field" {
	const source = ITEM + "function show(x: Readonly<Item>): string { return \"\" + x.id; }\n" +
		"const it = { id: 7, label: \"x\" } as const satisfies Item;\n" +
		"const n: number = it.id * 2;\n" +
		"console.log(n, it.label.toUpperCase(), show(it));";
	assert strictErrorCount(source) == 0;
}

test "satisfiesHeldMembers: `as const` on a union field stays read-only: a write is refused and the value never converts back to Item" {
	assert hasError(ITEM + "const it = { id: 7, label: \"x\" } as const satisfies Item;\nit.id = 8;", NO_WRITE_THROUGH);
	assert hasError(ITEM + "function take(x: Item): void {}\nconst it = { id: 7, label: \"x\" } as const satisfies Item;\ntake(it);", NEVER_CONVERTS_BACK);
}

test "satisfiesHeldMembers: a destructuring binding takes the member its field holds, named, renamed, defaulted or beside a literal member" {
	const source = ITEM_VALUE +
		"const { id, label } = it;\n" +
		"const { id: n, label: l = \"d\" } = it;\n" +
		"const shape = { kind: \"circle\", id: 3 } satisfies { kind: \"circle\" | \"square\"; id: string | number };\n" +
		"const { kind, id: sid } = shape;\n" +
		"const k: \"circle\" = kind;\n" +
		"console.log(id * 2, label.length, n + 1, l.length, k, sid * 2);";
	assert strictErrorCount(source) == 0;
	assert hasError(ITEM_VALUE + "let { id } = it;\nid = \"s\";", "'string' is not assignable to type 'number'");
}

test "satisfiesHeldMembers: a destructuring binding of a plain wide value keeps the wide member" {
	assert strictErrorCount(ITEM + "const wide: Item = { id: 7, label: \"x\" };\nconst { id } = wide;\nconst s: string | number = id;") == 0;
	assert hasError(ITEM + "const wide: Item = { id: 7, label: \"x\" };\nconst { id } = wide;\nconsole.log(id * 2);", "cannot be applied");
}

test "satisfiesHeldMembers: an argument message shows each field at the member it holds" {
	assert hasError(ITEM_VALUE + "function take(x: number): void {}\ntake(it);", "got { id: number; label: string; }");
}

test "satisfiesHeldMembers: a property message on the kept value shows each field at the member it holds" {
	assert hasError(ITEM_VALUE + "console.log(it.missing);", "does not exist on type '{ id: number; label: string; }'");
}

test "satisfiesHeldMembers: a property message on a plain wide value shows the declared members" {
	assert hasError(ITEM + "const wide: Item = { id: 7, label: \"x\" };\nconsole.log(wide.missing);", "does not exist on type '{ id: number | string; label: string | null; }'");
}

const NESTED = "type Inner = { kind: \"a\" | \"b\"; n: number };\ntype Alt = { w: number };\n";

test "satisfiesHeldMembers: a nested literal under a nullable or union field reads as the stored member, its own narrowing is not kept there" {
	const source = NESTED +
		"type Outer = { next: Inner | null };\ntype Outer2 = { next: Inner | Alt };\n" +
		"const o = { next: { kind: \"a\", n: 1 } } satisfies Outer;\n" +
		"const o2 = { next: { kind: \"a\", n: 2 } } satisfies Outer2;\n" +
		"const i: Inner = o.next;\nconst i2: Inner = o2.next;\n" +
		"o.next = { kind: \"b\", n: 3 };\n" +
		"console.log(i.n, o.next.n, i2.n, o2.next.kind);";
	assert strictErrorCount(source) == 0;
	assert hasError(NESTED + "type Outer = { next: Inner | null };\nconst o = { next: { kind: \"a\", n: 1 } } satisfies Outer;\nconst k: \"a\" = o.next.kind;", "is not assignable to type '\"a\"'");
	assert hasError(NESTED + "type Outer = { next: Inner | null };\nconst o = { next: { kind: \"a\", n: 1 } } satisfies Outer;\no.next = null;", "'null' is not assignable to type '{ kind: \"a\" | \"b\"; n: number; }'");
	assert hasError(NESTED + "type Outer = { next: Inner | null };\nfunction take(x: Outer): void {}\nconst o = { next: { kind: \"a\", n: 1 } } satisfies Outer;\ntake(o);", WRITE_BACK);
}

test "satisfiesHeldMembers: the write-back hint names the member of the union target the value matched" {
	const hint = "field 'n' is number here but number | string in the target, and " + WRITE_BACK + ": " + READONLY_PARAM;
	const variants = "type A = { kind: \"a\"; n: number | string };\ntype B = { kind: \"b\"; s: string };\n";
	assert hasError(variants + "function take(x: A | B): void {}\nconst a = { kind: \"a\", n: 3 } satisfies A | B;\ntake(a);", hint);
	assert hasError(variants + "function take(x: B | A): void {}\nconst a = { kind: \"a\", n: 3 } satisfies A | B;\ntake(a);", hint);
	assert !hasError(variants + "function take(x: Readonly<A | B>): void {}\nconst a = { kind: \"a\", n: 3 } satisfies A | B;\ntake(a);", "write it back");
}

test "satisfiesHeldMembers: the write-back hint names the member of a generic target's instance" {
	assert hasError("type Box<T> = { v: T | null; w: string | number };\nfunction take(b: Box<number>): void {}\nconst box = { v: 2, w: 5 } satisfies Box<number>;\ntake(box);",
		"field 'v' is number here but number | null in the target, and " + WRITE_BACK + ": " + READONLY_PARAM + "Box<number>");
}

test "satisfiesHeldMembers: a member left wide because it was given null takes a string later" {
	const source = ITEM + "const it = { id: 7, label: null } satisfies Item;\nit.label = \"now\";\nconsole.log(it.label);";
	assert strictErrorCount(source) == 0;
}

test "satisfiesHeldMembers: an optional member the literal leaves out stays readable" {
	const source = "interface Opt { kind: \"a\" | \"b\"; size?: number }\n" +
		"const o = { kind: \"a\" } satisfies Opt;\n" +
		"const s: number | undefined = o.size;\n" +
		"console.log(s);";
	assert strictErrorCount(source) == 0;
}

test "satisfiesHeldMembers: a generic class target keeps its instance type" {
	const decl = "class Cell<T> { constructor(public v: T, public tag: \"box\" | \"bag\") {} }\n";
	const source = decl +
		"const c = new Cell(1.5, \"box\") satisfies Cell<number>;\n" +
		"const same: Cell<number> = c;\n" +
		"console.log(c.v + 1, same.tag);";
	assert strictErrorCount(source) == 0;
	const widened = decl +
		"const d = { v: 1.5, tag: \"bag\" } satisfies Cell<number>;\n" +
		"const g: \"bag\" = d.tag;";
	assert hasError(widened, "is not assignable to type '\"bag\"'");
}

test "satisfiesHeldMembers: an object rest of the value is typed at the stored members of the fields it copies" {
	const head = ITEM_VALUE + "const { id, ...rest } = it;\n";
	assert strictErrorCount(head + "const l: string | null = rest.label;\nconsole.log(id * 2, l);") == 0;
	assert hasError(head + "const l: string = rest.label;", "is not assignable to type 'string'");
}

test "satisfiesHeldMembers: a message shows the value at the members it holds and names the stored field a layout refusal is about" {
	const head = ITEM_VALUE;
	const layout = head + "const n: { id: number; label: string } = it;";
	assert hasError(layout, "Type '{ id: number; label: string; }' is not assignable to type '{ id: number; label: string; }'");
	assert hasError(layout, "the field 'id' is stored as 'number | string', so the value is not laid out as the target: build the target from its fields, '{ id: value.id, label: value.label }'");
	assert strictErrorCount(head + "const n: { id: number; label: string } = { id: it.id, label: it.label };") == 0;
}

test "satisfiesHeldMembers: an out parameter wider than the held member names the held member as what the variable is" {
	const source = "type T = { v: string | number };\nconst it = { v: 7 } satisfies T;\nfunction setW(out x: string | number): void { x = \"s\"; }\nsetW(it.v);";
	assert hasError(source, "the variable must be number | string, not number — declare it");
}
