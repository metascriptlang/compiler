import { preludeFor, quoted, viewHelpers } from "./jsGlue";
import { JsCall, jsCallTarget } from "./jsCalls";
import {
	BoundaryKind,
	msTypeOf,
	scalarFacts,
	unwiredKind,
} from "./boundaryKinds";
import {
	BoundaryCallback,
	BoundaryEnum,
	BoundaryFunction,
	BoundaryLeaf,
	BoundaryMode,
	BoundaryParam,
	Manifest,
	MemberAccess,
	allocatesInWasm,
	awaitedStartOf,
	awaitedTakeOf,
	closureFunctionOf,
	closureKept,
	keptSymbolOf,
	fieldInWasmMemory,
	leafLetters,
	structResultInSlots,
	leafLiteral,
	writesBack,
	wholeTypedHeap,
	waitKeyOf,
	holdsJsObject,
	crossesJsObject,
	isRows,
	rowColumns,
	RowRole,
} from "./manifest";

export interface JsModuleBindings {
	modulePath: string;
	code: string;
}

export interface JsBindings {
	prelude: string;
	modules: JsModuleBindings[];
}

interface JsWrapper {
	lines: string[];
	bound: boolean;
}

export interface JsBindingOptions {
	checked: (bundleName: string) => boolean;
	dev?: boolean;
	jsCalls?: JsCall[];
	jsCallsChecked?: boolean;
	reachesJs?: (f: BoundaryFunction) => boolean;
}

function wireToJsValue(kind: BoundaryKind, expr: string): string {
	return match (kind) {
		BoundaryKind.Bool => `${expr} !== 0`,
		BoundaryKind.I8 => `(${expr} << 24) >> 24`,
		BoundaryKind.I16 => `(${expr} << 16) >> 16`,
		BoundaryKind.U8 => `${expr} & 255`,
		BoundaryKind.U16 => `${expr} & 65535`,
		BoundaryKind.U32 => `${expr} >>> 0`,
		BoundaryKind.U64 => `BigInt.asUintN(64, ${expr})`,
		BoundaryKind.I32
			| BoundaryKind.I64
			| BoundaryKind.F32
			| BoundaryKind.F64 => expr,
		BoundaryKind.Void
			| BoundaryKind.Callback
			| BoundaryKind.String
			| BoundaryKind.Struct
			| BoundaryKind.Vec
			| BoundaryKind.Span
			| BoundaryKind.Handle
			| BoundaryKind.Typed
			| BoundaryKind.Object => {
				unwiredKind(kind, "scalar conversion from the wasm side");
			},
	};
}

function jsValueToWire(kind: BoundaryKind, expr: string): string {
	return match (kind) {
		BoundaryKind.Bool => `(${expr} ? 1 : 0)`,
		BoundaryKind.I8
			| BoundaryKind.I16
			| BoundaryKind.I32
			| BoundaryKind.U8
			| BoundaryKind.U16
			| BoundaryKind.U32
			| BoundaryKind.I64
			| BoundaryKind.U64
			| BoundaryKind.F32
			| BoundaryKind.F64 => expr,
		BoundaryKind.Void
			| BoundaryKind.Callback
			| BoundaryKind.String
			| BoundaryKind.Struct
			| BoundaryKind.Vec
			| BoundaryKind.Span
			| BoundaryKind.Handle
			| BoundaryKind.Typed
			| BoundaryKind.Object => {
				unwiredKind(kind, "scalar conversion to the wasm side");
			},
	};
}

function elementArgs(kind: BoundaryKind): string {
	const facts = scalarFacts(kind, "value range");
	const range = facts.range == null
		? "null, null"
		: `${facts.range.low}, ${facts.range.high}`;
	return `${quoted(facts.jsType)}, ${range}, ${quoted(facts.msType)}`;
}

function valueCheck(
	kind: BoundaryKind,
	e: BoundaryEnum | null,
	expr: string,
	at: string,
): string {
	if (e != null) {
		return `__msbInt(${expr}, "number", ${e.low}, ${e.high}, ${quoted(e.name)}, ${at})`;
	}
	if (kind == BoundaryKind.String) return `__msbType(${expr}, "string", "string", ${at})`;
	const facts = scalarFacts(kind, "JS type check");
	const jsType = quoted(facts.jsType);
	const msType = quoted(facts.msType);
	if (facts.range == null) {
		return `__msbType(${expr}, ${jsType}, ${msType}, ${at})`;
	}
	if (facts.jsType == "bigint") {
		const signed = kind == BoundaryKind.I64;
		return `__msbWide(${expr}, ${signed}, ${msType}, ${at})`;
	}
	const { low, high } = facts.range;
	return `__msbInt(${expr}, ${jsType}, ${low}, ${high}, ${msType}, ${at})`;
}

function typedArrayOf(kind: BoundaryKind): string {
	return scalarFacts(kind, "typed array").typedArray;
}

function objectCheck(expr: string, at: string): string {
	return `__msbType(${expr}, "object", "object", ${at});`;
}

function elementsCheck(
	source: string,
	range: string,
	element: BoundaryKind,
	at: string,
): string {
	return `__msbElems(${source}, ${range}, ${elementArgs(element)}, ${at});`;
}

function rowTypeLabel(p: BoundaryParam): string {
	return p.element == BoundaryKind.String ? "string" : p.structName!;
}

function leafChecks(
	x: string,
	leaves: BoundaryLeaf[],
	ranged: boolean,
	at: (what: string) => string,
	label: string,
): string[] {
	const out: string[] = [];
	const seen: string[] = [];
	for (const leaf of leaves) {
		for (let d = 1; d < leaf.path.length; d += 1) {
			const prefix = leaf.path.slice(0, d).join(".");
			if (seen.includes(prefix)) continue;
			seen.push(prefix);
			const where = at(`${label} field '${prefix}'`);
			out.push(objectCheck(`${x}.${prefix}`, where));
		}
		const path = leaf.path.join(".");
		const where = at(`${label} field '${path}'`);
		const skip = leaf.nullable ? `if (${x}.${path} != null) ` : "";
		if (leaf.kind == BoundaryKind.String) {
			const value = `${x}.${path}`;
			const check = `__msbType(${value}, "string", "string", ${where});`;
			out.push(skip + check);
		} else {
			const e = ranged ? leaf.enumOf : null;
			const check = valueCheck(leaf.kind, e, `${x}.${path}`, where);
			out.push(skip + check + ";");
		}
	}
	return out;
}

function paramChecks(f: BoundaryFunction, from: int32 = 0): string[] {
	const out: string[] = [];
	for (let i = from; i < f.params.length; i += 1) {
		const p: BoundaryParam = f.params[i];
		const label = f.closure != null ? p.name : `parameter '${p.name}'`;
		const at = (what: string): string => `${quoted(f.name)}, ${quoted(what)}`;
		const cell = writesBack(p);
		const x = cell ? `a${i}[0][a${i}[1]]` : `a${i}`;
		if (cell) {
			const shape = quoted(`${modeOf(p)} ${typeLabelOf(p)} as [object, key]`);
			out.push(`__msbCell(a${i}, ${shape}, ${at(label)});`);
		}
		const ranged = p.mode != BoundaryMode.Out;
		const mark = out.length;
		match (p.kind) {
			BoundaryKind.String => {
				out.push(`__msbType(${x}, "string", "string", ${at(label)});`);
			}
			BoundaryKind.Callback => {
				out.push(`__msbType(${x}, "function", "function", ${at(label)});`);
			}
			BoundaryKind.Struct => {
				out.push(objectCheck(x, at(label)));
				for (const l of leafChecks(x, p.leaves, ranged, at, label)) out.push(l);
			}
			BoundaryKind.Vec => {
				if (isRows(p.kind, p.element)) {
					const type = quoted(`Vec<${rowTypeLabel(p)}>`);
					out.push(`__msbList(${x}, ${type}, ${at(label)});`);
					const each = at(`${label} element`);
					const inner: string[] = p.element == BoundaryKind.Struct
						? [objectCheck("e", each), ...leafChecks("e", p.leaves, ranged, at, `${label} element`)]
						: [`__msbType(e, "string", "string", ${each});`];
					out.push(`for (let k = 0; k < ${x}.length; k++) { const e = ${x}[k]; ${inner.join(" ")} }`);
				} else {
					const type = quoted(`Vec<${msTypeOf(p.element)}>`);
					const list = `__msbList(${x}, ${type}, ${at(label)})`;
					out.push(elementsCheck(list, `0, ${x}.length`, p.element, at(label)));
				}
			}
			BoundaryKind.Span => {
				const type = quoted(`Span<${msTypeOf(p.element)}>`);
				const base = `__msbSpan(${x}, ${type}, ${at(label)}).base`;
				const range = `${x}.off, ${x}.len`;
				out.push(elementsCheck(base, range, p.element, at(label)));
			}
			BoundaryKind.Handle => {
				const type = quoted(`Handle<${p.handle!}>`);
				out.push(`__msbHandle(${x}, ${type}, ${at(label)});`);
			}
			BoundaryKind.Object => {
				out.push(`__msbObj(${x}, ${quoted(p.object!)}, ${at(label)});`);
			}
			_ => {
				const e = ranged ? p.enumOf : null;
				out.push(valueCheck(p.kind, e, x, at(label)) + ";");
			}
		}
		if (p.nullable) {
			for (let k = mark; k < out.length; k += 1) {
				out[k] = `if (${x} != null) ${out[k]}`;
			}
		}
	}
	return out;
}

function modeOf(p: BoundaryParam): string {
	return p.mode == BoundaryMode.Out ? "out" : "ref";
}

function typeLabelOf(p: BoundaryParam): string {
	const t = p.structName != null
		? p.structName!
		: p.enumOf != null
		? p.enumOf!.name
		: p.kind == BoundaryKind.String
		? "string"
		: msTypeOf(p.kind);
	return p.nullable ? `${t} | null` : t;
}

function guarded(flag: string, expr: string): string {
	return flag == "" ? expr : `${flag} !== 0 ? ${expr} : null`;
}

function anyOf(a: string, b: string): string {
	return a == "" ? b : b == "" ? a : `${a} || ${b}`;
}

function vecOut(ptr: string, len: string, element: BoundaryKind): string {
	const bool = element == BoundaryKind.Bool;
	return `__msbVecOut(${ptr}, ${len}, ${typedArrayOf(element)}, ${bool})`;
}

function copiesSpan(cb: BoundaryCallback, i: int32): boolean {
	return cb.params[i] == BoundaryKind.Span && cb.elements[i] == BoundaryKind.Bool;
}

function callbackSharesCopies(cb: BoundaryCallback): boolean {
	let spans = 0;
	let written = false;
	for (let i = 0; i < cb.params.length; i += 1) {
		if (!copiesSpan(cb, i)) continue;
		spans += 1;
		if (cb.modes[i] == BoundaryMode.Shared) written = true;
	}
	return spans >= 2 && written;
}

interface WireRead {
	names: string;
	value: string;
	width: int32;
}

function wireRead(kind: BoundaryKind, nullable: boolean, w: int32, held: boolean = false): WireRead {
	const flag = nullable ? `x${w}` : "";
	const at = nullable ? w + 1 : w;
	const prefix = nullable ? `${flag}, ` : "";
	if (held) {
		return { names: `${prefix}x${at}`, value: guarded(flag, `__msb.obj(x${at})`), width: at + 1 - w };
	}
	if (kind == BoundaryKind.String) {
		return {
			names: `${prefix}x${at}, x${at + 1}`,
			value: guarded(flag, `__msbDec(x${at}, x${at + 1})`),
			width: at + 2 - w,
		};
	}
	return {
		names: `${prefix}x${at}`,
		value: guarded(flag, wireToJsValue(kind, `x${at}`)),
		width: at + 1 - w,
	};
}

function lentWhile(statements: string): string {
	return `__msb.lent += 1; try { ${statements} } finally { __msb.lent -= 1; }`;
}

function resultCheck(cb: BoundaryCallback, expr: string, at: string): string {
	if (cb.resultObject == null) return valueCheck(cb.result, cb.resultEnum, expr, at);
	return `__msbObj(${expr}, ${quoted(cb.resultObject!)}, ${at})`;
}

function resultWire(cb: BoundaryCallback, expr: string): string {
	return cb.resultObject == null ? jsValueToWire(cb.result, expr) : `__msb.hold(${expr})`;
}

interface LentSite {
	prefix: string;
	jsName: string;
	lends: string;
	ends: string;
	kept: string;
}

function adapterOf(
	cb: BoundaryCallback,
	target: string,
	resultAt: string | null,
	site: LentSite | null = null,
): string {
	const names: string[] = [];
	const args: string[] = [];
	let views = "";
	let writesBack = "";
	const shared = callbackSharesCopies(cb);
	const ranges: string[] = [];
	let viewed = false;
	const nullable = cb.resultNullable == true;
	const awaited = cb.resultAwaited == true;
	if (nullable || awaited) names.push("x0");
	let w = nullable || awaited ? 1 : 0;
	for (let i = 0; i < cb.params.length; i += 1) {
		const lent = cb.closures == null ? null : cb.closures![i];
		if (lent != null) {
			if (site == null) throw new Error("internal: a closure parameter reaches an adapter that is not a JS call");
			const inner: string[] = [];
			for (let k = 0; k < lent!.params.length; k += 1) inner.push(`b${k}`);
			if (closureKept(cb, i)) {
				const dropped = `'${site.jsName}' used a function after wasm dropped its last reference to it`;
				const made = `(k) => (${inner.join(", ")}) => { if (!k.on) throw new Error(${quoted(dropped)}); return ${site.kept}_${i}(${["x" + w, ...inner].join(", ")}); }`;
				names.push(`x${w}`);
				args.push(`__msb.fn(x${w}, ${made})`);
				w += 1;
				continue;
			}
			const refusal = `'${site.jsName}' used the closure it was given after the call returned: a closure is lent to a JS function for the call only`;
			const at = `${site.prefix}_${i}`;
			site.lends += `const k${i} = { on: true }; const c${i} = (${inner.join(", ")}) => { if (!k${i}.on) throw new Error(${quoted(refusal)}); return ${at}(${["a[" + w + "]", ...inner].join(", ")}); }; `;
			site.ends += `k${i}.on = false; `;
			names.push(`x${w}`);
			args.push(`c${i}`);
			w += 1;
			continue;
		}
		if (cb.params[i] != BoundaryKind.Span) {
			const held = cb.objects != null && cb.objects![i] != null;
			const read = wireRead(cb.params[i], cb.nullables[i], w, held);
			names.push(read.names);
			args.push(read.value);
			w += read.width;
			continue;
		}
		const at = cb.nullables[i] ? w + 1 : w;
		if (cb.nullables[i]) names.push(`x${w}, x${at}, x${at + 1}`);
		else names.push(`x${at}, x${at + 1}`);
		const t = typedArrayOf(cb.elements[i]);
		const written = cb.modes[i] == BoundaryMode.Shared;
		const ptr = `x${at} >>> 0`;
		const len = `x${at + 1}`;
		if (!copiesSpan(cb, i)) {
			viewed = true;
			const view = `new ${t}(__msbMod.HEAPU8.buffer, ${ptr}, ${len})`;
			views += `const s${i} = { base: ${view}, off: 0, len: ${len} }; `;
			args.push(`s${i}`);
		} else if (shared) {
			const v = `vs[${ranges.length}]`;
			ranges.push(`[${ptr}, ${len}, ${t}, true]`);
			if (written) {
				const dest = `${v}.base, ${v}.off`;
				writesBack += `__msbCopyTo(${ptr}, ${dest}, ${len}, ${t}); `;
			}
			args.push(v);
		} else {
			const base = vecOut(ptr, len, cb.elements[i]);
			views += `const s${i} = { base: ${base}, off: 0, len: ${len} }; `;
			if (written) {
				writesBack += `__msbCopyTo(${ptr}, s${i}.base, 0, ${len}, ${t}); `;
			}
			args.push(`s${i}`);
		}
		w = at + 2;
	}
	if (shared) views = `const vs = __msbVecViews([${ranges.join(", ")}]); ${views}`;
	let call = `${target}(${args.join(", ")})`;
	const isVoid = cb.result == BoundaryKind.Void && !awaited;
	const checked = resultAt != null && cb.result != BoundaryKind.Void;
	if (checked && !nullable && !awaited) call = resultCheck(cb, call, resultAt!);
	const isString = cb.result == BoundaryKind.String;
	const late = isString || nullable || awaited;
	const returned = isVoid || late ? "" : resultWire(cb, call);
	let body = isVoid ? `${call};` : late ? `r = ${call};` : `return ${returned};`;
	if (viewed) {
		views += "const mb = __msbMod.HEAPU8.buffer; ";
		body = isVoid || late
			? `${body} __msb.fresh(mb);`
			: `const r = ${returned}; __msb.fresh(mb); return r;`;
	}
	let tail = "";
	if (awaited) {
		const wires = waitWires(cb, checked ? resultAt : null);
		tail = `__msb.wait(x0, r, ${quoted(waitKeyOf(cb))}, ${wires});`;
	} else if (late) {
		const some = checked && nullable ? resultCheck(cb, "r", resultAt!) : "r";
		const sent = isString ? `__msbEncOwned(${some})` : resultWire(cb, some);
		const absent = cb.signature.startsWith("j") ? "0n" : "0";
		tail = nullable
			? `if (r == null) { __msbMod.HEAPU8[x0 >>> 0] = 0; return ${absent}; } `
				+ `const v = ${sent}; __msbMod.HEAPU8[x0 >>> 0] = 1; return v;`
			: `return ${sent};`;
	}
	const params = names.join(", ");
	if (views != "") {
		const inner = writesBack != ""
			? `${views}try { ${body} } finally { ${writesBack}}`
			: `${views}${body}`;
		if (late) return `(${params}) => { let r; ${lentWhile(inner)} ${tail} }`;
		return `(${params}) => { ${lentWhile(inner)} }`;
	}
	if (isVoid) return `(${params}) => { ${call}; }`;
	if (nullable || awaited) return `(${params}) => { const r = ${call}; ${tail} }`;
	if (isString) return `(${params}) => __msbEncOwned(${call})`;
	return `(${params}) => ${returned}`;
}

function jsCallAdapterOf(c: JsCall, index: int32, resultAt: string | null): string {
	const site: LentSite = { prefix: `__msbFn${index}`, jsName: c.name, lends: "", ends: "", kept: `__msbFnK${index}` };
	const core = adapterOf(c.callback, jsCallTarget(c), resultAt, site);
	if (site.lends == "") return core;
	return `(...a) => { ${site.lends}try { return (${core})(...a); } finally { ${site.ends}} }`;
}

function waitWires(cb: BoundaryCallback, at: string | null): string {
	if (cb.result == BoundaryKind.Void) return "() => []";
	const nullable = cb.resultNullable == true;
	const v = at != null ? resultCheck(cb, "v", at!) : "v";
	if (cb.result == BoundaryKind.String) {
		const some = `const b = __msbEncOwned(${v}); return [${nullable ? "1, " : ""}b, __msbLen];`;
		return nullable ? `(v) => { if (v == null) return [0, 0, 0]; ${some} }` : `(v) => { ${some} }`;
	}
	const wire = resultWire(cb, v);
	if (!nullable) return `(v) => [${wire}]`;
	return `(v) => v == null ? [0, ${scalarFacts(cb.result, "zero").jsZero}] : [1, ${wire}]`;
}

function forwardsUnchanged(
	cb: BoundaryCallback,
	adapter: string,
	target: string,
): boolean {
	const names: string[] = [];
	for (let i = 0; i < cb.params.length; i += 1) names.push(`x${i}`);
	const list = names.join(", ");
	const call = `${target}(${list})`;
	return adapter == `(${list}) => ${call}`
		|| adapter == `(${list}) => { ${call}; }`;
}

function leafAt(base: string, leaf: BoundaryLeaf): string {
	return leaf.path.length == 0 ? base : `${base}.${leaf.path.join(".")}`;
}

function rowsTaker(f: BoundaryFunction): string {
	const columns = rowColumns(f.resultLeaves);
	const names: string[] = [];
	const reads: string[] = [];
	for (let k = 0; k < columns.length; k += 1) {
		names.push(`x${2 * k}`);
		names.push(`x${2 * k + 1}`);
		reads.push(`c${k} = ${vecOut(`x${2 * k} >>> 0`, `x${2 * k + 1}`, columns[k].kind)}`);
	}
	const values: string[] = [];
	let at = 0;
	for (const leaf of f.resultLeaves) {
		const flag = leaf.nullable ? `c${at++}` : "";
		let value = "";
		if (leaf.kind == BoundaryKind.String) {
			value = `__msbDec(c${at}[i], c${at + 1}[i])`;
			at += 2;
		} else {
			value = `c${at}[i]`;
			at += 1;
		}
		values.push(flag == "" ? value : `${flag}[i] !== 0 ? ${value} : null`);
	}
	const row = f.resultElement == BoundaryKind.String
		? values[0]
		: leafLiteral(f.resultLeaves, values, 0);
	const loop = `for (let i = 0; i < c0.length; i++) o.push(${row});`;
	return `(${names.join(", ")}) => { const ${reads.join(", ")}; const o = []; ${loop} r = o; }`;
}

function takerOf(f: BoundaryFunction): string {
	if (f.result == BoundaryKind.Object) return "(x) => { r = __msb.obj(x); }";
	if (f.result == BoundaryKind.String) {
		return "(p, n) => { r = __msbDec(p >>> 0, n); }";
	}
	if (f.result == BoundaryKind.Vec && isRows(f.result, f.resultElement)) {
		return rowsTaker(f);
	}
	if (f.result == BoundaryKind.Vec) {
		return `(p, n) => { r = ${vecOut("p >>> 0", "n", f.resultElement)}; }`;
	}
	if (f.result == BoundaryKind.Typed) {
		const bytes = "__msbMod.HEAPU8.slice(q, q + n).buffer";
		const copy = `new globalThis.${f.resultClass}(${bytes}, o, k)`;
		const heap = wholeTypedHeap(f);
		if (heap == null) return `(p, n, o, k) => { const q = p >>> 0; r = ${copy}; }`;
		const shift = heap!.heapShift;
		const whole = shift == 0 ? "o === 0 && n === k" : `o === 0 && n === k << ${shift} && (q & ${(1 << shift) - 1}) === 0`;
		const at = shift == 0 ? "q" : `q >>> ${shift}`;
		return `(p, n, o, k) => { const q = p >>> 0; r = ${whole} ? __msbMod.${heap!.heap}.slice(${at}, (${at}) + k) : ${copy}; }`;
	}
	const names: string[] = [];
	const values: string[] = [];
	let w = 0;
	for (const leaf of f.resultLeaves) {
		const read = wireRead(leaf.kind, leaf.nullable, w);
		names.push(read.names);
		values.push(read.value);
		w += read.width;
	}
	const literal = leafLiteral(f.resultLeaves, values, 0);
	return `(${names.join(", ")}) => { r = ${literal}; }`;
}

function slotRead(letter: string, k: int32): string {
	if (letter == "j") return `__msbMod.HEAP64[(rp >> 3) + ${k}]`;
	if (letter == "d") return `__msbMod.HEAPF64[(rp >> 3) + ${k}]`;
	if (letter == "f") return `__msbMod.HEAPF32[(rp >> 2) + ${2 * k}]`;
	return `__msbMod.HEAP32[(rp >> 2) + ${2 * k}]`;
}

function slotsToResult(f: BoundaryFunction): string {
	const letters = leafLetters(f.resultLeaves);
	const wires: string[] = [];
	for (let k = 0; k < letters.length; k += 1) {
		wires.push(`x${k} = ${slotRead(letters.slice(k, k + 1), k)}`);
	}
	const values: string[] = [];
	let w = 0;
	for (const leaf of f.resultLeaves) {
		const read = wireRead(leaf.kind, leaf.nullable, w);
		values.push(read.value);
		w += read.width;
	}
	return `{ const ${wires.join(", ")}; r = ${leafLiteral(f.resultLeaves, values, 0)}; }`;
}

function cellTaker(p: BoundaryParam, i: int32): string {
	if (p.kind != BoundaryKind.Struct) {
		const read = wireRead(p.kind, p.nullable, 0);
		return `(${read.names}) => { w${i} = ${read.value}; }`;
	}
	const names: string[] = p.nullable ? ["x0"] : [];
	const values: string[] = [];
	let w = p.nullable ? 1 : 0;
	for (const leaf of p.leaves) {
		const read = wireRead(leaf.kind, leaf.nullable, w);
		names.push(read.names);
		values.push(read.value);
		w += read.width;
	}
	const literal = leafLiteral(p.leaves, values, 0);
	const value = p.nullable ? `x0 !== 0 ? ${literal} : null` : literal;
	return `(${names.join(", ")}) => { w${i} = ${value}; }`;
}

function aliasGuard(f: BoundaryFunction): string | null {
	const cells: string[] = [];
	const views: string[] = [];
	for (let i = 0; i < f.params.length; i += 1) {
		const p = f.params[i];
		const label = quoted(`parameter '${p.name}'`);
		if (writesBack(p)) cells.push(`[a${i}, ${label}]`);
		if (p.kind == BoundaryKind.Span) {
			views.push(`[a${i}.base, a${i}.off, a${i}.len, ${label}]`);
		}
	}
	if (cells.length == 0 || cells.length + views.length < 2) return null;
	return `__msbAliased([${cells.join(", ")}], [${views.join(", ")}], ${quoted(f.name)});`;
}

function heldMessage(f: BoundaryFunction): string | null {
	const p = f.params.find(writesBack);
	if (p == null) return null;
	return `a kept callback was called while '${f.name}' holds a copy of its `
		+ `${modeOf(p)} parameter '${p.name}', so JS would see the variable as it `
		+ "was before the call and a write to it would be lost: call the callback "
		+ "from a function without ref or out parameters";
}

function afterCall(body: string[], afters: string[]): string[] {
	const n = afters.length;
	const out: string[] = [];
	for (let k = 0; k < n; k += 1) out.push("\t".repeat(k) + "try {");
	for (const l of body) out.push("\t".repeat(n) + l);
	for (let k = n - 1; k >= 0; k -= 1) {
		out.push("\t".repeat(k) + "} finally {");
		out.push("\t".repeat(k + 1) + afters[k]);
		out.push("\t".repeat(k) + "}");
	}
	return out;
}

function functionSharesViews(f: BoundaryFunction): boolean {
	let views = 0;
	let written = false;
	for (const p of f.params) {
		if (isRows(p.kind, p.element)) continue;
		if (p.kind == BoundaryKind.Vec || p.kind == BoundaryKind.Span) views += 1;
		if (p.kind == BoundaryKind.Span && p.mode == BoundaryMode.Shared) {
			written = true;
		}
	}
	return views >= 2 && written;
}

function scalarArg(kind: BoundaryKind, expr: string, absent: string): string {
	const wire = jsValueToWire(kind, expr);
	if (absent == "") return wire;
	return `${absent} ? ${scalarFacts(kind, "zero").jsZero} : ${wire}`;
}

function declared(encoded: string[], wasmOwns: boolean): string {
	return (wasmOwns ? encoded.concat(["sent = false"]) : encoded).join(", ");
}

function fieldWrapperLines(f: BoundaryFunction, bundleName: string, kind: BoundaryKind, checked: boolean): JsWrapper {
	const facts = scalarFacts(kind, "wasm heap view");
	const offset = `${bundleName}$at`;
	const index = facts.heapShift == 0 ? `p0 + ${offset}` : `(p0 + ${offset}) >> ${facts.heapShift}`;
	const cell = `__msbMod.${facts.heap}[${index}]`;
	const reads = f.member!.access == MemberAccess.Get;
	const bool = kind == BoundaryKind.Bool;
	const out = [`let ${offset} = -1;`, `const ${bundleName} = function ${bundleName}(${reads ? "a0" : "a0, a1"}) {`];
	if (checked) {
		for (const c of paramChecks(f)) out.push(`	${c}`);
	}
	out.push("	if (__msb.lent !== 0) __msb.enter();");
	out.push("	const p0 = __msb.at(a0.ptr);");
	out.push(`	if (${offset} < 0) ${offset} = __msbMod._${f.exportSymbol}(p0);`);
	if (reads) out.push(bool ? `	return ${cell} !== 0;` : `	return ${cell};`);
	else out.push(bool ? `	${cell} = a1 ? 1 : 0;` : `	${cell} = a1;`);
	out.push("};");
	return { lines: out, bound: true };
}

function wrapperLines(
	f: BoundaryFunction,
	bundleName: string,
	checked: boolean,
	dev: boolean,
	keeps: boolean,
	proxies: string[],
): JsWrapper {
	const field = fieldInWasmMemory(f);
	if (field != BoundaryKind.Void) return fieldWrapperLines(f, bundleName, field, checked);
	const cleanup: string[] = [];
	const copyBacks: string[] = [];
	const backRanges: string[] = [];
	const lines: string[] = [];
	const encoded: string[] = [];
	const encodes: string[] = [];
	const sigs: string[] = [];
	const argList: string[] = [];
	let wasmOwns = false;
	const runsNoJs = !keeps && !f.params.some((p) => p.kind == BoundaryKind.Callback);
	const shared = functionSharesViews(f);
	const sharedNames: string[] = [];
	const sharedViews: string[] = [];
	const encode = (
		name: string,
		expr: string,
		fn: string,
		adopted: boolean,
		absent: string,
	): void => {
		if (adopted) wasmOwns = true;
		encoded.push(name);
		encoded.push(`${name}n`);
		cleanup.push(
			adopted
				? `if (${name} && !sent) __msbMod._free(${name});`
				: `if (${name}) __msbFree(${name});`,
		);
		if (absent == "") {
			encodes.push(`		${name} = ${fn}(${expr}); ${name}n = __msbLen;`);
		} else {
			encodes.push(`		${name} = ${absent} ? 0 : ${fn}(${expr}); ${name}n = ${name} ? __msbLen : 0;`);
		}
		argList.push(`${name}, ${name}n`);
	};
	const encodeView = (
		name: string,
		view: string,
		absent: string,
		role: string,
		label: string,
	): void => {
		if (!shared) {
			encode(name, view, "__msbCopyIn", false, absent);
			return;
		}
		encoded.push(name);
		sharedNames.push(name);
		const entry = `${view}, ${quoted(role)}, ${quoted(label)}`;
		if (absent == "") {
			sharedViews.push(`[${entry}]`);
			argList.push(`${name}[0], ${name}[1]`);
		} else {
			sharedViews.push(`${absent} ? null : [${entry}]`);
			argList.push(`${name} ? ${name}[0] : 0, ${name} ? ${name}[1] : 0`);
		}
	};
	const encodeRows = (i: int32, p: BoundaryParam, x: string): void => {
		const rows = `r${i}`;
		encodes.push(`\t\tconst ${rows} = ${p.nullable ? `${x} ?? []` : x};`);
		const columns = rowColumns(p.leaves);
		for (let k = 0; k < columns.length; k += 1) {
			const col = columns[k];
			const leaf = p.leaves[col.leaf];
			const le = leafAt("e", leaf);
			const names = `${i}_${k}`;
			let array = `q${names}`;
			if (col.role == RowRole.Flag) {
				encodes.push(`\t\tconst ${array} = ${rows}.map((e) => ${le} == null ? 0 : 1);`);
			} else if (col.role == RowRole.Value) {
				const zero = scalarFacts(col.kind, "zero").jsZero;
				const value = leaf.nullable ? `${le} == null ? ${zero} : ${le}` : le;
				encodes.push(`\t\tconst ${array} = ${rows}.map((e) => ${value});`);
			} else if (col.role == RowRole.Ptr) {
				const table = `s${i}_${col.leaf}`;
				const lens = `l${i}_${col.leaf}`;
				encoded.push(table);
				cleanup.push(`if (${table} && !sent) for (const q of ${table}) if (q) __msbMod._free(q);`);
				const absent = leaf.nullable ? `if (v == null) { ${table}.push(0); ${lens}.push(0); } else ` : "";
				const put = `{ ${table}.push(__msbEncOwned(v)); ${lens}.push(__msbLen); }`;
				encodes.push(`\t\t${table} = []; const ${lens} = [];`);
				encodes.push(`\t\tfor (const e of ${rows}) { const v = ${le}; ${absent}${put} }`);
				array = table;
			} else {
				array = `l${i}_${col.leaf}`;
			}
			const view = `${array}, 0, ${array}.length, ${typedArrayOf(col.kind)}`;
			encode(`e${names}`, view, "__msbCopyInOwned", true, "");
		}
	};
	const cellTakers: string[] = [];
	const writes: string[] = [];
	const holds: string[] = [];
	const aliased = aliasGuard(f);
	if (aliased != null) lines.push(`\t${aliased}`);
	for (let i = 0; i < f.params.length; i += 1) {
		const p: BoundaryParam = f.params[i];
		sigs.push(`a${i}`);
		const x = writesBack(p) ? `v${i}` : `a${i}`;
		if (writesBack(p)) {
			lines.push(`\tconst v${i} = a${i}[0][a${i}[1]];`);
			lines.push(`\tlet w${i};`);
			cellTakers.push(cellTaker(p, i));
			writes.push(`a${i}[0][a${i}[1]] = w${i};`);
		}
		const own = p.nullable ? `${x} == null` : "";
		if (p.nullable) argList.push(`${own} ? 0 : 1`);
		match (p.kind) {
			BoundaryKind.String => {
				encode(`e${i}`, x, "__msbEncOwned", true, own);
			}
			BoundaryKind.Callback => {
				let resultAt: string | null = null;
				if (checked) {
					const what = quoted(`result of callback '${p.name}'`);
					resultAt = `${quoted(f.name)}, ${what}`;
				}
				const target = `a${i}`;
				const adapter = adapterOf(p.callback!, target, resultAt);
				const pushed = forwardsUnchanged(p.callback!, adapter, target)
					? target
					: adapter;
				if (p.mode == BoundaryMode.Kept) {
					wasmOwns = true;
					const tag = dev ? `, ${quoted(p.keptLabel!)}` : "";
					lines.push(`\tconst id${i} = __msb.push(${pushed}${tag});`);
					cleanup.push(`if (!sent) __msb.pop(id${i});`);
				} else {
					lines.push(`\tconst id${i} = __msb.push(${pushed});`);
					cleanup.push(`__msb.pop(id${i});`);
				}
				argList.push(`id${i}`);
			}
			BoundaryKind.Struct => {
				for (let j = 0; j < p.leaves.length; j += 1) {
					const leaf = p.leaves[j];
					const expr = `${x}.${leaf.path.join(".")}`;
					const absent = anyOf(own, leaf.nullable ? `${expr} == null` : "");
					if (leaf.nullable) argList.push(`${absent} ? 0 : 1`);
					if (leaf.kind == BoundaryKind.String) {
						encode(`e${i}_${j}`, expr, "__msbEncOwned", true, absent);
					} else {
						argList.push(scalarArg(leaf.kind, expr, absent));
					}
				}
			}
			BoundaryKind.Vec => {
				if (isRows(p.kind, p.element)) {
					encodeRows(i, p, x);
				} else {
					const view = `a${i}, 0, a${i}.length, ${typedArrayOf(p.element)}`;
					if (shared) {
						const entry = `${view}, "copy", ${quoted(`parameter '${p.name}'`)}`;
						encoded.push(`c${i}`);
						sharedNames.push(`c${i}`);
						sharedViews.push(own == "" ? `[${entry}]` : `${own} ? null : [${entry}]`);
					}
					encode(`e${i}`, view, "__msbCopyInOwned", true, own);
				}
			}
			BoundaryKind.Span => {
				const array = typedArrayOf(p.element);
				const view = `a${i}.base, a${i}.off, a${i}.len, ${array}`;
				const written = p.mode == BoundaryMode.Shared;
				if (written) {
					const bool = p.element == BoundaryKind.Bool;
					const at = shared ? `e${i}[0]` : `e${i}`;
					copyBacks.push(`__msbCopyBack(${at}, ${view}, ${bool});`);
					backRanges.push(`__msbRangeErr(a${i}.base, a${i}.off, a${i}.len)`);
				}
				const role = written ? "write" : "read";
				encodeView(`e${i}`, view, "", role, `parameter '${p.name}'`);
			}
			BoundaryKind.Handle => {
				if (runsNoJs) {
					lines.push(`\tconst p${i} = __msb.at(a${i}.ptr);`);
				} else {
					lines.push(`\tlet l${i} = null;`);
					encodes.push(`\t\tconst p${i} = __msb.lend(a${i}.ptr); l${i} = a${i}.ptr;`);
					cleanup.push(`if (l${i} !== null) __msb.unlend(l${i});`);
				}
				argList.push(`p${i}`);
			}
			BoundaryKind.Object => {
				const id = own == "" ? `__msb.hold(${x})` : `${own} ? 0 : __msb.hold(${x})`;
				holds.push(`const o${i} = ${id}; `);
				argList.push(`o${i}`);
			}
			_ => {
				argList.push(scalarArg(p.kind, x, own));
			}
		}
	}
	if (shared) {
		lines.push("	const hb = [];");
		const names = sharedNames.join(", ");
		const views = sharedViews.join(", ");
		encodes.push(
			`\t\t[${names}] = __msbCopyInViews([${views}], hb, ${quoted(f.name)});`,
		);
		cleanup.push("for (const q of hb) __msbFree(q);");
	}
	if (keeps && f.params.some((p) => p.kind == BoundaryKind.Span)) {
		lines.push(`\tconst span = __msb.span; __msb.span = ${quoted(f.name)};`);
		cleanup.push("__msb.span = span;");
	}
	const held = keeps ? heldMessage(f) : null;
	if (held != null) {
		lines.push(`\tconst cell = __msb.cell; __msb.cell = ${quoted(held!)};`);
		cleanup.push("__msb.cell = cell;");
	}
	const sig = sigs.join(", ");
	const slots = structResultInSlots(f);
	if (slots) {
		encoded.push("rp");
		encodes.push(`\t\trp = __msbAlloc(${8 * leafLetters(f.resultLeaves).length});`);
		cleanup.push("if (rp) __msbFree(rp);");
	}
	const wasmArgs = slots ? ["rp", ...argList] : argList;
	const call = `__msbMod._${f.exportSymbol}(${wasmArgs.join(", ")})`;
	const guardedCall = (target: string): string => {
		return `${holds.join("")}try { ${target}${call}; } catch (e) { throw __msb.die(e); }`;
	};
	const takers: string[] = [];
	const body: string[] = match (f.result) {
		BoundaryKind.Void => [guardedCall(""), ...writes, "if (__msb.dirty) __msb.leave();"],
		BoundaryKind.String
			| BoundaryKind.Struct
			| BoundaryKind.Vec
			| BoundaryKind.Typed
			| BoundaryKind.Object => {
			lines.push(f.resultNullable ? "	let r = null;" : "	let r;");
			if (!slots) takers.push(takerOf(f));
			const flagged = slots && f.resultNullable;
			const head = flagged ? ["let v;", guardedCall("v = ")] : [guardedCall("")];
			const read = !slots ? [] : flagged ? [`if (v !== 0) ${slotsToResult(f)}`] : [slotsToResult(f)];
			[...head, ...writes, "if (__msb.dirty) __msb.leave();", ...read, "return r;"]
		},
		_ => {
			const keep = [
				"let v;",
				guardedCall("v = "),
				...writes,
				"if (__msb.dirty) __msb.leave();",
			];
			if (f.result == BoundaryKind.Handle) {
				const type = quoted(`Handle<${f.resultHandle!}>`);
				const label = quoted(dev ? f.resultLabel : "");
				const element = f.resultElement;
				const vec = element == BoundaryKind.Void ? "" : `, `
					+ `[${quoted(msTypeOf(element))}, ${typedArrayOf(element)}]`;
				const cls = proxies.includes(f.resultClass)
					? `, null, ${proxyName(f.resultClass)}`
					: "";
				keep.push(`return { ptr: __msb.own(v, ${type}, ${label}${vec}${cls}) };`);
			} else if (f.resultNullable) {
				keep.push(
					"return __msbMod._msb_ret_some() !== 0 ? "
						+ `${wireToJsValue(f.result, "v")} : null;`,
				);
			} else {
				keep.push(`return ${wireToJsValue(f.result, "v")};`);
			}
			keep
		},
	};
	for (let k = cellTakers.length - 1; k >= 0; k -= 1) takers.push(cellTakers[k]);
	if (takers.length > 0) {
		lines.push(`	const d = __msb.takes.push(${takers.join(", ")}) - ${takers.length};`);
		cleanup.push("if (__msb.takes.length > d) __msb.takes.length = d;");
	}
	const viewed = f.params.some((p) => {
		return p.kind == BoundaryKind.Vec || p.kind == BoundaryKind.Span;
	}) && !f.params.some((p) => p.kind == BoundaryKind.Handle);
	const bound = cleanup.length == 0 || viewed;
	const out = [bound ? `const ${bundleName} = function ${bundleName}(${sig}) {` : `function ${bundleName}(${sig}) {`];
	if (checked) {
		for (const c of paramChecks(f)) out.push(`	${c}`);
	}
	out.push("	if (__msb.lent !== 0) __msb.enter();");
	if (cleanup.length == 0) {
		for (const l of lines) out.push(l);
		for (const l of body) out.push(`	${l}`);
	} else if (viewed) {
		const tail = body[body.length - 1].startsWith("return ")
			? body.pop()!
			: "";
		if (body[0] == "let v;") lines.push(`	${body.shift()!}`);
		for (const l of lines) out.push(l);
		out.push(`\tlet ${declared(encoded, wasmOwns)};`);
		if (copyBacks.length > 0) out.push("	let ran = false;");
		out.push("	let thrown = null, failed = false;");
		out.push("	const mark = __msbTop;");
		out.push("	try {");
		for (const l of encodes) out.push(l);
		if (wasmOwns) out.push("		sent = true;");
		if (copyBacks.length > 0) out.push("		ran = true;");
		for (const l of body) out.push(`		${l}`);
		out.push("	} catch (e) { thrown = e; failed = true; }");
		if (copyBacks.length > 0) {
			out.push("	if (ran) {");
			for (let k = copyBacks.length - 1; k >= 0; k -= 1) {
				out.push(`		const bad${k} = ${backRanges[k]};`);
				out.push(`		if (bad${k} === null) ${copyBacks[k]}`);
				out.push(`		else { thrown = bad${k}; failed = true; }`);
			}
			out.push("	}");
		}
		out.push("	__msbTop = mark;");
		for (const c of cleanup) out.push(`	${c}`);
		out.push("	if (failed) throw thrown;");
		if (tail != "") out.push(`	${tail}`);
	} else {
		for (const l of lines) out.push(l);
		if (encoded.length > 0 || wasmOwns) out.push(`\tlet ${declared(encoded, wasmOwns)};`);
		if (encoded.length > 0) out.push("	const mark = __msbTop;");
		out.push("	try {");
		for (const l of encodes) out.push(l);
		if (wasmOwns) out.push("		sent = true;");
		for (const l of afterCall(body, copyBacks)) out.push(`		${l}`);
		out.push("	} finally {");
		if (encoded.length > 0) out.push("		__msbTop = mark;");
		for (const c of cleanup) out.push(`		${c}`);
		out.push("	}");
	}
	out.push(bound ? "};" : "}");
	return { lines: out, bound };
}

function proxyName(classKey: string): string {
	return `__msbRef$${classKey}`;
}

function accessorLine(f: BoundaryFunction, name: string, args: string[], call: string, guard: string): string {
	if (f.member!.property.startsWith("get_")) return `\tget ${name}() { return ${call}; }`;
	return `\tset ${name}(${args.join(", ")}) { ${guard}${call}; }`;
}

function proxyClassLines(
	classKey: string,
	fns: BoundaryFunction[],
	bundleNameOf: (f: BoundaryFunction) => string,
	checked: boolean,
): string[] {
	const name = proxyName(classKey);
	const out = [`class ${name} {`, "\tconstructor(r) { this[__msbSelf] = r; Object.preventExtensions(this); }"];
	for (const f of fns) {
		if (f.member == null || f.member!.classKey != classKey) continue;
		const m = f.member!;
		const args: string[] = [];
		for (let i = 1; i < f.params.length; i += 1) args.push(`a${i}`);
		const call = `${bundleNameOf(f)}(${["{ ptr: this[__msbSelf] }", ...args].join(", ")})`;
		const guard = checked ? paramChecks(f, 1).map((c) => `${c} `).join("") : "";
		const line = m.accessor != null ? accessorLine(f, m.accessor!, args, call, guard) : match (m.access) {
			MemberAccess.Call => `\t${m.jsName}(${args.join(", ")}) { ${guard}return ${call}; }`,
			MemberAccess.Get => `\tget ${m.jsName}() { return ${call}; }`,
			MemberAccess.Set => `\tset ${m.jsName}(a1) { ${guard}${call}; }`,
			MemberAccess.New => null,
		};
		if (line != null) out.push(line!);
	}
	out.push("}");
	return out;
}

function awaitedOf(fns: BoundaryFunction[], unit: BoundaryFunction): BoundaryFunction | null {
	for (const f of fns) {
		if (f.awaits != true || f.modulePath != unit.modulePath) continue;
		if (unit.exportSymbol == f.exportSymbol || unit.exportSymbol == f.exportSymbol + "_take") return f;
	}
	return null;
}

function awaitedSuffix(awaited: BoundaryFunction, unit: BoundaryFunction): string {
	return unit.exportSymbol == awaited.exportSymbol ? "$start" : "$take";
}

export function jsBindings(
	m: Manifest,
	wasmModuleUrl: string,
	bundleNameOf: (f: BoundaryFunction) => string,
	options: JsBindingOptions,
): JsBindings {
	const modules: JsModuleBindings[] = [];
	const lines: string[][] = [];
	const bound: string[] = [];
	let scratch = false;
	let viewsIn = false;
	let viewsOut = false;
	let anyChecked = false;
	let handles = false;
	const dev = options.dev ?? true;
	const calls = options.jsCalls ?? [];
	const keptCallbacks = m.functions.some((f) => f.params.some((p) => p.mode == BoundaryMode.Kept));
	const keeps = calls.length > 0 || keptCallbacks;
	const mayRunJs = (f: BoundaryFunction): boolean => {
		if (keptCallbacks) return true;
		if (calls.length == 0) return false;
		return f.awaits == true || crossesJsObject(f)
			|| options.reachesJs == null || options.reachesJs!(f);
	};
	const cells = keeps && m.functions.some((f) => f.params.some(writesBack));
	const aliasing = m.functions.some((f) => aliasGuard(f) != null);
	const proxies: string[] = [];
	const handedOut: string[] = [];
	for (const f of m.functions) {
		if (f.member != null && !proxies.includes(f.member!.classKey)) proxies.push(f.member!.classKey);
	}
	const units: BoundaryFunction[] = [];
	const awaitedNames = new Map<string, string>();
	for (const f of m.functions) {
		if (f.awaits != true) {
			units.push(f);
			continue;
		}
		awaitedNames.set(f.exportSymbol, bundleNameOf(f));
		units.push(awaitedStartOf(f));
		if (f.result != BoundaryKind.Void) units.push(awaitedTakeOf(f));
	}
	for (const f of units) {
		if (f.result == BoundaryKind.Handle) handles = true;
		for (const p of f.params) if (p.kind == BoundaryKind.Handle) handles = true;
		if (allocatesInWasm(f)) scratch = true;
		if (functionSharesViews(f)) viewsIn = true;
		for (const p of f.params) {
			if (p.kind == BoundaryKind.Callback && callbackSharesCopies(p.callback!)) {
				viewsOut = true;
			}
		}
		let at = -1;
		for (let i = 0; i < modules.length; i += 1) {
			if (modules[i].modulePath == f.modulePath) at = i;
		}
		if (at < 0) {
			modules.push({ modulePath: f.modulePath, code: "" });
			lines.push([]);
			at = modules.length - 1;
		}
		const awaited = awaitedOf(m.functions, f);
		const named = awaited == null ? bundleNameOf(f) : awaitedNames.get(awaited!.exportSymbol)!;
		const bundleName = awaited == null ? named : named + awaitedSuffix(awaited!, f);
		const checked = options.checked(named);
		if (checked) anyChecked = true;
		if (checked && f.member == null && f.result == BoundaryKind.Handle) handedOut.push(f.resultClass);
		const runsJs = mayRunJs(awaited ?? f);
		const wrapper = wrapperLines(f, bundleName, checked, dev, runsJs, proxies);
		for (const l of wrapper.lines) (wrapper.bound ? bound : lines[at]).push(l);
		if (awaited != null && awaitedSuffix(awaited!, f) == "$start") {
			const name = named;
			const take = awaited!.result == BoundaryKind.Void ? "null" : `${name}$take`;
			lines[at].push(`function ${name}(...a) {`);
			lines[at].push(`\treturn __msb.async((id) => ${name}$start(id, ...a), ${take});`);
			lines[at].push("}");
		}
	}
	for (let i = 0; i < modules.length; i += 1) {
		modules[i].code = lines[i].join("\n") + "\n";
	}
	const pushed: string[] = [];
	for (let n = 0; n < calls.length; n += 1) {
		const c = calls[n];
		const isVoid = c.callback.result == BoundaryKind.Void;
		const checked = options.jsCallsChecked == true && !isVoid;
		if (checked) anyChecked = true;
		if (callbackSharesCopies(c.callback)) viewsOut = true;
		const resultAt = checked ? `${quoted(c.name)}, ${quoted("result")}` : null;
		pushed.push(jsCallAdapterOf(c, n as int32, resultAt));
		const lents = c.callback.closures ?? [];
		for (let i = 0; i < lents.length; i += 1) {
			const lent = lents[i];
			if (lent == null) continue;
			const kept = closureKept(c.callback, i as int32);
			const f = closureFunctionOf(lent!, c.name, c.callback.closureNames![i], false, kept ? keptSymbolOf(n as int32, i as int32) : null);
			if (options.jsCallsChecked == true) anyChecked = true;
			if (allocatesInWasm(f)) scratch = true;
			const made = wrapperLines(f, `${kept ? "__msbFnK" : "__msbFn"}${n}_${i}`, options.jsCallsChecked == true, dev, true, []);
			for (const l of made.lines) bound.push(l);
		}
	}
	const views = viewHelpers(viewsIn, viewsOut);
	const prelude = preludeFor(
		wasmModuleUrl,
		anyChecked,
		scratch,
		views,
		handles,
		keeps,
		dev,
		cells,
		aliasing,
		pushed,
		calls.some((c) => c.callback.resultAwaited == true)
			|| m.functions.some((f) => f.params.some((p) => p.callback != null && p.callback!.resultAwaited == true)),
		calls.some((c) => holdsJsObject(c.callback)) || m.functions.some(crossesJsObject),
		bound,
		m.errorClasses ?? [],
	);
	const members = proxies.map((key) => {
		return proxyClassLines(key, m.functions, bundleNameOf, handedOut.includes(key));
	});
	return { prelude: prelude + members.map((l) => l.join("\n") + "\n").join(""), modules };
}
