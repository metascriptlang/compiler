import { Type, TypeKind, SymbolKind } from "../../ast/node";
import { createStruct, createPrimitive, createArray, createRef, createTuple, createUnion, createFunction, createClosureType, createEnum, createMaybeType } from "../../checker/types";
import { makeSymbol } from "../../checker/symbol";
import { CheckerContext } from "../../checker/context";
import { createAliveSet, CEmissionFacts, CSection, createCGen, sec, extract } from "../../codegen/c/context";
import { getTypeDesc } from "../../codegen/c/types";
import { mangleFieldName } from "../../codegen/c/names";
import { cwd, execFileCapture } from "std/process";
import { writeFile, exists, mkdirExclusive, removeAll } from "std/fs";
import { tmpDir } from "std/os";
import { MemKind, VmLayout, CELL_HEADER_SIZE, NOT_MAYBE, noMaybeFields, noExtents } from "../../raiser/layout";
import { createVmLayouts, vmLayoutOf, vmCellOf, vmStructPlacement } from "../../codegen/raiser/layout";
@include("runtime/core/hashBits.h");
extern function msBitsFloat64(u: int64): float64;
extern function msFloat64Bits(d: float64): int64;
import { RaiserRegClass } from "../../raiser/bytecode";
import { RaiserClassType, createClassType, placeClassType, setClassPlacement, heapNewObjectCell, cellSlotLoad, cellSlotStore, createArrayHeap, createStructHeap, objectCellHandle, objectCellFieldValue, objectCellStoreField, raiserFloat, raiserInt, raiserBool, raiserNil, RaiserValueKind, rcFreeHandle } from "../../raiser/value";
import { createVmMemory, cellAllocSize, ld64, memLoad, liveCellBlocks } from "../../raiser/memory";

function declared(t: Type): Type {
	t.sym = makeSymbol(t.typeName, SymbolKind.Struct, t, false);
	return t;
}

function scalarWidth(kind: MemKind): number {
	return match (kind) {
		MemKind.Block => 0,
		MemKind.I8 | MemKind.U8 => 1,
		MemKind.I16 | MemKind.U16 => 2,
		MemKind.I32 | MemKind.U32 | MemKind.F32 => 4,
		MemKind.I64 | MemKind.U64 | MemKind.F64 | MemKind.Ptr => 8,
	};
}

function isInteger(kind: MemKind): boolean {
	return kind >= MemKind.I8 && kind <= MemKind.U64;
}

function isSigned(kind: MemKind): boolean {
	return kind >= MemKind.I8 && kind <= MemKind.I64;
}

function layoutAsserts(cType: string, layout: VmLayout): string {
	let out = `_Static_assert(sizeof(${cType}) == ${layout.size}, "${cType} size");\n`
		+ `_Static_assert(_Alignof(${cType}) == ${layout.align}, "${cType} align");\n`;
	for (const slot of layout.slots) {
		const member = mangleFieldName(slot.name);
		const read = `((${cType}*)0)->${member}`;
		out += `_Static_assert(offsetof(${cType}, ${member}) == ${slot.offset}, "${cType}.${member} offset");\n`;
		const width = scalarWidth(slot.kind);
		if (width > 0) out += `_Static_assert(sizeof(${read}) == ${width}, "${cType}.${member} width");\n`;
		if (isInteger(slot.kind)) out += `_Static_assert((((__typeof__(${read}))-1) < 0) == ${isSigned(slot.kind) ? 1 : 0}, "${cType}.${member} sign");\n`;
	}
	return out;
}

function emitted(types: Type[]): string[] {
	const g = createCGen(null as unknown as CheckerContext, "", createAliveSet(), new CEmissionFacts());
	const names: string[] = [];
	for (const t of types) names.push(getTypeDesc(g, t));
	const text = extract(sec(g, CSection.ForwardDecls)) + extract(sec(g, CSection.Types)) + extract(sec(g, CSection.SeqTypes));
	names.push(text);
	return names;
}

function compileC(source: string): string {
	const runtime = `${cwd()}/runtime`;
	if (!exists(`${runtime}/manual.h`)) return `internal: no runtime tree at ${runtime}`;
	const dir = tmpDir() + "/ms-vmLayoutPin-" + String(Math.floor(Math.random() * 1000000000));
	if (!mkdirExclusive(dir).ok) return `internal: cannot create ${dir}`;
	const file = dir + "/vmLayoutPin.c";
	if (!writeFile(file, source).ok) {
		removeAll(dir);
		return `internal: cannot write ${file}`;
	}
	const r = execFileCapture("cc", ["-std=c11", "-fsyntax-only", "-I", runtime, "-I", cwd(), file]);
	removeAll(dir);
	return r.ok ? "" : r.error.errorOutput + r.error.output + r.error.message;
}

function prelude(): string {
	return "#include <stddef.h>\n#include <stdint.h>\n#define MSOS_BARE\n#include \"manual.h\"\n";
}

function pin(types: Type[], cTypes: string[], layouts: VmLayout[]): string {
	const names = emitted(types);
	const text = names[names.length - 1];
	let asserts = "";
	for (let i = 0; i < layouts.length; i += 1) asserts += layoutAsserts(cTypes[i] == "" ? names[i] : cTypes[i], layouts[i]);
	return compileC(prelude() + text + asserts);
}

function aggregates(): Type[] {
	const int8 = createPrimitive(TypeKind.Int8);
	const int16 = createPrimitive(TypeKind.Int16);
	const int32 = createPrimitive(TypeKind.Int32);
	const num = createPrimitive(TypeKind.Number);
	const str = createPrimitive(TypeKind.String);
	const flag = createPrimitive(TypeKind.Boolean);
	const inner = declared(createStruct("Inner", ["a", "b"], [int8, num], true));
	const outer = declared(createStruct("Outer", ["x", "inner", "s", "flag"], [int32, inner, str, flag], true));
	const va = declared(createStruct("UA", ["p", "q"], [int8, num], true));
	const vb = declared(createStruct("UB", ["n"], [int16], true));
	const un = createUnion([va, vb]);
	const holder = declared(createStruct("Holder", ["k", "u", "z"], [int8, un, int8], true));
	const tuple = createTuple([int8, num, int32]);
	return [inner, outer, un, holder, tuple];
}

test "VmLayout of structs, a union, a union inside a struct and a tuple equals the C compiler's" {
	const types = aggregates();
	const layouts = createVmLayouts();
	const list: VmLayout[] = [];
	for (const t of types) list.push(vmLayoutOf(layouts, t));
	const names = emitted(types);
	const cTypes: string[] = [];
	for (let i = 0; i < types.length; i += 1) cTypes.push(`struct ${names[i]}`);
	assert pin(types, cTypes, list) == "", pin(types, cTypes, list);
	assert list[3].slots.length == 3 && list[3].slots[1].kind == MemKind.Block && list[1].slots[1].kind == MemKind.Block;
}

test "VmLayout of a string, an array, a closure, a plain function pointer and a class cell equals the C compiler's" {
	const num = createPrimitive(TypeKind.Number);
	const cell = createRef(declared(createStruct("Cell", ["n", "name", "flag"], [num, createPrimitive(TypeKind.String), createPrimitive(TypeKind.Int16)], false)));
	const plain = createFunction([num], ["x"], num);
	const holder = declared(createStruct("FnHolder", ["k", "f", "g"], [createPrimitive(TypeKind.Int8), plain, createClosureType([num], ["x"], num)], true));
	const types: Type[] = [createPrimitive(TypeKind.String), createArray(num), createClosureType([num], ["x"], num), plain, holder, cell];
	const layouts = createVmLayouts();
	const list: VmLayout[] = [];
	for (let i = 0; i < 5; i += 1) list.push(vmLayoutOf(layouts, types[i]));
	const body = vmCellOf(layouts, cell);
	list.push(body);
	const names = emitted(types);
	const cTypes = [names[0], names[1], names[2], names[3], "struct FnHolder", "struct Cell"];
	const verdict = pin(types, cTypes, list);
	assert verdict == "", verdict;
	assert list[3].kind == MemKind.Ptr && list[3].slots.length == 0 && list[2].slots.length == 2;
	const header = compileC(prelude() + `_Static_assert(sizeof(msRefHeader) == ${CELL_HEADER_SIZE} && ${body.header} == ${CELL_HEADER_SIZE}, "cell header");\n`);
	assert header == "", header;
}

test "a layout is built once per type and a type with no computable size is refused" {
	const layouts = createVmLayouts();
	const types = aggregates();
	assert vmLayoutOf(layouts, types[1]) === vmLayoutOf(layouts, types[1]);
	assert vmLayoutOf(layouts, types[1]) !== vmLayoutOf(layouts, types[3]);
	let refused = "";
	try { vmLayoutOf(layouts, createPrimitive(TypeKind.Void)); } catch (e) { refused = e.message; }
	assert refused.includes("no VM layout"), refused;
	let notClass = "";
	try { vmCellOf(layouts, types[1]); } catch (e) { notClass = e.message; }
	assert notClass.includes("not a class reference"), notClass;
}

test "two distinct Type objects of one shape share one layout entry" {
	const layouts = createVmLayouts();
	const first = aggregates();
	const second = aggregates();
	assert first[1] !== second[1] && first[3] !== second[3];
	assert vmLayoutOf(layouts, first[1]) === vmLayoutOf(layouts, second[1]);
	assert vmLayoutOf(layouts, first[3]) === vmLayoutOf(layouts, second[3]);
	assert vmLayoutOf(layouts, first[1]) !== vmLayoutOf(layouts, first[3]);
}

function wideClass(): Type {
	const node = declared(createStruct("Node", ["next"], [createPrimitive(TypeKind.Int8)], false));
	const names = ["a", "b", "c", "flag", "f", "d", "n", "next"];
	return createRef(declared(createStruct("Wide", names, [createPrimitive(TypeKind.Int8), createPrimitive(TypeKind.Int16), createPrimitive(TypeKind.Int32), createPrimitive(TypeKind.Boolean), createPrimitive(TypeKind.Float32), createPrimitive(TypeKind.Number), createPrimitive(TypeKind.Int64), createRef(node)], false)));
}

const WIDE_KINDS = [RaiserRegClass.Word, RaiserRegClass.Word, RaiserRegClass.Word, RaiserRegClass.Bool, RaiserRegClass.Float, RaiserRegClass.Float, RaiserRegClass.Word, RaiserRegClass.Ref];
const WIDE_NO_MAYBE = [RaiserRegClass.Dyn, RaiserRegClass.Dyn, RaiserRegClass.Dyn, RaiserRegClass.Dyn, RaiserRegClass.Dyn, RaiserRegClass.Dyn, RaiserRegClass.Dyn, RaiserRegClass.Dyn];

test "a VM cell's field offsets and size equal the C compiler's offsetof and sizeof, and every field reads back at its width" {
	const cls = wideClass();
	const layouts = createVmLayouts();
	const cell = vmCellOf(layouts, cls);
	const placement = vmStructPlacement(layouts, cls.typeReturn!, WIDE_KINDS, WIDE_NO_MAYBE, null, []);
	assert placement != null && placement.size == cell.size && placement.offsets.length == cell.slots.length;
	for (let i = 0; i < cell.slots.length; i += 1) assert placement.offsets[i] == cell.slots[i].offset && placement.mems[i] == (i == 7 ? MemKind.I64 : cell.slots[i].kind), `${i}`;
	const verdict = pin([cls], ["struct Wide"], [cell]);
	assert verdict == "", verdict;
	const types: RaiserClassType[] = [];
	const t = placeClassType(types, createClassType("Wide", -1, [], ["a", "b", "c", "flag", "f", "d", "n", "next"], WIDE_KINDS));
	setClassPlacement(t, placement!, WIDE_NO_MAYBE);
	const mem = createVmMemory();
	const obj = heapNewObjectCell(mem, t, 0);
	assert cellAllocSize(obj) >= 24 + cell.size && cellAllocSize(obj) < 24 + cell.size + 16;
	cellSlotStore(t, obj, 0, -5);
	cellSlotStore(t, obj, 1, -300);
	cellSlotStore(t, obj, 2, -70000);
	cellSlotStore(t, obj, 3, 1);
	cellSlotStore(t, obj, 4, msFloat64Bits(1.5));
	cellSlotStore(t, obj, 5, msFloat64Bits(-2.25));
	cellSlotStore(t, obj, 6, 1 << 40);
	cellSlotStore(t, obj, 7, 4096);
	assert cellSlotLoad(t, obj, 0) == -5 && cellSlotLoad(t, obj, 1) == -300 && cellSlotLoad(t, obj, 2) == -70000 && cellSlotLoad(t, obj, 3) == 1;
	assert msBitsFloat64(cellSlotLoad(t, obj, 4)) == 1.5 && msBitsFloat64(cellSlotLoad(t, obj, 5)) == -2.25 && cellSlotLoad(t, obj, 6) == (1 << 40) && cellSlotLoad(t, obj, 7) == 4096;
	assert memLoad(obj + placement.offsets[0], MemKind.U8) == 251 && memLoad(obj + placement.offsets[1], MemKind.U16) == 65236 && memLoad(obj + placement.offsets[3], MemKind.U8) == 1;
	assert ld64(obj + placement.offsets[6]) == (1 << 40) && ld64(obj + placement.offsets[7]) == 4096;
}

test "a scalar `T | null` field sits in its cell as C lays Maybe<T>: value and present byte at C's offsetof, null as absent" {
	const names = ["k", "a", "n", "b"];
	const cls = createRef(declared(createStruct("Opt", names, [createPrimitive(TypeKind.Int8), createMaybeType(createPrimitive(TypeKind.Number)), createMaybeType(createPrimitive(TypeKind.Int32)), createMaybeType(createPrimitive(TypeKind.Boolean))], false)));
	const kinds = [RaiserRegClass.Word, RaiserRegClass.Dyn, RaiserRegClass.Dyn, RaiserRegClass.Dyn];
	const values = [RaiserRegClass.Dyn, RaiserRegClass.Float, RaiserRegClass.Word, RaiserRegClass.Bool];
	const placement = vmStructPlacement(createVmLayouts(), cls.typeReturn!, kinds, values, null, [])!;
	assert placement.maybePresent[0] == NOT_MAYBE && placement.mems[1] == MemKind.F64 && placement.mems[2] == MemKind.I32 && placement.mems[3] == MemKind.U8;
	let asserts = `_Static_assert(sizeof(struct Opt) == ${placement.size}, "size");\n`;
	for (let i = 1; i < names.length; i += 1) {
		const field = mangleFieldName(names[i]);
		asserts += `_Static_assert(offsetof(struct Opt, ${field}.${mangleFieldName("value")}) == ${placement.offsets[i]}, "${field} value");\n`;
		asserts += `_Static_assert(offsetof(struct Opt, ${field}.${mangleFieldName("present")}) == ${placement.maybePresent[i]}, "${field} present");\n`;
	}
	const verdict = compileC(prelude() + emitted([cls])[1] + asserts);
	assert verdict == "", verdict;

	const types: RaiserClassType[] = [];
	const t = placeClassType(types, createClassType("Opt", -1, [], names, kinds));
	setClassPlacement(t, placement, values);
	assert t.plain;
	const arr = createArrayHeap(types);
	const handle = objectCellHandle(heapNewObjectCell(arr.mem, t, 0));
	for (let i = 1; i < names.length; i += 1) assert objectCellFieldValue(arr, handle, i).kind == RaiserValueKind.Nil, names[i];
	objectCellStoreField(arr, handle, 1, raiserFloat(0));
	objectCellStoreField(arr, handle, 2, raiserInt(-7));
	objectCellStoreField(arr, handle, 3, raiserBool(false));
	assert objectCellFieldValue(arr, handle, 1).kind == RaiserValueKind.Float && objectCellFieldValue(arr, handle, 1).floatVal == 0;
	assert objectCellFieldValue(arr, handle, 2).intVal == -7 && objectCellFieldValue(arr, handle, 3).kind == RaiserValueKind.Bool && objectCellFieldValue(arr, handle, 3).intVal == 0;
	objectCellStoreField(arr, handle, 2, raiserNil());
	assert objectCellFieldValue(arr, handle, 2).kind == RaiserValueKind.Nil && objectCellFieldValue(arr, handle, 1).floatVal == 0;
	rcFreeHandle(arr, createStructHeap(), handle);
	assert liveCellBlocks(arr.mem).length == 0;
}

test "a class whose Maybe field is not laid in place refuses a placement that says it is" {
	const t = createClassType("Bad", -1, [], ["a"], [RaiserRegClass.Float]);
	let refused = "";
	try {
		setClassPlacement(t, { offsets: [0], mems: [MemKind.F64], maybePresent: [8], extents: noExtents(1), held: [], size: 16 }, [RaiserRegClass.Float]);
	} catch (e) {
		refused = e.message;
	}
	assert refused.contains("laid as a Maybe"), refused;
	setClassPlacement(t, { offsets: [0], mems: [MemKind.F64], maybePresent: noMaybeFields(1), extents: noExtents(1), held: [], size: 8 }, [RaiserRegClass.Dyn]);
}
