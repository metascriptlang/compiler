// `{…} satisfies Record<string, V>` or `Map<string, V>` is checked key by key and stays an object with its own keys;
// a target of any other shape is still the Map.
import { hasError, strictErrorCount } from "./helpers";

const ROUTES = "const routes = { home: \"/\", about: \"/about\" }";

test "satisfiesRecordTarget: a literal against Record<string, V> keeps its own keys" {
	const source = ROUTES + " satisfies Record<string, string>;\n" +
		"const n: number = routes.about.length;\n" +
		"console.log(routes.home, n);";
	assert strictErrorCount(source) == 0;
}

test "satisfiesRecordTarget: as const against Record<string, V> keeps each literal and refuses the write" {
	const source = ROUTES + " as const satisfies Record<string, string>;\n" +
		"const k: \"/\" = routes.home;\n" +
		"console.log(k);";
	assert strictErrorCount(source) == 0;
	assert hasError(ROUTES + " as const satisfies Record<string, string>;\nroutes.home = \"x\";", "read-only view");
}

test "satisfiesRecordTarget: a value that is no V is one error at that value" {
	assert strictErrorCount("const r = { home: 1 } satisfies Record<string, string>;") == 1;
	assert strictErrorCount("const r = { home: \"/\", about: 1 } satisfies Record<string, string>;") == 1;
	assert hasError("const r = { home: \"/\", about: 1 } satisfies Record<string, string>;", "'int32' is not assignable to type 'string'");
}

test "satisfiesRecordTarget: each value takes V as its context" {
	const source = "const ops = { inc: (e) => e.x + 1 } satisfies Record<string, (e: { x: number }) => number>;\n" +
		"const pick = { a: \"x\" } satisfies Record<string, \"x\" | \"y\">;\n" +
		"const p: \"x\" = pick.a;\n" +
		"console.log(ops.inc({ x: 2 }), p);";
	assert strictErrorCount(source) == 0;
}

test "satisfiesRecordTarget: the kept object is no Map where a Record<string, V> is asked for" {
	const take = "function take(m: Record<string, string>): number { return m.size; }\n";
	assert hasError(take + ROUTES + " satisfies Record<string, string>;\ntake(routes);", "is not a Map<string, string>");
}

test "satisfiesRecordTarget: a fresh literal meets a Record slot as the Map" {
	const take = "function take(m: Record<string, string>): number { return m.size; }\n";
	const slot = take + "const m: Record<string, string> = { a: \"x\" } satisfies Record<string, string>;\n" +
		"console.log(m.size, take({ a: \"y\" } satisfies Record<string, string>));";
	assert strictErrorCount(slot) == 0;
}

test "satisfiesRecordTarget: an alias of the Record, or the map type written out, keeps the literal's keys too" {
	const source = "type Routes = Record<string, string>;\n" +
		"const viaAlias = { home: \"/\" } satisfies Routes;\n" +
		"const viaMap = { home: \"/\" } satisfies Map<string, string>;\n" +
		"console.log(viaAlias.home, viaMap.home.length);";
	assert strictErrorCount(source) == 0;
}

test "satisfiesRecordTarget: a Map operand against a Record or Map target is the Map" {
	const source = "const m1 = new Map<string, string>() satisfies Record<string, string>;\n" +
		"const m2 = new Map<string, string>() satisfies Map<string, string>;\n" +
		"console.log(m1.size, m2.size);";
	assert strictErrorCount(source) == 0;
}

test "satisfiesRecordTarget: a spread literal and the empty literal against a Record target are the Map" {
	const source = "const base = { a: \"x\" };\n" +
		"const m3 = { ...base, c: \"z\" } satisfies Record<string, string>;\n" +
		"const m4 = {} satisfies Record<string, string>;\n" +
		"console.log(m3.size, m4.size);";
	assert strictErrorCount(source) == 0;
}

test "satisfiesRecordTarget: a number-keyed Map and a literal-union-keyed literal against a Record target are accepted" {
	const source = "const m5 = new Map<number, string>() satisfies Record<number, string>;\n" +
		"type Colors = \"red\" | \"green\";\n" +
		"const m6 = { red: \"r\", green: \"g\" } satisfies Record<Colors, string>;\n" +
		"console.log(m5.size, m6.red);";
	assert strictErrorCount(source) == 0;
}
