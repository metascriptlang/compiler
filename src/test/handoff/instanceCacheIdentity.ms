import { checkSource } from "./helpers";
import { lookupSymbol, makeSymbol } from "../../checker/symbol";
import { sameInstanceType, sameInstanceArgs } from "../../checker/instantiate";
import { createArray, createRef, createReadonlyView, withoutReadonlyView, createStruct, createEnum, createDistinct, int32Type, stringType, instantiatedBodyCount, createGenericParam, createGenericInstance, instantiateGenericBody, hasAsgnFlag, substituteParams, typeKey, unwrapRef } from "../../checker/types";
import { CheckerContext } from "../../checker/context";
import { SymbolKind, Type, TypeKind } from "../../ast/node";
import { compileToC } from "../helpers";

function bodiesBuiltByASecondCheck(source: string): int32 {
	const first = compileToC(source);
	if (!first.ok) throw new Error(first.error);
	const before = instantiatedBodyCount();
	compileToC(source);
	return instantiatedBodyCount() - before;
}

test "instanceCacheIdentity: an instance holding a managed field needs destruction from the moment its body is built" {
	const param = createGenericParam("T");
	const box = createStruct("AsgnProbe", ["item"], [param], false);
	const ofString = createGenericInstance(box, [stringType()]);
	instantiateGenericBody(ofString, "T");
	const ofInt = createGenericInstance(box, [int32Type()]);
	instantiateGenericBody(ofInt, "T");
	assert hasAsgnFlag(ofString) && !hasAsgnFlag(ofInt);
	const ofParam = createGenericInstance(box, [param]);
	instantiateGenericBody(ofParam, "T");
	assert hasAsgnFlag(substituteParams(ofParam, [param], [stringType()]));
}

function instanceNamed(ctx: CheckerContext, alias: string): Type {
	const declared = lookupSymbol(ctx.table, alias);
	if (declared == null) throw new Error(`${alias} is not declared`);
	const instance = unwrapRef(declared.symbolType);
	if (instance.kind != TypeKind.GenericInstance || instance.typeReturn == null) throw new Error(`${alias} names no instance with a body`);
	return instance;
}

function bodiesKeyApart(ctx: CheckerContext, left: string, right: string): string {
	const a = instanceNamed(ctx, left);
	const b = instanceNamed(ctx, right);
	if (a.typeReturn!.typeInst == null || b.typeReturn!.typeInst == null) return `${left} and ${right} bodies do not record their instances`;
	if (typeKey(a.typeReturn!.typeInst!) != typeKey(a) || typeKey(b.typeReturn!.typeInst!) != typeKey(b)) return `${left} and ${right} bodies record another instance`;
	const key = typeKey(a.typeReturn!);
	return key == typeKey(b.typeReturn!) ? `${left} and ${right} bodies share the key ${key}` : "";
}

test "instanceCacheIdentity: each instance body records its instance, so two instantiations of one std class key apart" {
	const ctx = checkSource(`
type A = HashMap<string, int32>;
type B = HashMap<int32, string>;
type C = Proxy<int32[], int32>;
type D = Proxy<string[], int32>;
`);
	assert ctx.errors.length == 0;
	assert bodiesKeyApart(ctx, "A", "B") == "", bodiesKeyApart(ctx, "A", "B");
	assert bodiesKeyApart(ctx, "C", "D") == "", bodiesKeyApart(ctx, "C", "D");
}

function viewsKeepInstance(ctx: CheckerContext, alias: string): string {
	const instance = instanceNamed(ctx, alias);
	const body = unwrapRef(instance.typeReturn!);
	const view = createReadonlyView(body);
	if (view == body) return `${alias}: the body has no readonly view`;
	if (view.typeInst == null) return `${alias}: the readonly view of the body records no instance`;
	if (typeKey(view.typeInst!) != typeKey(instance)) return `${alias}: the readonly view records another instance`;
	const mutable = withoutReadonlyView(view);
	return mutable.typeInst == null ? `${alias}: the mutable view of the body records no instance` : "";
}

test "instanceCacheIdentity: a readonly view of an instance body names the same instance" {
	const ctx = checkSource(`
class Box<T> { items: T[]; constructor(items: T[]) { this.items = items; } }
interface Pair<K, V> { keys: K[]; values: V[]; }
type A = Box<uint8>;
type B = Box<string>;
type C = HashMap<string, int32>;
type D = Pair<string, int32>;
type E = Box<Box<int32>>;
`);
	assert ctx.errors.length == 0;
	for (const alias of ["A", "B", "C", "D", "E"]) assert viewsKeepInstance(ctx, alias) == "", viewsKeepInstance(ctx, alias);
}

test "instanceCacheIdentity: a project class nested in itself keys each instance body by its full arguments" {
	const ctx = checkSource(`
class Box<T> { value: T; constructor(value: T) { this.value = value; } }
interface Cell<T> { item: T; }
type A = Box<Box<int32>>;
type B = Box<Box<string>>;
type C = Cell<Box<int32>>;
type D = Cell<Box<string>>;
`);
	assert ctx.errors.length == 0;
	assert bodiesKeyApart(ctx, "A", "B") == "", bodiesKeyApart(ctx, "A", "B");
	assert bodiesKeyApart(ctx, "C", "D") == "", bodiesKeyApart(ctx, "C", "D");
}

test "instanceCacheIdentity: a graph check builds the body of a generic instance once however often it is mentioned" {
	const box = "interface Box<T> { item: T; }\n";
	const once = bodiesBuiltByASecondCheck(box + "export function total(a: Box<int32>): int32 { return a.item; }");
	const often = bodiesBuiltByASecondCheck(box + "export function total(a: Box<int32>, b: Box<int32>, c: Box<int32>): int32 { return a.item + b.item + c.item; }");
	assert often == once, `${once} bodies for one mention, ${often} for three`;
}

test "instanceCacheIdentity: repeated checked arguments reuse function and class instances" {
	const ctx = checkSource(`
class Box<T> { value: T; constructor(value: T) { this.value = value; } }
function id<T>(value: T): T { return value; }
const a = new Box<int32>(id<int32>(3));
const b = new Box<int32>(id<int32>(4));
const c = new Box<string>(id<string>("x"));
`);
	assert ctx.errors.length == 0;
	const fn = lookupSymbol(ctx.table, "id");
	const cls = lookupSymbol(ctx.table, "Box");
	assert fn != null && cls != null;
	const procs = ctx.procInstCache.get(fn);
	const classes = ctx.typeInstCache.get(cls);
	assert procs != null && procs.length == 2;
	assert classes != null && classes.length == 2;
	assert sameInstanceArgs(procs[0].concreteTypes, classes[0].concreteTypes);
	assert !sameInstanceArgs(procs[0].concreteTypes, procs[1].concreteTypes);
}

test "instanceCacheIdentity: readonly arguments do not reuse mutable procedure instances" {
	const ctx = checkSource(`
interface Cell { value: int32; }
function id<T>(value: T): T { return value; }
function view(value: Readonly<Cell>): int32 { return id(value).value; }
function change(value: Cell): int32 { const result = id(value); result.value = 9; return result.value; }
`);
	assert ctx.errors.length == 0;
	const fn = lookupSymbol(ctx.table, "id");
	assert fn != null;
	const instances = ctx.procInstCache.get(fn);
	assert instances != null && instances.length == 2;
	assert !sameInstanceArgs(instances[0].concreteTypes, instances[1].concreteTypes);
}

test "instanceCacheIdentity: nominal declarations with equal spellings stay distinct" {
	const left = createEnum("Token", ["A", "B"], [0, 1]);
	const right = createEnum("Token", ["A", "B"], [0, 1]);
	left.sym = makeSymbol("Token", SymbolKind.Enum, left, false);
	right.sym = makeSymbol("Token", SymbolKind.Enum, right, false);
	assert !sameInstanceType(left, right);
	assert !sameInstanceType(createArray(left), createArray(right));
	const a = createDistinct(int32Type());
	const b = createDistinct(int32Type());
	a.typeName = "Id";
	b.typeName = "Id";
	a.sym = makeSymbol("Id", SymbolKind.TypeAlias, a, false);
	b.sym = makeSymbol("Id", SymbolKind.TypeAlias, b, false);
	assert !sameInstanceType(a, b);
}

test "instanceCacheIdentity: nested readonly capability is part of checked arguments" {
	const cell = createStruct("Cell", ["value"], [int32Type()], false);
	cell.sym = makeSymbol("Cell", SymbolKind.Interface, cell, false);
	const refCell = createRef(cell);
	const mutable = createArray(createArray(refCell));
	const readonly = createArray(createArray(createReadonlyView(refCell)));
	assert !sameInstanceType(mutable, readonly);
	assert sameInstanceType(mutable, createArray(createArray(refCell)));
	assert !sameInstanceArgs([int32Type(), stringType()], [stringType(), int32Type()]);
}

test "instanceCacheIdentity: recursive arguments compare their checked shape without a depth fallback" {
	const a = createStruct("", ["next", "value"], [], false);
	const b = createStruct("", ["next", "value"], [], false);
	a.typeChildren = [a, int32Type()];
	b.typeChildren = [b, stringType()];
	assert !sameInstanceType(a, b);
	b.typeChildren = [b, int32Type()];
	assert sameInstanceType(a, b);
}
