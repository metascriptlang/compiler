import {
	BoundaryKind,
	msTypeOf,
	scalarFacts,
	signatureLetter,
	unwiredKind,
} from "./boundaryKinds";
import {
	BoundaryCallback,
	BoundaryEnum,
	BoundaryErrorClass,
	BoundaryFunction,
	BoundaryLeaf,
	BoundaryMember,
	BoundaryMode,
	HeldAccess,
	HeldMember,
	BoundaryParam,
	MemberAccess,
	awaitedTakeOf,
	closureFunctionOf,
	closureHasEnum,
	closureKeyOf,
	closureKept,
	keptSymbolOf,
	fieldInWasmMemory,
	leafLetters,
	leafLiteral,
	wireClosureOf,
	isRows,
	rowColumns,
	rowLettersOf,
	RowRole,
	waitKeyOf,
	holdsJsObject,
	crossesJsObject,
	structResultInSlots,
	writesBack,
	wholeTypedHeap,
} from "./manifest";

const REGISTRY = "Module['msb']";

export const JS_CALLS_MODULE = "msbJsCalls";

export const JS_OBJECT_CLASS = "MsbObj";

export const GLUE_NAMES = ["Handle", "Map", "Error", "Promise", "Array", "Set", "Slot", JS_OBJECT_CLASS];

export function viewClassOf(name: string): string {
	return name;
}

function viewOfName(name: string): string {
	return `msbObjOf_${name}`;
}

export interface ObjectView {
	name: string;
	parent: string | null;
}

export function jsCallName(index: int32): string {
	return `msbJs${index}`;
}

export interface WasmEntry {
	source: string;
	jsCalls: string;
	exportedFunctions: string[];
	jsLibrary: string;
	runtimeMethods: string[];
}

function valueTypeOf(kind: BoundaryKind): string {
	if (kind == BoundaryKind.Void) unwiredKind(kind, "value type");
	return msTypeOf(kind);
}

interface WireTypes {
	msType: string;
	cType: string;
}

function wireTypes(letter: string): WireTypes {
	return match (letter) {
		"i" => ({ msType: "int32", cType: "int32_t" }),
		"j" => ({ msType: "int64", cType: "int64_t" }),
		"f" => ({ msType: "float32", cType: "float" }),
		"d" => ({ msType: "float64", cType: "double" }),
		"v" => ({ msType: "void", cType: "void" }),
		_ => {
			throw new Error("internal: unknown callback signature letter " + letter);
		},
	};
}

function msValueToWire(kind: BoundaryKind, expr: string): string {
	return match (kind) {
		BoundaryKind.Bool => `(${expr} ? 1 : 0)`,
		BoundaryKind.U32 => `msbWireU32(${expr})`,
		BoundaryKind.U64 => `msbWireU64(${expr})`,
		_ => {
			const own = valueTypeOf(kind);
			const wire = wireTypes(signatureLetter(kind)).msType;
			own == wire ? expr : `(${expr} as ${wire})`
		},
	};
}

function wireToMsValue(kind: BoundaryKind, expr: string): string {
	return match (kind) {
		BoundaryKind.Bool => `(${expr} != 0)`,
		BoundaryKind.U32 => `msbUnwireU32(${expr})`,
		BoundaryKind.U64 => `msbUnwireU64(${expr})`,
		_ => {
			const own = valueTypeOf(kind);
			const wire = wireTypes(signatureLetter(kind)).msType;
			own == wire ? expr : `(${expr} as ${own})`
		},
	};
}

function wireNames(i: int32, letter: string): string[] {
	if (letter == "s" || letter == "p") return [`a${i}p`, `a${i}l`];
	return [`a${i}`];
}

function importLines(
	name: string,
	letters: string,
	result: string,
	withId: boolean,
): string[] {
	const cParams: string[] = withId ? ["int32_t id"] : [];
	const msParams: string[] = withId ? ["id: int32"] : [];
	for (let i = 0; i < letters.length; i += 1) {
		const l = letters.slice(i, i + 1);
		const names = wireNames(i, l);
		if (names.length == 2) {
			cParams.push(`uint32_t ${names[0]}, int32_t ${names[1]}`);
			msParams.push(`${names[0]}: uint32, ${names[1]}: int32`);
			continue;
		}
		cParams.push(`${wireTypes(l).cType} ${names[0]}`);
		msParams.push(`${names[0]}: ${wireTypes(l).msType}`);
	}
	const attr = '__attribute__((import_module(\\"env\\"), '
		+ `import_name(\\"${name}\\")))`;
	const cParamList = cParams.length == 0 ? "void" : cParams.join(", ");
	const cResult = wireTypes(result).cType;
	const msResult = wireTypes(result).msType;
	return [
		`@emit("${attr} ${cResult} ${name}(${cParamList});");`,
		`extern function ${name}(${msParams.join(", ")}): ${msResult} `
			+ `from "${name}";`,
	];
}

function callbackLines(cb: BoundaryCallback): string[] {
	if (cb.result == BoundaryKind.Span) unwiredKind(cb.result, "callback result letter");
	const name = "msb_cb_" + cb.signature;
	const letters = cb.signature.slice(2);
	const result = cb.result == BoundaryKind.String ? "i" : cb.signature.slice(0, 1);
	return importLines(name, letters, result, true);
}

function callbackImportJs(signature: string): string {
	const letters = signature.slice(2);
	const wire: string[] = [];
	for (let i = 0; i < letters.length; i += 1) {
		for (const n of wireNames(i, letters.slice(i, i + 1))) wire.push(n);
	}
	const call = `${REGISTRY}.cb(id)(${wire.join(", ")})`;
	const zero = signature.slice(0, 1) == "j" ? "0n" : "0";
	const fail = `catch (e) { return ${REGISTRY}.fail(e, ${zero}); }`;
	const list = ["id", ...wire].join(", ");
	return `\tmsb_cb_${signature}: (${list}) => { try { return ${call}; } ${fail} },`;
}

function zeroOf(kind: BoundaryKind): string {
	return kind == BoundaryKind.Bool ? "false" : "0";
}

function enumAliasOf(prefix: string, e: BoundaryEnum | null): string {
	return e == null ? "" : prefix + e.name;
}

function enumZeroOf(prefix: string, e: BoundaryEnum | null): string {
	return e == null ? "" : `(${e.low} as ${prefix}${e.name})`;
}

function orMaybe(flag: string, value: string): string {
	return `(${flag} != 0 ? ${value} : null)`;
}

function vecFromLines(kind: BoundaryKind): string[] {
	const t = valueTypeOf(kind);
	return [
		"extern function msbAdoptVec("
			+ `out v: Vec<${t}>, block: uint64, length: int64): void;`,
		`function msbVecFrom_${t}(block: uint32, len: int32): Vec<${t}> {`,
		`\tlet out: Vec<${t}>;`,
		"\tmsbAdoptVec(out out, block as uint64, len as int64);",
		"\treturn out;",
		"}",
	];
}

function typedResultLines(classes: string[]): string[] {
	const lines = [
		'@emit("#define msbSameClass(a, b) (msHeader(a)->type == msHeader(b)->type)");',
		"extern function msbSameClass(a: Ptr<void>, b: Ptr<void>): boolean;",
		"function msbBufferHeld(b: ArrayBuffer): int64 {",
		"\treturn msHeldCount(b as Ptr<void>);",
		"}",
	];
	for (const c of classes) {
		const copy = `return ${c}.from(x), a copy nothing else holds`;
		const helper = [
			`const msbClass${c} = new ${c}(0);`,
			`function msbTyped${c}(r: ${c}, f: string): void {`,
			"\tif (msHeldCount(r as Ptr<void>) != 0) {",
			`\t\tthrow new Error(f + ": the ${c} it returns is still held on the `
				+ "wasm side, so the copy JS receives would stop seeing its writes: "
				+ `${copy}");`,
			"\t}",
			`\tif (!msbSameClass(r as Ptr<void>, msbClass${c} as Ptr<void>)) {`,
			`\t\tthrow new Error(f + ": it returns an instance of a class that `
				+ `extends ${c}, which has no JS/wasm boundary form: ${copy}");`,
			"\t}",
			"\tif (r.store == null) {",
			"\t\tconst own = (r.own as Span<uint8>) as Ptr<void> as uint64 as int32;",
			"\t\tmsb_rt(own, r.own.length as int32, 0, r.length as int32);",
			"\t\treturn;",
			"\t}",
			"\tif (msbBufferHeld(r.store!) != 0) {",
			`\t\tthrow new Error(f + ": the ${c} it returns views an ArrayBuffer that `
				+ "another view or object still holds, so the copy JS receives would "
				+ `stop sharing it: ${copy}");`,
			"\t}",
			"\tconst bytes = (r.store!.bytes as Span<uint8>) as Ptr<void> as uint64 as int32;",
			"\tmsb_rt(bytes, r.store!.bytes.length as int32, r.byteOffset as int32, r.length as int32);",
			"}",
		];
		for (const l of helper) lines.push(l);
	}
	return lines;
}

const ADOPT_VEC_MACRO = '@emit("#define msbAdoptVec(v, b, l) ((v)->len = (l), '
	+ '(v)->p = (l) > 0 ? (void*)(uintptr_t)(b) : NULL)");';

const OWNED_STRING_MACRO = '@emit("#define msbStrOwned(b) msStringAdoptMalloced((uint32_t)(b), '
	+ '(b) ? ((msStrPayload*)(uintptr_t)(uint32_t)(b))->cap : 0)");';

const RESULT_SOME_LINES = [
	'@emit("static int32_t msbCbSome;");',
	'@emit("#define msbSomeAt() ((int32_t)(uintptr_t)&msbCbSome)");',
	'@emit("#define msbSome() (msbCbSome)");',
	"extern function msbSomeAt(): int32;",
	"extern function msbSome(): int32;",
];

function vecTake(element: BoundaryKind): string {
	const t = valueTypeOf(element);
	const base = `(r as Span<${t}>) as Ptr<void> as uint64 as int32`;
	return `msb_rv(${base}, r.length as int32);`;
}

function rowAt(leaf: BoundaryLeaf, base: string): string {
	return leaf.path.length == 0 ? base : `${base}.${leaf.path.join(".")}`;
}

function rowsIn(
	p: BoundaryParam,
	i: int32,
	prefix: string,
	sigs: string[],
): string[] {
	const columns = rowColumns(p.leaves);
	const lines: string[] = [];
	const type = p.element == BoundaryKind.String ? "string" : prefix + p.structName!;
	const col = (k: int32): string => `${p.name}_c${k}`;
	for (let k = 0; k < columns.length; k += 1) {
		sigs.push(`${p.name}_${k}Ptr: uint32, ${p.name}_${k}Len: int32`);
	}
	lines.push(`let msbRows${i}: Vec<${type}> = [];`);
	lines.push("{");
	for (let k = 0; k < columns.length; k += 1) {
		const from = `msbVecFrom_${valueTypeOf(columns[k].kind)}`;
		lines.push(`\tconst ${col(k)} = ${from}(${p.name}_${k}Ptr, ${p.name}_${k}Len);`);
	}
	const values: string[] = [];
	let at = 0;
	for (const leaf of p.leaves) {
		const flag = leaf.nullable ? `${col(at++)}[msbAt]` : "";
		let value = "";
		if (leaf.kind == BoundaryKind.String) {
			value = `msbStrAdopt(${col(at)}[msbAt], ${col(at + 1)}[msbAt])`;
			at += 2;
		} else {
			const alias = enumAliasOf(prefix, leaf.enumOf);
			value = alias == "" ? `${col(at)}[msbAt]` : `(${col(at)}[msbAt] as ${alias})`;
			at += 1;
		}
		values.push(flag == "" ? value : orMaybe(flag, value));
	}
	const row = p.element == BoundaryKind.String ? values[0] : leafLiteral(p.leaves, values, 0);
	lines.push(`\tfor (let msbAt = 0; msbAt < ${col(0)}.length; msbAt += 1) {`);
	lines.push(`\t\tmsbRows${i}.push(${row});`);
	lines.push("\t}");
	lines.push("}");
	return lines;
}

function rowsOut(f: BoundaryFunction, prefix: string): string {
	const columns = rowColumns(f.resultLeaves);
	const parts: string[] = [];
	for (let k = 0; k < columns.length; k += 1) {
		parts.push(`let msbC${k}: Vec<${valueTypeOf(columns[k].kind)}> = [];`);
	}
	const pushes: string[] = [];
	let at = 0;
	for (const leaf of f.resultLeaves) {
		const value = rowAt(leaf, "r[msbAt]");
		const zero = enumZeroOf(prefix, leaf.enumOf);
		if (leaf.nullable) {
			pushes.push(`msbC${at++}.push(((${value} != null ? 1 : 0) as uint8));`);
		}
		if (leaf.kind == BoundaryKind.String) {
			const held = leaf.nullable ? "OrZero" : "";
			pushes.push(`msbC${at}.push(msbStrPtr${held}(${value}));`);
			pushes.push(`msbC${at + 1}.push(msbStrBytes${held}(${value}));`);
			at += 2;
		} else {
			const type = valueTypeOf(leaf.kind);
			const held = leaf.nullable ? `(${value} ?? ${zero == "" ? zeroOf(leaf.kind) : zero})` : value;
			const stored = zero == "" ? held : `(${held} as ${type})`;
			pushes.push(`msbC${at}.push(${stored});`);
			at += 1;
		}
	}
	parts.push(`for (let msbAt = 0; msbAt < r.length; msbAt += 1) { ${pushes.join(" ")} }`);
	const args: string[] = [];
	for (let c = 0; c < columns.length; c += 1) {
		const t = valueTypeOf(columns[c].kind);
		args.push(`(msbC${c} as Span<${t}>) as Ptr<void> as uint64 as uint32`);
		args.push(`msbC${c}.length as int32`);
	}
	parts.push(`msb_rs_${rowLettersOf(f.resultLeaves)}(${args.join(", ")});`);
	return parts.join(" ");
}

function settledTypeOf(cb: BoundaryCallback): string {
	const type = cb.resultObject != null
		? viewClassOf(cb.resultObject!)
		: cb.result == BoundaryKind.String ? "string" : msTypeOf(cb.result);
	return cb.resultNullable == true ? `${type} | null` : type;
}

interface ViewMember {
	held: HeldMember;
	index: int32;
	parts: ClosureParts;
}

function viewParentOf(views: ObjectView[], v: ObjectView): ObjectView | null {
	if (v.parent == null) return null;
	for (const p of views) if (p.name == v.parent) return p;
	return null;
}

function viewsBelow(views: ObjectView[], name: string): string[] {
	const below: string[] = [];
	for (const v of views) {
		let up = viewParentOf(views, v);
		for (let depth = 0; up != null && depth < 64; depth += 1) {
			if (up!.name == name) {
				below.push(v.name);
				break;
			}
			up = viewParentOf(views, up!);
		}
	}
	return below;
}

function viewOrder(views: ObjectView[]): ObjectView[] {
	const ordered: ObjectView[] = [];
	const place = (v: ObjectView, depth: int32): void => {
		if (ordered.includes(v) || depth > 64) return;
		const parent = viewParentOf(views, v);
		if (parent != null) place(parent!, depth + 1);
		ordered.push(v);
	};
	for (const v of views) place(v, 0);
	return ordered;
}

function viewMemberLines(m: ViewMember): string[] {
	const name = m.held.name;
	const params = m.parts.params;
	const rest = params.slice(1).join(", ");
	const forwarded = ["this"];
	for (let i = 1; i < params.length; i += 1) forwarded.push(`a${i}`);
	const call = `${jsCallName(m.index)}(${forwarded.join(", ")})`;
	const names: string[] = [];
	for (let i = 0; i < params.length; i += 1) names.push(`a${i}`);
	return match (m.held.access) {
		HeldAccess.Call => [`\t${name}(${rest}): ${m.parts.result} { return ${call}; }`],
		HeldAccess.Get => [`\tget ${name}(): ${m.parts.result} { return ${call}; }`],
		HeldAccess.Set => [`\tset ${name}(${rest}): void { ${call}; }`],
		HeldAccess.Static => [`\tstatic ${name}(${params.join(", ")}): ${m.parts.result} { return ${jsCallName(m.index)}(${names.join(", ")}); }`],
		_ => [],
	};
}

function viewConstructorLines(views: ObjectView[], v: ObjectView, made: ViewMember | null): string[] {
	if (made == null) return [];
	const types = made!.parts.types;
	const params: string[] = [];
	const args: string[] = [];
	for (let i = 0; i < types.length; i += 1) {
		params.push(`a${i}: ${types[i]} | null = null`);
		args.push(`a${i} as ${types[i]}`);
	}
	let own = "!msbAdopting";
	for (const below of viewsBelow(views, v.name)) own += ` && !(this instanceof ${viewClassOf(below)})`;
	return [
		`\tconstructor(${params.join(", ")}) {`,
		"\t\tsuper();",
		`\t\tif (${own}) {`,
		`\t\t\tthis.msbId = ${jsCallName(made!.index)}(${args.join(", ")});`,
		"\t\t\tmsbObjLive.set(this.msbId, Handle.borrow(this));",
		"\t\t}",
		"\t}",
	];
}

function jsObjectLines(views: ObjectView[], members: ViewMember[], kindIndex: int32, ffiImport: string): string[] {
	const lines = [
		ffiImport,
		...importLines("msb_obj_free", "i", "v", false),
		"let msbAdopting = false;",
		`export class ${JS_OBJECT_CLASS} { msbId: int32 = 0; }`,
		`const msbObjLive = new Map<int32, Handle<${JS_OBJECT_CLASS}>>();`,
		`function onDestroy(this o: ${JS_OBJECT_CLASS}): void {`,
		"	msbObjLive.delete(o.msbId);",
		"	msb_obj_free(o.msbId);",
		"}",
		`function msbObjNew(code: int32): ${JS_OBJECT_CLASS} {`,
	];
	for (let i = 0; i < views.length; i += 1) {
		lines.push(`	if (code == ${i + 1}) return new ${viewClassOf(views[i].name)}();`);
	}
	lines.push(`	return new ${JS_OBJECT_CLASS}();`);
	lines.push("}");
	lines.push(`function msbObjAdopt(id: int32, code: int32): ${JS_OBJECT_CLASS} {`);
	lines.push("	msbAdopting = true;");
	lines.push("	const o = msbObjNew(code);");
	lines.push("	msbAdopting = false;");
	lines.push("	o.msbId = id;");
	lines.push("	msbObjLive.set(id, Handle.borrow(o));");
	lines.push("	return o;");
	lines.push("}");
	if (kindIndex >= 0) {
		lines.push("function msbKind(id: int32, fallback: int32): int32 {");
		lines.push(`	const k = msb_cb_i_i(${kindIndex}, id);`);
		lines.push("	msbCheck();");
		lines.push("	return k != 0 ? k : fallback;");
		lines.push("}");
	}
	for (const v of viewOrder(views)) {
		const cls = viewClassOf(v.name);
		const parent = viewParentOf(views, v);
		const mine = members.filter((m) => m.held.cls == v.name);
		const made = mine.find((m) => m.held.access == HeldAccess.New);
		lines.push(`export class ${cls} extends ${parent == null ? JS_OBJECT_CLASS : viewClassOf(parent!.name)} {`);
		for (const l of viewConstructorLines(views, v, made)) lines.push(l);
		for (const m of mine) for (const l of viewMemberLines(m)) lines.push(l);
		lines.push("}");
		lines.push(`function onDestroy(this o: ${cls}): void {}`);
		const code = views.indexOf(v) + 1;
		const kind = kindIndex >= 0 ? `msbKind(id, ${code})` : `${code}`;
		lines.push(`export function ${viewOfName(v.name)}(id: int32): ${cls} {`);
		lines.push("	const live = msbObjLive.get(id);");
		lines.push(`	const o = live != null ? live.value() : msbObjAdopt(id, ${kind});`);
		lines.push(`	if (!(o instanceof ${cls})) throw new Error("a JS object crossed as '${v.name}' was already held as another class");`);
		lines.push(`	return o as ${cls};`);
		lines.push("}");
	}
	return lines;
}

function waitKeysOf(calls: BoundaryCallback[]): string[] {
	const keys: string[] = [];
	for (const cb of calls) {
		if (cb.resultAwaited == true && !keys.includes(waitKeyOf(cb))) keys.push(waitKeyOf(cb));
	}
	return keys;
}

function waitLines(calls: BoundaryCallback[]): string[] {
	const keys = waitKeysOf(calls);
	if (keys.length == 0) return [];
	const lines = [
		"let msbWaitSeq: int32 = 0;",
		"export function msbWaitNext(): int32 {",
		"\tmsbWaitSeq += 1;",
		"\treturn msbWaitSeq;",
		"}",
	];
	for (const key of keys) {
		const cb = calls.find((c) => c.resultAwaited == true && waitKeyOf(c) == key)!;
		const type = settledTypeOf(cb);
		const sigs = ["id: int32"];
		const isVoid = cb.result == BoundaryKind.Void;
		const wired = isVoid ? "" : wireArgsIn(sigs, "v", cb.result, cb.resultNullable == true, "", null);
		const value = cb.resultObject == null
			? wired
			: cb.resultNullable == true ? orMaybe("vSome", `${viewOfName(cb.resultObject!)}(v)`) : `${viewOfName(cb.resultObject!)}(v)`;
		const forget = [`\tmsbWait_${key}.delete(id);`, `\tmsbLost_${key}.delete(id);`];
		const waiter = [
			`const msbWait_${key} = new Map<int32, (${isVoid ? "" : `value: ${type}`}) => void>();`,
			`const msbLost_${key} = new Map<int32, (reason: string | Error) => void>();`,
			`export function msbWaited_${key}(id: int32): Promise<${type}> {`,
			`\treturn new Promise<${type}>((resolve, reject) => {`,
			`\t\tmsbWait_${key}.set(id, resolve);`,
			`\t\tmsbLost_${key}.set(id, reject);`,
			"\t});",
			"}",
			`@exportName("msb_got_${key}")`,
			`export function msb_got_${key}(${sigs.join(", ")}): void {`,
			`\tconst resolve = msbWait_${key}.get(id)!;`,
			...forget,
			`\tresolve(${value});`,
			"}",
			`@exportName("msb_lost_${key}")`,
			`export function msb_lost_${key}(id: int32): void {`,
			`\tconst reject = msbLost_${key}.get(id)!;`,
			...forget,
			"\treject(msbRebuilt());",
			"}",
		];
		for (const l of waiter) lines.push(l);
	}
	return lines;
}

function returnsNullable(callbacks: BoundaryCallback[]): boolean {
	return callbacks.some((cb) => cb.resultNullable == true);
}

interface ClosureParts {
	sig: string;
	params: string[];
	types: string[];
	result: string;
	body: string;
}

function closureOf(cb: BoundaryCallback, idName: string, prefix: string): string {
	const c = closurePartsOf(cb, idName, prefix);
	return `(${c.sig}): ${c.result} => { ${c.body} }`;
}

function closurePartsOf(cb: BoundaryCallback, idName: string, prefix: string, rawObject: boolean = false): ClosureParts {
	const params = cb.params;
	const nullable = cb.resultNullable == true;
	const awaited = cb.resultAwaited == true;
	const paramTexts: string[] = [];
	const typeTexts: string[] = [];
	let args = awaited ? `${idName}, w` : nullable ? `${idName}, msbSomeAt()` : idName;
	let ends = "";
	for (let i = 0; i < params.length; i += 1) {
		const nullable = cb.nullables[i];
		const typed = (type: string): void => {
			typeTexts.push(type);
			paramTexts.push(`a${i}: ${type}`);
		};
		const lent = cb.closures == null ? null : cb.closures![i];
		if (lent != null && closureKept(cb, i)) {
			typed(`JsFunction<${closureTypeOf(lent!, prefix)}>`);
			args += `, msbWireU32(Handle.borrow(a${i}).ptr as uint64 as uint32)`;
			continue;
		}
		if (lent != null) {
			const key = closureKeyOf(lent!);
			typed(closureTypeOf(lent!, prefix));
			args += `, msbLend_${key}(${lentOf(lent!, `a${i}`, prefix)})`;
			ends += `msbUnlend_${key}(); `;
			continue;
		}
		if (params[i] == BoundaryKind.String) {
			typed(`string${nullable ? " | null" : ""}`);
			args += ", " + wireArgsOut(BoundaryKind.String, nullable, `a${i}`, "");
			continue;
		}
		if (cb.objects != null && cb.objects![i] != null) {
			typed(`${viewClassOf(cb.objects![i]!)}${nullable ? " | null" : ""}`);
			args += nullable
				? `, (a${i} != null ? 1 : 0), (a${i} != null ? a${i}.msbId : 0)`
				: `, a${i}.msbId`;
			continue;
		}
		if (params[i] == BoundaryKind.Span) {
			const t = valueTypeOf(cb.elements[i]);
			const shared = cb.modes[i] == BoundaryMode.Shared;
			const ptr = shared ? `Ptr<${t}>` : `Readonly<Ptr<${t}>>`;
			typed(shared ? `Span<${t}>` : `Readonly<Span<${t}>>`);
			const base = `a${i} as ${ptr} as uint64 as uint32`;
			args += `, (a${i}.length == 0 ? 0 : ${base}), a${i}.length as int32`;
			continue;
		}
		const alias = enumAliasOf(prefix, cb.enums[i]);
		const type = alias != "" ? alias : valueTypeOf(params[i]);
		typed(`${type}${nullable ? " | null" : ""}`);
		const zero = enumZeroOf(prefix, cb.enums[i]);
		args += ", " + wireArgsOut(params[i], nullable, `a${i}`, zero);
	}
	const sig = paramTexts.join(", ");
	const call = `msb_cb_${cb.signature}(${args})`;
	if (awaited) {
		const waited = `msbWaited_${waitKeyOf(cb)}(w)`;
		const alias = enumAliasOf(prefix, cb.resultEnum);
		const settled = alias == "" ? settledTypeOf(cb) : nullable ? `${alias} | null` : alias;
		const value = alias == "" ? waited : `${awaitedEnumName(alias, nullable)}(${waited})`;
		return { sig, params: paramTexts, types: typeTexts, result: `Promise<${settled}>`, body: `const w = msbWaitNext(); ${call}; msbCheck(); return ${value};` };
	}
	if (cb.result == BoundaryKind.Void) {
		return { sig, params: paramTexts, types: typeTexts, result: "void", body: `${call}; ${ends}msbCheck();` };
	}
	if (rawObject) {
		return { sig, params: paramTexts, types: typeTexts, result: "int32", body: `const w = ${call}; ${ends}msbCheck(); return w;` };
	}
	const isString = cb.result == BoundaryKind.String;
	const isObject = cb.resultObject != null;
	const alias = enumAliasOf(prefix, cb.resultEnum);
	const type = isObject ? viewClassOf(cb.resultObject!) : isString ? "string" : alias != "" ? alias : msTypeOf(cb.result);
	const wire = isObject ? `${viewOfName(cb.resultObject!)}(w)` : isString ? "msbStrOwned(w)" : wireToMsValue(cb.result, "w");
	const some = alias != "" ? `(${wire} as ${alias})` : wire;
	const value = nullable ? orMaybe("msbSome()", some) : some;
	const result = nullable ? `${type} | null` : type;
	return { sig, params: paramTexts, types: typeTexts, result, body: `const w = ${call}; ${ends}msbCheck(); return ${value};` };
}

function closureTypeOf(cb: BoundaryCallback, prefix: string): string {
	const c = closurePartsOf(cb, "0", prefix);
	return `(${c.params.join(", ")}) => ${c.result}`;
}

function enumArgsOf(cb: BoundaryCallback, prefix: string, name: string): string[] {
	const args: string[] = [];
	for (let i = 0; i < cb.params.length; i += 1) {
		const alias = enumAliasOf(prefix, cb.enums[i]);
		const v = `${name}${i}`;
		if (alias == "") args.push(v);
		else args.push(cb.nullables[i] ? `(${v} != null ? (${v} as ${alias}) : null)` : `(${v} as ${alias})`);
	}
	return args;
}

function lentOf(cb: BoundaryCallback, fn: string, prefix: string): string {
	if (!closureHasEnum(cb)) return fn;
	const wire = closurePartsOf(wireClosureOf(cb), "0", "");
	const names: string[] = [];
	for (let i = 0; i < cb.params.length; i += 1) names.push(`w${i}: ${wire.types[i]}`);
	const args = enumArgsOf(cb, prefix, "w");
	const call = `${fn}(${args.join(", ")})`;
	const alias = enumAliasOf(prefix, cb.resultEnum);
	if (cb.result == BoundaryKind.Void) return `(${names.join(", ")}): void => { ${call}; }`;
	if (alias == "") return `(${names.join(", ")}): ${wire.result} => { return ${call}; }`;
	const base = msTypeOf(cb.result);
	const back = cb.resultNullable == true ? `r != null ? (r as ${base}) : null` : `r as ${base}`;
	return `(${names.join(", ")}): ${wire.result} => { const r = ${call}; return ${back}; }`;
}

function keptTrampolineLines(inner: BoundaryCallback, n: int32, i: int32, prefix: string): string[] {
	const c = closurePartsOf(wireClosureOf(inner), "0", "");
	const sig = ["id: int32", ...c.params].join(", ");
	const owner = `Handle.at<JsFunction<${closureTypeOf(inner, prefix)}>>(msbUnwireU32(id) as uint64 as Ptr<void>).value().f`;
	const args = enumArgsOf(inner, prefix, "a");
	const call = `${owner}(${args.join(", ")})`;
	const alias = enumAliasOf(prefix, inner.resultEnum);
	const body = inner.result == BoundaryKind.Void
		? `${call};`
		: alias == ""
		? `return ${call};`
		: `const r = ${call}; return ${inner.resultNullable == true ? `r != null ? (r as ${msTypeOf(inner.result)}) : null` : `r as ${msTypeOf(inner.result)}`};`;
	return [`export function ${keptFunctionName(n, i)}(${sig}): ${c.result} { ${body} }`];
}

function keptFunctionName(n: int32, i: int32): string {
	return `msbFnK${n}_${i}`;
}

function closureLentLines(cb: BoundaryCallback): string[] {
	const key = closureKeyOf(cb);
	const c = closurePartsOf(wireClosureOf(cb), "0", "");
	const type = closureTypeOf(wireClosureOf(cb), "");
	const table = `msbLent_${key}`;
	const names = cb.params.map((p, i) => `a${i}`).join(", ");
	const sig = ["id: int32", ...c.params].join(", ");
	return [
		`const ${table}: (${type})[] = [];`,
		`function msbLend_${key}(f: ${type}): int32 { ${table}.push(f); return (${table}.length - 1) as int32; }`,
		`function msbUnlend_${key}(): void { ${table}.pop(); }`,
		`export function msbFn_${key}(${sig}): ${c.result} { return ${table}[id](${names}); }`,
	];
}

function closuresOf(calls: BoundaryCallback[]): BoundaryCallback[] {
	const made: BoundaryCallback[] = [];
	for (const cb of calls) {
		if (cb.closures == null) continue;
		for (let i = 0; i < cb.closures!.length; i += 1) {
			const lent = cb.closures![i];
			if (lent != null && !closureKept(cb, i as int32) && !made.some((m) => closureKeyOf(m) == closureKeyOf(lent!))) made.push(lent!);
		}
	}
	return made;
}

function keptOf(calls: BoundaryCallback[]): BoundaryFunction[] {
	const made: BoundaryFunction[] = [];
	for (let n = 0; n < calls.length; n += 1) {
		const cb = calls[n];
		if (cb.closures == null) continue;
		for (let i = 0; i < cb.closures!.length; i += 1) {
			if (!closureKept(cb, i as int32)) continue;
			made.push(closureFunctionOf(cb.closures![i]!, keptFunctionName(n as int32, i as int32), null, true, keptSymbolOf(n as int32, i as int32)));
		}
	}
	return made;
}

function trampolinesOf(calls: BoundaryCallback[]): BoundaryFunction[] {
	return closuresOf(calls).map((cb) => closureFunctionOf(cb, `msbFn_${closureKeyOf(cb)}`, null, true)).concat(keptOf(calls));
}

function wireArgsOut(
	kind: BoundaryKind,
	nullable: boolean,
	value: string,
	enumZero: string,
): string {
	const some = `(${value} != null ? 1 : 0)`;
	if (kind == BoundaryKind.String) {
		if (!nullable) return `msbStrPtr(${value}), ${value}.asBytes().length`;
		const ptr = `(${value} != null ? msbStrPtr(${value}) : 0)`;
		const len = `(${value} != null ? ${value}.asBytes().length : 0)`;
		return `${some}, ${ptr}, ${len}`;
	}
	const stored = (v: string): string => {
		return enumZero == "" ? v : `(${v} as ${valueTypeOf(kind)})`;
	};
	if (!nullable) return msValueToWire(kind, stored(value));
	const zero = enumZero == "" ? zeroOf(kind) : enumZero;
	return `${some}, ` + msValueToWire(kind, stored(`(${value} ?? ${zero})`));
}

function wireArgsIn(
	sigs: string[],
	name: string,
	kind: BoundaryKind,
	nullable: boolean,
	enumAlias: string,
	unset: BoundaryEnum | null,
): string {
	const some = `${name}Some`;
	if (nullable) sigs.push(`${some}: int32`);
	let value = name;
	if (kind == BoundaryKind.String) {
		sigs.push(`${name}Ptr: uint32, ${name}Len: int32`);
		value = `msbStrAdopt(${name}Ptr, ${name}Len)`;
	} else {
		sigs.push(`${name}: ${valueTypeOf(kind)}`);
		const stored = unset == null
			? name
			: `(${name} < ${unset.low} || ${name} > ${unset.high} ? ${unset.low} : ${name})`;
		if (enumAlias != "") value = `(${stored} as ${enumAlias})`;
	}
	return nullable ? orMaybe(some, value) : value;
}

function cellTypeOf(p: BoundaryParam, prefix: string): string {
	const t = p.kind == BoundaryKind.Struct
		? prefix + p.structName!
		: p.enumOf != null
		? prefix + p.enumOf!.name
		: p.kind == BoundaryKind.String
		? "string"
		: valueTypeOf(p.kind);
	return p.nullable ? `${t} | null` : t;
}

function leafZero(leaf: BoundaryLeaf, prefix: string): string {
	if (leaf.nullable) return "null";
	if (leaf.enumOf != null) return enumZeroOf(prefix, leaf.enumOf);
	return leaf.kind == BoundaryKind.String ? '""' : zeroOf(leaf.kind);
}

function cellLettersOf(p: BoundaryParam): string {
	const flag = p.nullable ? "i" : "";
	if (p.kind == BoundaryKind.Struct) return flag + leafLetters(p.leaves);
	return flag + signatureLetter(p.kind);
}

function cellBackOf(p: BoundaryParam, local: string, prefix: string): string {
	const take = `msb_rs_${cellLettersOf(p)}`;
	if (p.kind != BoundaryKind.Struct) {
		const zero = enumZeroOf(prefix, p.enumOf);
		return `${take}(${wireArgsOut(p.kind, p.nullable, local, zero)});`;
	}
	const source = p.nullable ? `${local}Back` : local;
	const wires: string[] = p.nullable ? [`(${local} != null ? 1 : 0)`] : [];
	for (const leaf of p.leaves) {
		const value = `${source}.${leaf.path.join(".")}`;
		const zero = enumZeroOf(prefix, leaf.enumOf);
		wires.push(wireArgsOut(leaf.kind, leaf.nullable, value, zero));
	}
	const call = `${take}(${wires.join(", ")});`;
	if (!p.nullable) return call;
	const zeros = p.leaves.map((leaf) => leafZero(leaf, prefix));
	const empty = leafLiteral(p.leaves, zeros, 0);
	const type = prefix + p.structName!;
	return `{ const ${source}: ${type} = ${local} ?? ${empty}; ${call} }`;
}

function stringHelperLines(): string[] {
	return [
		"extern function msStringNew(data: cstring, length: int64): string;",
		"extern function msStringAdoptMalloced("
			+ "block: uint64, length: int64): string;",
		"function msbStrFrom(ptr: uint32, len: int32): string {",
		"\treturn msStringNew("
			+ "ptr as uint64 as Ptr<uint8> as cstring, len as int64);",
		"}",
		"function msbStrAdopt(ptr: uint32, len: int32): string {",
		"\treturn msStringAdoptMalloced(ptr as uint64, len as int64);",
		"}",
		OWNED_STRING_MACRO,
		"extern function msbStrOwned(block: int32): string;",
		"function msbStrPtr(s: string): uint32 {",
		"\treturn (s as cstring) as Ptr<uint8> as uint64 as uint32;",
		"}",
		"function msbStrBytes(s: string): int32 {",
		"\treturn s.asBytes().length as int32;",
		"}",
		"function msbStrPtrOrZero(s: string | null): uint32 {",
		"\treturn s != null ? msbStrPtr(s) : 0;",
		"}",
		"function msbStrBytesOrZero(s: string | null): int32 {",
		"\treturn s != null ? msbStrBytes(s) : 0;",
		"}",
	];
}

const OBJECT_RESULT = "msb_rs_i";

function takenBody(f: BoundaryFunction, call: string, take: string, binding: string = "const"): string[] {
	const lines = [`${binding} r = ${call};`];
	if (f.resultNullable) {
		lines.push("if (r != null) {");
		lines.push("\t" + take);
		lines.push("}");
	} else {
		lines.push(take);
	}
	return lines;
}

function guardedExport(
	f: BoundaryFunction,
	sig: string,
	keeps: string[],
	type: string,
	called: string[],
	zero: string,
	cells: string[],
	backs: string[],
): string[] {
	const lines = [
		`@exportName("${f.exportSymbol}")`,
		`export function ${f.exportSymbol}(${sig}): ${type} {`,
	];
	for (const l of cells) lines.push("\t" + l);
	const body = backs.length == 0
		? called
		: [called[0], "msbBack = false;", ...backs, ...called.slice(1)];
	if (backs.length > 0) lines.push("\tlet msbBack = true;");
	lines.push("\ttry {");
	for (const l of keeps) lines.push("\t\t" + l);
	for (const l of body) lines.push("\t\t" + l);
	lines.push("\t} catch (e) {");
	if (backs.length > 0) {
		lines.push("\t\tif (msbBack) {");
		for (const l of backs) lines.push("\t\t\t" + l);
		lines.push("\t\t}");
	}
	lines.push("\t\tmsbThrow(e, 0);");
	if (zero != "") lines.push(`\t\treturn ${zero};`);
	lines.push("\t}");
	lines.push("}");
	return lines;
}

const VEC_BOX = "VecBox<";

function handleAliasOf(
	modules: string[],
	f: BoundaryFunction,
	name: string,
): string {
	if (name.startsWith(VEC_BOX)) return name;
	return `msbm${modules.indexOf(f.modulePath)}_${name}`;
}

function viewLines(element: BoundaryKind): string[] {
	const t = valueTypeOf(element);
	const box = `Handle.at<VecBox<${t}>>(p as uint64 as Ptr<void>).value()`;
	return [
		`@exportName("msb_vec_ptr_${t}")`,
		`export function msb_vec_ptr_${t}(p: uint32): uint32 {`,
		`	const b = ${box};`,
		`	return ((b.items as Span<${t}>) as Ptr<void> as uint64) as uint32;`,
		"}",
		`@exportName("msb_vec_len_${t}")`,
		`export function msb_vec_len_${t}(p: uint32): int32 {`,
		`	return ${box}.items.length as int32;`,
		"}",
	];
}

function keptLines(): string[] {
	return [
		...importLines("msb_cb_free", "i", "v", false),
		"class MsbKept { id: int32 = 0; }",
		"function onDestroy(this k: MsbKept): void { msb_cb_free(k.id); }",
	];
}

function releaseLines(alias: string): string[] {
	return [
		'@exportName("msb_release")',
		"export function msb_release(p: uint32): void {",
		`\tHandle.at<${alias}>(p as uint64 as Ptr<void>).release();`,
		"}",
	];
}

function wrapperLines(
	f: BoundaryFunction,
	alias: string,
	modules: string[],
): string[] {
	const sigs: string[] = [];
	const argList: string[] = [];
	const keeps: string[] = [];
	const cells: string[] = [];
	const backs: string[] = [];
	const prefix = `msbm${modules.indexOf(f.modulePath)}_`;
	if (fieldInWasmMemory(f) != BoundaryKind.Void) {
		return fieldOffsetEntry(f, handleAliasOf(modules, f, f.params[0].handle!));
	}
	for (let i = 0; i < f.params.length; i += 1) {
		const p: BoundaryParam = f.params[i];
		const some = `${p.name}Some`;
		const present = (value: string): string => {
			return p.nullable ? orMaybe(some, value) : value;
		};
		const unset = p.mode == BoundaryMode.Out ? p.enumOf : null;
		const pass = (value: string): void => {
			if (!writesBack(p)) {
				argList.push(value);
				return;
			}
			const local = `msbRef${i}`;
			cells.push(`let ${local}: ${cellTypeOf(p, prefix)} = ${value};`);
			backs.push(cellBackOf(p, local, prefix));
			argList.push(local);
		};
		match (p.kind) {
			BoundaryKind.Callback => {
				sigs.push(`${p.name}: int32`);
				let id = p.name;
				if (p.mode == BoundaryMode.Kept) {
					id = `${p.name}Kept.id`;
					keeps.push(`const ${p.name}Kept = new MsbKept();`);
					keeps.push(`${id} = ${p.name};`);
				}
				argList.push(closureOf(p.callback!, id, prefix));
			}
			BoundaryKind.Handle => {
				sigs.push(`${p.name}: uint32`);
				const target = handleAliasOf(modules, f, p.handle!);
				const at = `${p.name} as uint64 as Ptr<void>`;
				const receives = i == 0 && f.member != null && f.member!.access != MemberAccess.New;
				argList.push(receives ? receiverHeldByCaller(target, at) : `Handle.at<${target}>(${at})`);
			}
			BoundaryKind.Struct => {
				if (p.nullable) sigs.push(`${some}: int32`);
				const values: string[] = [];
				for (let j = 0; j < p.leaves.length; j += 1) {
					const leaf = p.leaves[j];
					const name = `${p.name}_${j}`;
					const alias = enumAliasOf(prefix, leaf.enumOf);
					const leafUnset = p.mode == BoundaryMode.Out ? leaf.enumOf : null;
					values.push(wireArgsIn(sigs, name, leaf.kind, leaf.nullable, alias, leafUnset));
				}
				pass(present(leafLiteral(p.leaves, values, 0)));
			}
			BoundaryKind.Vec => {
				if (p.nullable) sigs.push(`${some}: int32`);
				if (isRows(p.kind, p.element)) {
					for (const l of rowsIn(p, i, prefix, sigs)) keeps.push(l);
					argList.push(present(`msbRows${i}`));
				} else {
					sigs.push(`${p.name}Ptr: uint32, ${p.name}Len: int32`);
					const from = `msbVecFrom_${valueTypeOf(p.element)}`;
					argList.push(present(`${from}(${p.name}Ptr, ${p.name}Len)`));
				}
			}
			BoundaryKind.Span => {
				sigs.push(`${p.name}Ptr: uint32, ${p.name}Len: int32`);
				const element = valueTypeOf(p.element);
				const view = `(${p.name}Ptr as uint64 as Ptr<${element}>)`;
				argList.push(`${view}[0..${p.name}Len]`);
			}
			BoundaryKind.Object => {
				if (p.nullable) sigs.push(`${some}: int32`);
				sigs.push(`${p.name}: int32`);
				argList.push(present(`${viewOfName(p.object!)}(${p.name})`));
			}
			_ => {
				const alias = enumAliasOf(prefix, p.enumOf);
				pass(wireArgsIn(sigs, p.name, p.kind, p.nullable, alias, unset));
			}
		}
	}
	const sig = sigs.join(", ");
	const made = f.resultHandle != null ? handleAliasOf(modules, f, f.resultHandle!) : "";
	const call = f.member != null ? memberCall(f.member!, argList, made) : `${alias}(${argList.join(", ")})`;
	if (f.awaits == true) {
		const slotSig = sig == "" ? "msbSlot: int32" : `msbSlot: int32, ${sig}`;
		const run = `msbRun_${f.exportSymbol}(msbSlot, ${call});`;
		return guardedExport(f, slotSig, keeps, "void", [run], "", cells, backs);
	}
	return match (f.result) {
		BoundaryKind.Struct => {
			const wires: string[] = [];
			for (const leaf of f.resultLeaves) {
				const value = `r.${leaf.path.join(".")}`;
				const zero = enumZeroOf(prefix, leaf.enumOf);
				wires.push(wireArgsOut(leaf.kind, leaf.nullable, value, zero));
			}
			const letters = leafLetters(f.resultLeaves);
			if (!structResultInSlots(f)) {
				const take = `msb_rs_${letters}(${wires.join(", ")});`;
				guardedExport(f, sig, keeps, "void", takenBody(f, call, take), "", cells, backs)
			} else {
				const slotSig = sig == "" ? "msbRet: uint32" : `msbRet: uint32, ${sig}`;
				const put = `msbPut_${letters}(msbRet, ${wires.join(", ")});`;
				if (f.resultNullable) {
					const body = [`const r = ${call};`, "if (r != null) {", "\t" + put, "\treturn 1;", "}", "return 0;"];
					guardedExport(f, slotSig, keeps, "int32", body, "0", cells, backs)
				} else {
					guardedExport(f, slotSig, keeps, "void", [`const r = ${call};`, put], "", cells, backs)
				}
			}
		},
		BoundaryKind.Vec => {
			const rows = isRows(f.result, f.resultElement);
			const take = rows ? rowsOut(f, prefix) : vecTake(f.resultElement);
			guardedExport(f, sig, keeps, "void", takenBody(f, call, take, rows ? "const" : "let"), "", cells, backs)
		},
		BoundaryKind.Typed => {
			const take = `msbTyped${f.resultClass}(r, "${f.name}");`;
			guardedExport(f, sig, keeps, "void", takenBody(f, call, take), "", cells, backs)
		},
		BoundaryKind.Handle => {
			const ret = "return r.ptr as uint64 as uint32;";
			const body = [`const r = ${call};`, ret];
			guardedExport(f, sig, keeps, "uint32", body, "0", cells, backs)
		},
		BoundaryKind.String => {
			const take = "msb_rs_s(msbStrPtr(r), r.asBytes().length);";
			guardedExport(f, sig, keeps, "void", takenBody(f, call, take), "", cells, backs)
		},
		BoundaryKind.Object => {
			const take = `${OBJECT_RESULT}(r.msbId);`;
			guardedExport(f, sig, keeps, "void", takenBody(f, call, take), "", cells, backs)
		},
		_ => {
			const type = f.result == BoundaryKind.Void ? "void" : msTypeOf(f.result);
			const zero = f.result == BoundaryKind.Void ? "" : zeroOf(f.result);
			const enumZero = enumZeroOf(prefix, f.resultEnum);
			const stored = (v: string): string => {
				return enumZero == "" ? v : `(${v}) as ${type}`;
			};
			if (f.resultNullable) {
				const absent = enumZero == "" ? zero : enumZero;
				guardedExport(f, sig, keeps, type, [
					`const r = ${call};`,
					"msbRetSome = r != null ? 1 : 0;",
					`return ${stored(`r ?? ${absent}`)};`,
				], zero, cells, backs)
			} else if (f.result == BoundaryKind.Void) {
				guardedExport(f, sig, keeps, type, [`${call};`], zero, cells, backs)
			} else if (backs.length > 0) {
				const body = [`const msbRet = ${call};`, `return ${stored("msbRet")};`];
				guardedExport(f, sig, keeps, type, body, zero, cells, backs)
			} else {
				guardedExport(f, sig, keeps, type, [`return ${stored(call)};`], zero, cells, backs)
			}
		},
	};
}

function settledTypeOf(f: BoundaryFunction, prefix: string, modules: string[]): string {
	const t = f.resultStruct != null
		? prefix + f.resultStruct!
		: f.resultEnum != null
		? prefix + f.resultEnum!.name
		: f.result == BoundaryKind.String
		? "string"
		: f.result == BoundaryKind.Vec
		? `Vec<${valueTypeOf(f.resultElement)}>`
		: f.result == BoundaryKind.Handle
		? `Handle<${handleAliasOf(modules, f, f.resultHandle!)}>`
		: f.result == BoundaryKind.Typed
		? f.resultClass
		: f.result == BoundaryKind.Object
		? viewClassOf(f.resultClass)
		: valueTypeOf(f.result);
	return f.resultNullable ? `${t} | null` : t;
}

function awaitedLines(f: BoundaryFunction, modules: string[]): string[] {
	const sym = f.exportSymbol;
	const settles = ["\t\tmsb_settle(msbSlot, 1);", "\t} catch (e) {", "\t\tmsbThrow(e, -1);", "\t\tmsb_settle(msbSlot, 0);", "\t}", "}"];
	if (f.result == BoundaryKind.Void) {
		return [
			`async function msbRun_${sym}(msbSlot: int32, msbP: Promise<void>): Promise<void> {`,
			"\ttry {",
			"\t\tawait msbP;",
			...settles,
		];
	}
	const t = settledTypeOf(f, `msbm${modules.indexOf(f.modulePath)}_`, modules);
	const got = f.resultNullable ? `msbPend_${sym}.get(msbSlot)` : `msbPend_${sym}.get(msbSlot)!`;
	return [
		`const msbPend_${sym} = new Map<int32, ${t}>();`,
		`async function msbRun_${sym}(msbSlot: int32, msbP: Promise<${t}>): Promise<void> {`,
		"\ttry {",
		`\t\tmsbPend_${sym}.set(msbSlot, await msbP);`,
		...settles,
		`function msbTake_${sym}(msbSlot: int32): ${t} {`,
		`\tconst v = ${got};`,
		`\tmsbPend_${sym}.delete(msbSlot);`,
		"\treturn v;",
		"}",
	];
}

function fieldOffsetEntry(f: BoundaryFunction, target: string): string[] {
	const place = "${self." + f.member!.property + "}";
	const receiver = f.params[0].name;
	return [
		`@exportName("${f.exportSymbol}")`,
		`export function ${f.exportSymbol}(${receiver}: uint32): uint32 {`,
		`\tconst self: Cursor<${target}> = (${receiver} as uint64 as Ptr<void>) as ${target};`,
		"\tlet at: uint32 = 0;",
		"\t@emit(`${at} = (uint32_t)(uintptr_t)&" + place + ";`);",
		`\treturn at - ${receiver};`,
		"}",
	];
}

function receiverHeldByCaller(target: string, at: string): string {
	return `((${at}) as ${target} as Cursor<${target}>)`;
}

function memberCall(m: BoundaryMember, args: string[], made: string): string {
	const target = args.length > 0 ? `${args[0]}.${m.property}` : "";
	return match (m.access) {
		MemberAccess.New => `Handle.retain(new ${made}(${args.join(", ")}))`,
		MemberAccess.Call => `${target}(${args.slice(1).join(", ")})`,
		MemberAccess.Get => target,
		MemberAccess.Set => `${target} = ${args[1]}`,
	};
}

function guardedImportJs(name: string, params: string[], call: string): string {
	const die = `catch (e) { throw ${REGISTRY}.die(e); }`;
	const list = params.join(", ");
	return `\t${name}: (${list}) => { try { return ${call}; } ${die} },`;
}

function errorImportLines(): string[] {
	const lines: string[] = [];
	for (const letter of ["i", "j", "f", "d"]) {
		for (const l of importLines(`msb_ex_${letter}`, letter, "v", false)) lines.push(l);
	}
	for (const l of importLines("msb_ex_s", "p", "v", false)) lines.push(l);
	for (const l of importLines("msb_ex_end", "i", "v", false)) lines.push(l);
	return lines;
}

function errorAliasOf(cls: BoundaryErrorClass, modules: string[]): string {
	return `msbm${modules.indexOf(cls.modulePath)}_${cls.name}`;
}

function errorLeafOut(leaf: BoundaryLeaf, v: string, n: int32): string[] {
	if (leaf.error == true) {
		if (!leaf.nullable) return ["msb_ex_i(1);", `msbErrOut(${v});`];
		const t = `msbE${n}`;
		return [`const ${t} = ${v};`, `if (${t} != null) {`, "\tmsb_ex_i(1);", `\tmsbErrOut(${t});`, "} else {", "\tmsb_ex_i(0);", "}"];
	}
	const some = leaf.nullable ? [`msb_ex_i(${v} != null ? 1 : 0);`] : [];
	if (leaf.kind == BoundaryKind.String) {
		if (!leaf.nullable) return [`msb_ex_s(msbStrPtr(${v}), ${v}.asBytes().length);`];
		return [...some, `msb_ex_s(msbStrPtrOrZero(${v}), msbStrBytesOrZero(${v}));`];
	}
	const letter = signatureLetter(leaf.kind);
	const held = leaf.nullable ? `(${v} ?? ${zeroOf(leaf.kind)})` : v;
	return [...some, `msb_ex_${letter}(${msValueToWire(leaf.kind, held)});`];
}

interface ErrorLeafIn {
	stmts: string[];
	value: string;
}

function errorLeafIn(leaf: BoundaryLeaf, n: int32): ErrorLeafIn {
	const v = `msbV${n}`;
	const f = `msbF${n}`;
	if (leaf.error == true) {
		if (!leaf.nullable) return { stmts: ["msbInI();", `const ${v} = msbErrIn();`], value: v };
		return {
			stmts: [`const ${f} = msbInI();`, `let ${v}: Error | null = null;`, `if (${f} != 0) { ${v} = msbErrIn(); }`],
			value: v,
		};
	}
	let read = "";
	if (leaf.kind == BoundaryKind.String) read = "msbInS()";
	else {
		const letter = signatureLetter(leaf.kind);
		const raw = letter == "i" ? "msbInI()"
			: letter == "j" ? "msbInJ()"
			: letter == "f" ? "(msbInD() as float32)"
			: "msbInD()";
		read = wireToMsValue(leaf.kind, raw);
	}
	if (!leaf.nullable) return { stmts: [`const ${v} = ${read};`], value: v };
	return {
		stmts: [`const ${f} = msbInI();`, `const ${v}x = ${read};`],
		value: `(${f} != 0 ? ${v}x : null)`,
	};
}

function errorLines(
	classes: BoundaryErrorClass[],
	modules: string[],
	fromJs: boolean,
): string[] {
	const lines = [
		"extern function msHeldCount(p: Ptr<void>): int64;",
		...errorImportLines(),
	];
	const stdOut = [
		"\tmsb_ex_i(0);",
		"\tmsb_ex_s(msbStrPtr(e.message), e.message.asBytes().length);",
		"\tmsb_ex_s(msbStrPtr(e.name), e.name.asBytes().length);",
	];
	const order: int32[] = [];
	for (let i = 0; i < classes.length; i += 1) order.push(i as int32);
	order.sort((a, b) => classes[b].depth - classes[a].depth);
	lines.push("function msbErrOut(e: Error): void {");
	for (const i of order) {
		const alias = errorAliasOf(classes[i], modules);
		lines.push(`\tif (e instanceof ${alias}) {`);
		lines.push(`\t\tmsbErrOut_${i + 1}(e as ${alias});`);
		lines.push("\t\treturn;");
		lines.push("\t}");
	}
	for (const l of stdOut) lines.push(l);
	lines.push("}");
	for (let i = 0; i < classes.length; i += 1) {
		const alias = errorAliasOf(classes[i], modules);
		lines.push(`function msbErrOut_${i + 1}(e: ${alias}): void {`);
		lines.push(`\tmsb_ex_i(${i + 1});`);
		for (let k = 0; k < classes[i].leaves.length; k += 1) {
			const leaf = classes[i].leaves[k];
			for (const l of errorLeafOut(leaf, `e.${leaf.path.join(".")}`, k as int32)) lines.push("\t" + l);
		}
		lines.push("}");
	}
	const held = "the error it throws is still held on the wasm side, so the "
		+ "copy JS receives would stop seeing its writes: throw a copy nothing "
		+ "else holds, as in new Error(e.message)";
	lines.push("function msbEscape(m: string): void {");
	lines.push("\tmsb_ex_i(0);");
	lines.push("\tmsb_ex_s(msbStrPtr(m), m.asBytes().length);");
	lines.push('\tmsb_ex_s(msbStrPtr("Error"), 5);');
	lines.push("\tmsb_ex_end(0);");
	lines.push("}");
	lines.push("function msbThrow(e: Error, base: int64): void {");
	if (fromJs) {
		lines.push("\tif (msbOrigin != null && e == msbOrigin) {");
		lines.push("\t\tmsbOrigin = null;");
		lines.push("\t\tmsbErrOut(e);");
		lines.push("\t\tmsb_ex_end(1);");
		lines.push("\t\treturn;");
		lines.push("\t}");
	}
	lines.push("\tif (base >= 0 && msHeldCount(e as Ptr<void>) > base) {");
	lines.push(`\t\tmsbEscape("${held}");`);
	lines.push("\t\treturn;");
	lines.push("\t}");
	lines.push("\tmsbErrOut(e);");
	lines.push("\tmsb_ex_end(0);");
	lines.push("}");
	if (!fromJs) return lines;
	lines.push("let msbOrigin: Error | null = null;");
	lines.push("let msbInV: Vec<int64> = [];");
	lines.push("let msbInF: Vec<float64> = [];");
	lines.push("let msbInStr: Vec<string> = [];");
	lines.push("let msbInVAt: int32 = 0;");
	lines.push("let msbInFAt: int32 = 0;");
	lines.push("let msbInSAt: int32 = 0;");
	lines.push('@exportName("msb_exw_reset")');
	lines.push("export function msb_exw_reset(): void {");
	lines.push("\tmsbInV = [];");
	lines.push("\tmsbInF = [];");
	lines.push("\tmsbInStr = [];");
	lines.push("\tmsbInVAt = 0;");
	lines.push("\tmsbInFAt = 0;");
	lines.push("\tmsbInSAt = 0;");
	lines.push("}");
	lines.push('@exportName("msb_exw_i")');
	lines.push("export function msb_exw_i(v: int32): void { msbInV.push(v as int64); }");
	lines.push('@exportName("msb_exw_j")');
	lines.push("export function msb_exw_j(v: int64): void { msbInV.push(v); }");
	lines.push('@exportName("msb_exw_d")');
	lines.push("export function msb_exw_d(v: float64): void { msbInF.push(v); }");
	lines.push('@exportName("msb_exw_s")');
	lines.push("export function msb_exw_s(p: uint32, n: int32): void { msbInStr.push(msbStrAdopt(p, n)); }");
	lines.push("function msbInI(): int32 {");
	lines.push("\tconst v = msbInV[msbInVAt];");
	lines.push("\tmsbInVAt += 1;");
	lines.push("\treturn v as int32;");
	lines.push("}");
	lines.push("function msbInJ(): int64 {");
	lines.push("\tconst v = msbInV[msbInVAt];");
	lines.push("\tmsbInVAt += 1;");
	lines.push("\treturn v;");
	lines.push("}");
	lines.push("function msbInD(): float64 {");
	lines.push("\tconst v = msbInF[msbInFAt];");
	lines.push("\tmsbInFAt += 1;");
	lines.push("\treturn v;");
	lines.push("}");
	lines.push("function msbInS(): string {");
	lines.push("\tconst v = msbInStr[msbInSAt];");
	lines.push("\tmsbInSAt += 1;");
	lines.push("\treturn v;");
	lines.push("}");
	for (let i = 0; i < classes.length; i += 1) {
		const alias = errorAliasOf(classes[i], modules);
		lines.push(`function msbErrIn_${i + 1}(): ${alias} {`);
		const values: string[] = [];
		for (let k = 0; k < classes[i].leaves.length; k += 1) {
			const read = errorLeafIn(classes[i].leaves[k], k as int32);
			for (const l of read.stmts) lines.push("\t" + l);
			values.push(read.value);
		}
		lines.push(`\tconst o: ${alias} = ${leafLiteral(classes[i].leaves, values, 0)};`);
		lines.push("\treturn o;");
		lines.push("}");
	}
	lines.push("function msbErrIn(): Error {");
	lines.push("\tconst k = msbInI();");
	for (let i = 0; i < classes.length; i += 1) {
		lines.push(`\tif (k == ${i + 1}) return msbErrIn_${i + 1}();`);
	}
	lines.push("\tconst m = msbInS();");
	lines.push("\tconst n = msbInS();");
	lines.push("\tconst o: Error = { message: m, name: n };");
	lines.push("\treturn o;");
	lines.push("}");
	lines.push("function msbRebuild(): Error {");
	lines.push("\tconst e = msbErrIn();");
	lines.push("\tmsb_exw_reset();");
	lines.push("\tmsbOrigin = e;");
	lines.push("\treturn e;");
	lines.push("}");
	return lines;
}

function failureLines(direct: boolean): string[] {
	const rebuilt = direct
		? ["function msbRebuilt(): Error { return msbRebuild(); }"]
		: [
			"let msbRebuildFn: (() => Error) | null = null;",
			"export function msbSetRebuild(f: () => Error): void { msbRebuildFn = f; }",
			"function msbRebuilt(): Error {",
			'\tif (msbRebuildFn == null) throw new Error("internal: the JS error rebuild is not registered");',
			"\treturn msbRebuildFn!();",
			"}",
		];
	return [
		...rebuilt,
		"let msbFailed: int32 = 0;",
		'@exportName("msb_fail")',
		"export function msb_fail(): void {",
		"\tmsbFailed = 1;",
		"}",
		"export function msbCheck(): void {",
		"\tif (msbFailed != 0) {",
		"\t\tmsbFailed = 0;",
		"\t\tthrow msbRebuilt();",
		"\t}",
		"}",
	];
}

function unsignedWireLines(): string[] {
	return [
		"function msbWireU32(x: uint32): int32 { "
			+ "return x > 2147483647 ? -((~x) as int32) - 1 : x as int32; }",
		"function msbUnwireU32(w: int32): uint32 { "
			+ "return w < 0 ? ~((-(w + 1)) as uint32) : w as uint32; }",
		"function msbWireU64(x: uint64): int64 { "
			+ "return x > 9223372036854775807 ? -((~x) as int64) - 1 : x as int64; }",
		"function msbUnwireU64(w: int64): uint64 { "
			+ "return w < 0 ? ~((-(w + 1)) as uint64) : w as uint64; }",
	];
}

interface EntryUsage {
	modules: string[];
	hasString: boolean;
	callbackSome: boolean;
	readsHeap: boolean;
	copiesIn: boolean;
	copiesFloat32: boolean;
	hasScalarSome: boolean;
	vecElements: BoundaryKind[];
	typedClasses: string[];
	resultImports: string[];
	resultSlots: string[];
	fieldHeaps: string[];
	callbacks: BoundaryCallback[];
	awaitedCallbacks: BoundaryCallback[];
	calls: BoundaryCallback[];
	keeps: boolean;
	handles: string[];
	types: string[];
	viewElements: BoundaryKind[];
	awaits: boolean;
	objects: boolean;
	entryObjects: boolean;
	views: ObjectView[];
	errorClasses: BoundaryErrorClass[];
}

function errorsFromJs(usage: EntryUsage): boolean {
	return usage.callbacks.length > 0 || hasGlueModule(usage);
}

function addHandle(
	usage: EntryUsage,
	f: BoundaryFunction,
	name: string,
	element: BoundaryKind,
): void {
	const key = `${f.modulePath}\n${name}`;
	if (!usage.handles.includes(key)) usage.handles.push(key);
	if (element != BoundaryKind.Void && !usage.viewElements.includes(element)) {
		usage.viewElements.push(element);
	}
}

function addType(usage: EntryUsage, f: BoundaryFunction, name: string): void {
	const key = `${f.modulePath}\n${name}`;
	if (!usage.types.includes(key)) usage.types.push(key);
}

function addEnum(usage: EntryUsage, f: BoundaryFunction, e: BoundaryEnum | null): void {
	if (e != null) addType(usage, f, e.name);
}

function usageOf(fns: BoundaryFunction[], calls: BoundaryCallback[], views: ObjectView[], errorClasses: BoundaryErrorClass[]): EntryUsage {
	const usage: EntryUsage = {
		modules: [],
		hasString: true,
		callbackSome: false,
		readsHeap: false,
		copiesIn: false,
		copiesFloat32: false,
		hasScalarSome: false,
		vecElements: [],
		typedClasses: [],
		resultImports: [],
		resultSlots: [],
		fieldHeaps: [],
		callbacks: [],
		awaitedCallbacks: [],
		calls,
		keeps: false,
		handles: [],
		types: [],
		viewElements: [],
		awaits: false,
		objects: views.length > 0 || calls.some(holdsJsObject) || fns.some(crossesJsObject),
		entryObjects: fns.some(crossesJsObject),
		views,
		errorClasses,
	};
	for (const cls of errorClasses) {
		if (!usage.modules.includes(cls.modulePath)) usage.modules.push(cls.modulePath);
		const key = `${cls.modulePath}\n${cls.name}`;
		if (!usage.types.includes(key)) usage.types.push(key);
	}
	let hasVecResult = false;
	const addResultImport = (name: string): void => {
		if (!usage.resultImports.includes(name)) usage.resultImports.push(name);
	};
	for (const f of fns) {
		if (f.closure == null && !usage.modules.includes(f.modulePath)) {
			usage.modules.push(f.modulePath);
		}
		const field = fieldInWasmMemory(f);
		if (field != BoundaryKind.Void) {
			const heap = scalarFacts(field, "wasm heap view").heap;
			if (!usage.fieldHeaps.includes(heap)) usage.fieldHeaps.push(heap);
		}
		if (f.result == BoundaryKind.Object) {
			addResultImport(OBJECT_RESULT);
		} else if (f.result == BoundaryKind.String) {
			usage.hasString = true;
			addResultImport("msb_rs_s");
		} else if (
			f.resultNullable
			&& f.result != BoundaryKind.Struct
			&& f.result != BoundaryKind.Vec
			&& f.result != BoundaryKind.Typed
		) {
			usage.hasScalarSome = true;
		}
		if (f.result == BoundaryKind.Typed) {
			usage.readsHeap = true;
			const whole = wholeTypedHeap(f);
			if (whole != null && !usage.fieldHeaps.includes(whole!.heap)) usage.fieldHeaps.push(whole!.heap);
			addResultImport("msb_rt");
			if (!usage.typedClasses.includes(f.resultClass)) {
				usage.typedClasses.push(f.resultClass);
			}
		}
		if (f.awaits == true) usage.awaits = true;
		if (f.resultStruct != null) addType(usage, f, f.resultStruct!);
		if (f.resultHandle != null) addHandle(usage, f, f.resultHandle!, f.resultElement);
		addEnum(usage, f, f.resultEnum);
		for (const leaf of f.resultLeaves) addEnum(usage, f, leaf.enumOf);
		if (f.result == BoundaryKind.Vec) {
			usage.readsHeap = true;
			if (isRows(f.result, f.resultElement)) {
				usage.hasString = true;
				addResultImport("msb_rs_" + rowLettersOf(f.resultLeaves));
			} else {
				hasVecResult = true;
			}
		}
		if (f.result == BoundaryKind.Struct) {
			const letters = leafLetters(f.resultLeaves);
			if (structResultInSlots(f)) {
				usage.copiesIn = true;
				if (!usage.resultSlots.includes(letters)) usage.resultSlots.push(letters);
			} else {
				usage.hasString = true;
				addResultImport("msb_rs_" + letters);
			}
		}
		for (const p of f.params) {
			if (p.handle != null) addHandle(usage, f, p.handle!, p.element);
			if (p.structName != null) addType(usage, f, p.structName!);
			if (writesBack(p)) addResultImport("msb_rs_" + cellLettersOf(p));
			addEnum(usage, f, p.enumOf);
			for (const leaf of p.leaves) addEnum(usage, f, leaf.enumOf);
			if (p.kind == BoundaryKind.String) {
				usage.hasString = true;
				usage.copiesIn = true;
			}
			if (p.kind == BoundaryKind.Callback) {
				const cb = p.callback!;
				if (p.mode == BoundaryMode.Kept) usage.keeps = true;
				if (cb.resultNullable == true) usage.callbackSome = true;
				for (const e of cb.enums) addEnum(usage, f, e);
				addEnum(usage, f, cb.resultEnum);
				if (cb.params.includes(BoundaryKind.String)) {
					usage.hasString = true;
				}
				if (cb.params.includes(BoundaryKind.Span)) {
					usage.readsHeap = true;
				}
				if (!usage.callbacks.some((c) => c.signature == cb.signature)) {
					usage.callbacks.push(cb);
				}
				if (cb.resultAwaited == true && !usage.awaitedCallbacks.some((c) => waitKeyOf(c) == waitKeyOf(cb))) {
					usage.awaitedCallbacks.push(cb);
				}
			}
			if (
				p.kind == BoundaryKind.Struct
				&& leafLetters(p.leaves).includes("s")
			) {
				usage.hasString = true;
				usage.copiesIn = true;
			}
			if (isRows(p.kind, p.element)) {
				usage.readsHeap = true;
				usage.copiesIn = true;
				usage.hasString = true;
				for (const col of rowColumns(p.leaves)) {
					if (col.kind == BoundaryKind.F32) usage.copiesFloat32 = true;
					if (!usage.vecElements.includes(col.kind)) usage.vecElements.push(col.kind);
				}
			} else if (p.kind == BoundaryKind.Vec || p.kind == BoundaryKind.Span) {
				usage.readsHeap = true;
				usage.copiesIn = true;
				if (p.element == BoundaryKind.F32) usage.copiesFloat32 = true;
			}
			if (
				p.kind == BoundaryKind.Vec
				&& !isRows(p.kind, p.element)
				&& !usage.vecElements.includes(p.element)
			) {
				usage.vecElements.push(p.element);
			}
		}
	}
	if (hasVecResult) usage.resultImports.push("msb_rv");
	if (calls.some((cb) => cb.params.includes(BoundaryKind.Span))) usage.readsHeap = true;
	return usage;
}

function aliasOf(f: BoundaryFunction, modules: string[]): string {
	return `msbm${modules.indexOf(f.modulePath)}_${f.name}`;
}

function moduleImportLines(
	fns: BoundaryFunction[],
	modules: string[],
	types: string[],
	importPathOf: (modulePath: string) => string,
): string[] {
	const lines: string[] = [];
	for (const modulePath of modules) {
		const names: string[] = [];
		const imported: string[] = [];
		for (const f of fns) {
			if (f.modulePath != modulePath || f.member != null || imported.includes(f.name)) continue;
			imported.push(f.name);
			names.push(`${f.name} as ${aliasOf(f, modules)}`);
		}
		for (const key of types) {
			const at = key.indexOf("\n");
			if (key.slice(0, at) != modulePath) continue;
			const name = key.slice(at + 1);
			if (name.startsWith(VEC_BOX)) continue;
			names.push(`${name} as msbm${modules.indexOf(modulePath)}_${name}`);
		}
		const from = importPathOf(modulePath);
		lines.push(`import { ${names.join(", ")} } from "${from}";`);
	}
	return lines;
}

const SLOT_BYTES = 8;

function slotPutLines(letters: string): string[] {
	const params = ["at: uint32"];
	const stores: string[] = [];
	for (let i = 0; i < letters.length; i += 1) {
		const type = wireTypes(letters.slice(i, i + 1)).msType;
		params.push(`a${i}: ${type}`);
		stores.push(`\t((at + ${i * SLOT_BYTES}) as uint64 as Ptr<${type}>)[0..1][0] = a${i};`);
	}
	return [`function msbPut_${letters}(${params.join(", ")}): void {`, ...stores, "}"];
}

const SLOT_HEAPS = ["iHEAP32", "jHEAP64", "fHEAPF32", "dHEAPF64"];

function runtimeMethodsOf(usage: EntryUsage): string[] {
	const methods = usage.copiesFloat32
		? ["HEAPU8", "HEAPF32"]
		: usage.hasString || usage.readsHeap || usage.viewElements.length > 0
		? ["HEAPU8"]
		: [];
	for (const heap of SLOT_HEAPS) {
		const name = heap.slice(1);
		const read = usage.resultSlots.some((letters) => letters.includes(heap.slice(0, 1)));
		if (read && !methods.includes(name)) methods.push(name);
	}
	for (const heap of usage.fieldHeaps) {
		if (!methods.includes(heap)) methods.push(heap);
	}
	return methods;
}

function resultLettersOf(name: string): string {
	if (name == "msb_rv") return "ii";
	return name == "msb_rt" ? "iiii" : name.slice("msb_rs_".length);
}

function resultImportParams(name: string): string[] {
	const letters = resultLettersOf(name);
	const params: string[] = [];
	for (let i = 0; i < letters.length; i += 1) {
		for (const n of wireNames(i, letters.slice(i, i + 1))) params.push(n);
	}
	return params;
}

function crossingSignatures(usage: EntryUsage): string[] {
	const signatures: string[] = [];
	for (const cb of usage.callbacks.concat(usage.calls)) {
		if (!signatures.includes(cb.signature)) signatures.push(cb.signature);
	}
	return signatures;
}

function hasGlueModule(usage: EntryUsage): boolean {
	return usage.calls.length > 0 || usage.objects || usage.awaitedCallbacks.length > 0;
}

function enumsOf(cb: BoundaryCallback): BoundaryEnum[] {
	const found: BoundaryEnum[] = [];
	for (const e of cb.enums) if (e != null) found.push(e!);
	if (cb.resultEnum != null) found.push(cb.resultEnum!);
	if (cb.closures != null) {
		for (const lent of cb.closures!) if (lent != null) for (const e of enumsOf(lent!)) found.push(e);
	}
	return found;
}

function awaitedEnumName(alias: string, nullable: boolean): string {
	return `msbAwaited_${alias}${nullable ? "N" : ""}`;
}

function awaitedEnumLines(cb: BoundaryCallback, alias: string): string[] {
	const nullable = cb.resultNullable == true;
	const settled = nullable ? `${alias} | null` : alias;
	const value = nullable ? `v != null ? v as ${alias} : null` : `v as ${alias}`;
	return [
		`async function ${awaitedEnumName(alias, nullable)}(p: Promise<${settledTypeOf(cb)}>): Promise<${settled}> {`,
		"\tconst v = await p;",
		`\treturn ${value};`,
		"}",
	];
}

function awaitedEnumCallbackLines(fns: BoundaryFunction[], modules: string[]): string[] {
	const lines: string[] = [];
	const made: string[] = [];
	for (const f of fns) {
		for (const p of f.params) {
			const cb = p.callback;
			if (cb == null || cb!.resultAwaited != true || cb!.resultEnum == null) continue;
			const alias = enumAliasOf(`msbm${modules.indexOf(f.modulePath)}_`, cb!.resultEnum);
			const helper = awaitedEnumName(alias, cb!.resultNullable == true);
			if (made.includes(helper)) continue;
			made.push(helper);
			for (const l of awaitedEnumLines(cb!, alias)) lines.push(l);
		}
	}
	return lines;
}

function jsCallsLines(
	calls: BoundaryCallback[],
	views: ObjectView[],
	callPaths: string[],
	importPathOf: (modulePath: string) => string,
	awaitedCallbacks: BoundaryCallback[],
): string[] {
	const lines = [...unsignedWireLines(), ...stringHelperLines(), ...failureLines(false)];
	if (returnsNullable(calls)) for (const l of RESULT_SOME_LINES) lines.push(l);
	for (const l of waitLines(calls.concat(awaitedCallbacks))) lines.push(l);
	const declared: string[] = [];
	for (const cb of calls) {
		if (declared.includes(cb.signature)) continue;
		declared.push(cb.signature);
		for (const l of callbackLines(cb)) lines.push(l);
	}
	for (const cb of closuresOf(calls)) for (const l of closureLentLines(cb)) lines.push(l);
	const modules: string[] = [];
	const imported: string[][] = [];
	const awaited: string[] = [];
	const members: ViewMember[] = [];
	let kindIndex: int32 = -1;
	for (let i = 0; i < calls.length; i += 1) {
		const enums = enumsOf(calls[i]);
		let prefix = "";
		if (enums.length > 0) {
			if (i >= callPaths.length) {
				throw new Error(`internal: JS call ${i} crosses enum ${enums[0].name} but its module path is missing`);
			}
			if (!modules.includes(callPaths[i])) {
				modules.push(callPaths[i]);
				imported.push([]);
			}
			const at = modules.indexOf(callPaths[i]);
			prefix = `msbj${at}_`;
			for (const e of enums) {
				const name = `${e.name} as ${prefix}${e.name}`;
				if (!imported[at].includes(name)) imported[at].push(name);
			}
			const alias = enumAliasOf(prefix, calls[i].resultEnum);
			const helper = awaitedEnumName(alias, calls[i].resultNullable == true);
			if (calls[i].resultAwaited == true && alias != "" && !awaited.includes(helper)) {
				awaited.push(helper);
				for (const l of awaitedEnumLines(calls[i], alias)) lines.push(l);
			}
		}
		const owned = calls[i].closures;
		if (owned != null) {
			for (let k = 0; k < owned!.length; k += 1) {
				if (closureKept(calls[i], k as int32)) for (const l of keptTrampolineLines(owned![k]!, i as int32, k as int32, prefix)) lines.push(l);
			}
		}
		const held = calls[i].held ?? null;
		if (held != null && held!.access == HeldAccess.Kind) {
			kindIndex = i as int32;
			continue;
		}
		const c = closurePartsOf(calls[i], `${i}`, prefix, held != null && held!.access == HeldAccess.New);
		if (held != null) members.push({ held: held!, index: i as int32, parts: c });
		lines.push(`export function ${jsCallName(i as int32)}(${c.sig}): ${c.result} { ${c.body} }`);
	}
	const ffiImport = `import { Handle${calls.some((cb) => cb.keptClosures != null && cb.keptClosures!.includes(true)) ? ", JsFunction" : ""} } from "std/ffi";`;
	if (views.length > 0) for (const l of jsObjectLines(views, members, kindIndex, ffiImport)) lines.push(l);
	else if (ffiImport.includes("JsFunction")) lines.push(ffiImport);
	for (let k = 0; k < modules.length; k += 1) {
		lines.push(`import { ${imported[k].join(", ")} } from "${importPathOf(modules[k])}";`);
	}
	return lines;
}

function jsLibraryOf(usage: EntryUsage): string {
	const signatures = crossingSignatures(usage);
	const entries: string[] = [];
	for (const s of signatures) entries.push(callbackImportJs(s));
	for (const name of usage.resultImports) {
		const params = resultImportParams(name);
		const take = `${REGISTRY}.takes.pop()(${params.join(", ")})`;
		entries.push(`\t${name}: (${params.join(", ")}) => ${take},`);
	}
	if (usage.keeps) {
		const free = wireNames(0, "i");
		entries.push(guardedImportJs("msb_cb_free", free, `${REGISTRY}.pop(${free[0]})`));
	}
	if (usage.objects) {
		const free = wireNames(0, "i");
		entries.push(guardedImportJs("msb_obj_free", free, `${REGISTRY}.drop(${free[0]})`));
	}
	for (const letter of ["i", "j", "f", "d"]) {
		entries.push(guardedImportJs(`msb_ex_${letter}`, ["a0"], `${REGISTRY}.ex(a0)`));
	}
	entries.push(guardedImportJs("msb_ex_s", ["a0p", "a0l"], `${REGISTRY}.exs(a0p, a0l)`));
	entries.push(guardedImportJs("msb_ex_end", ["a0"], `${REGISTRY}.exend(a0)`));
	entries.push(guardedImportJs("msb_wake", ["d"], `${REGISTRY}.wake(d)`));
	entries.push(guardedImportJs("msb_fn_free", ["a0"], `${REGISTRY}.unfn(a0)`));
	if (usage.awaits) entries.push(guardedImportJs("msb_settle", ["id", "ok"], `${REGISTRY}.settle(id, ok)`));
	const first = signatures.length > 0
		? "msb_cb_" + signatures[0]
		: usage.resultImports.length > 0 ? usage.resultImports[0] : "msb_ex_end";
	const missing = `if (!${REGISTRY}) throw new Error('msb registry missing: `
		+ "pass { msb } to the wasm module factory');";
	entries.push(`\t${first}__postset: "${missing}",`);
	return "addToLibrary({\n" + entries.join("\n") + "\n});\n";
}

function entryLines(
	fns: BoundaryFunction[],
	usage: EntryUsage,
	importPathOf: (modulePath: string) => string,
	callsModule: string,
): string[] {
	const { modules, handles } = usage;
	const types = handles.concat(usage.types);
	const lines = moduleImportLines(fns, modules, types, importPathOf);
	if (handles.length > 0) {
		const box = usage.viewElements.length > 0 ? ", VecBox" : "";
		lines.push(`import { Handle${box} } from "std/ffi";`);
	}
	lines.push(
		'@emit("void* const msbKeepArrayGrowth[] '
			+ '__attribute__((used)) = { (void*)msArrayPrepareAdd };");',
	);
	for (const l of unsignedWireLines()) lines.push(l);
	if (usage.hasString) for (const l of stringHelperLines()) lines.push(l);
	if (usage.hasScalarSome) {
		lines.push("let msbRetSome: int32 = 0;");
		lines.push('@exportName("msb_ret_some")');
		lines.push("export function msb_ret_some(): int32 { return msbRetSome; }");
	}
	const fromJs = errorsFromJs(usage);
	for (const l of errorLines(usage.errorClasses, modules, fromJs)) lines.push(l);
	const glued: string[] = [];
	if (usage.callbacks.length > 0) {
		if (hasGlueModule(usage)) glued.push("msbCheck");
		else for (const l of failureLines(true)) lines.push(l);
	}
	if (fromJs && hasGlueModule(usage)) glued.push("msbSetRebuild");
	if (usage.entryObjects) {
		for (const v of usage.views) {
			glued.push(viewClassOf(v.name));
			glued.push(viewOfName(v.name));
		}
	}
	if (usage.awaitedCallbacks.length > 0) {
		glued.push("msbWaitNext");
		for (const key of waitKeysOf(usage.awaitedCallbacks)) glued.push(`msbWaited_${key}`);
	}
	for (const f of fns) if (f.closure != null) glued.push(f.name);
	if (glued.length > 0) {
		lines.push(`import { ${glued.join(", ")} } from "${callsModule}";`);
	}
	if (fromJs && hasGlueModule(usage)) lines.push("msbSetRebuild(msbRebuild);");
	if (usage.vecElements.length > 0) lines.push(ADOPT_VEC_MACRO);
	for (const k of usage.vecElements) {
		for (const l of vecFromLines(k)) lines.push(l);
	}
	if (usage.callbackSome) for (const l of RESULT_SOME_LINES) lines.push(l);
	for (const cb of usage.callbacks) {
		for (const l of callbackLines(cb)) lines.push(l);
	}
	for (const l of awaitedEnumCallbackLines(fns, modules)) lines.push(l);
	if (usage.keeps) for (const l of keptLines()) lines.push(l);
	for (const name of usage.resultImports) {
		for (const l of importLines(name, resultLettersOf(name), "v", false)) lines.push(l);
	}
	for (const letters of usage.resultSlots) {
		for (const l of slotPutLines(letters)) lines.push(l);
	}
	if (usage.typedClasses.length > 0) {
		for (const l of typedResultLines(usage.typedClasses)) lines.push(l);
	}
	if (usage.awaits) for (const l of importLines("msb_settle", "ii", "v", false)) lines.push(l);
	for (const f of fns) {
		const alias = f.closure != null ? f.name : aliasOf(f, usage.modules);
		if (f.awaits == true) {
			for (const l of awaitedLines(f, usage.modules)) lines.push(l);
			if (f.result != BoundaryKind.Void) {
				const take = awaitedTakeOf(f);
				for (const l of wrapperLines(take, `msbTake_${f.exportSymbol}`, usage.modules)) lines.push(l);
			}
		}
		for (const l of wrapperLines(f, alias, usage.modules)) lines.push(l);
	}
	if (usage.handles.length > 0) {
		const key = usage.handles[0];
		const at = key.indexOf("\n");
		const name = key.slice(at + 1);
		const first = name.startsWith(VEC_BOX)
			? name
			: `msbm${usage.modules.indexOf(key.slice(0, at))}_${name}`;
		for (const l of releaseLines(first)) lines.push(l);
		for (const k of usage.viewElements) {
			for (const l of viewLines(k)) lines.push(l);
		}
	}
	return lines;
}

function exportedSymbolsOf(
	fns: BoundaryFunction[],
	usage: EntryUsage,
): string[] {
	const exported = fns.map((f) => "_" + f.exportSymbol);
	for (const f of fns) {
		if (f.awaits == true && f.result != BoundaryKind.Void) exported.push(`_${f.exportSymbol}_take`);
	}
	if (usage.hasScalarSome) exported.push("_msb_ret_some");
	if (usage.handles.length > 0) exported.push("_msb_release");
	for (const k of usage.viewElements) {
		exported.push("_msb_vec_ptr_" + valueTypeOf(k));
		exported.push("_msb_vec_len_" + valueTypeOf(k));
	}
	const crosses = usage.callbacks.length > 0 || usage.calls.length > 0;
	if (crosses) exported.push("_msb_fail");
	if (errorsFromJs(usage)) {
		for (const n of ["reset", "i", "j", "d", "s"]) exported.push("_msb_exw_" + n);
	}
	for (const key of waitKeysOf(usage.calls.concat(usage.awaitedCallbacks))) {
		exported.push(`_msb_got_${key}`);
		exported.push(`_msb_lost_${key}`);
	}
	if (usage.copiesIn || crosses || errorsFromJs(usage)) {
		exported.push("_malloc");
		exported.push("_free");
	}
	exported.push("_MsMain");
	return exported;
}

function viewsOf(fns: BoundaryFunction[], calls: BoundaryCallback[], hierarchy: ObjectView[]): ObjectView[] {
	const views: ObjectView[] = [];
	const note = (name: string | null): void => {
		if (name == null || views.some((v) => v.name == name)) return;
		const known = hierarchy.find((h) => h.name == name);
		views.push({ name, parent: known == null ? null : known!.parent });
	};
	const noteObjects = (cb: BoundaryCallback): void => {
		note(cb.resultObject ?? null);
		if (cb.objects != null) for (const o of cb.objects!) note(o);
	};
	const noteCallback = (cb: BoundaryCallback): void => {
		noteObjects(cb);
		if (cb.closures != null) for (const k of cb.closures!) if (k != null) noteObjects(k!);
		if (cb.held != null && cb.held!.cls != "") note(cb.held!.cls);
	};
	for (const h of hierarchy) note(h.name);
	for (const f of fns) {
		if (f.result == BoundaryKind.Object) note(f.resultClass);
		for (const p of f.params) {
			note(p.object);
			if (p.callback != null) noteCallback(p.callback!);
		}
	}
	for (const cb of calls) noteCallback(cb);
	for (let i = 0; i < views.length; i += 1) note(views[i].parent);
	return views;
}

export const LEDGER_EXPORT = "_msb_ledger";

export function ledgerEntryLines(): string[] {
	return [
		"extern function msLedgerReport(): void;",
		'@exportName("msb_ledger")',
		"export function msb_ledger(): void { msLedgerReport(); }",
	];
}

export function wasmEntrySource(
	fns: BoundaryFunction[],
	importPathOf: (modulePath: string) => string,
	calls: BoundaryCallback[] = [],
	callsModule: string = `./${JS_CALLS_MODULE}`,
	callPaths: string[] = [],
	hierarchy: ObjectView[] = [],
	errorClasses: BoundaryErrorClass[] = [],
): WasmEntry {
	const views = viewsOf(fns, calls, hierarchy);
	const exported = fns.concat(trampolinesOf(calls));
	const usage = usageOf(exported, calls, views, errorClasses);
	return {
		source: entryLines(exported, usage, importPathOf, callsModule).join("\n") + "\n",
		jsCalls: hasGlueModule(usage)
			? jsCallsLines(calls, views, callPaths, importPathOf, usage.awaitedCallbacks).join("\n") + "\n"
			: "",
		exportedFunctions: exportedSymbolsOf(exported, usage),
		jsLibrary: jsLibraryOf(usage),
		runtimeMethods: runtimeMethodsOf(usage),
	};
}
