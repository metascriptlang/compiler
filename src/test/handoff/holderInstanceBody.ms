import { checkSource } from "./helpers";
import { lookupSymbol } from "../../checker/symbol";
import { createGenericInstance, instantiateGenericBody, genericParamsOf, int32Type, float64Type, stringType, typeKey, unwrapRef } from "../../checker/types";
import { holderType } from "../../analyzer/writeEffects";
import { Type, TypeKind } from "../../ast/node";

function declarationOf(source: string, alias: string): Type {
	const ctx = checkSource(source);
	if (ctx.errors.length != 0) throw new Error(`${alias} source does not check`);
	const declared = lookupSymbol(ctx.table, alias);
	if (declared == null) throw new Error(`${alias} is not declared`);
	const instance = unwrapRef(declared.symbolType);
	if (instance.kind != TypeKind.GenericInstance) throw new Error(`${alias} names no instance`);
	return instance.typeExtra!;
}

function holderKeyBeforeBody(decl: Type, args: Unowned<Type>[]): string {
	const gi = createGenericInstance(decl, args);
	if (gi.typeReturn != null) throw new Error("the probe instance already has a body");
	const holder = holderType(gi);
	if (holder == null) throw new Error("a bodyless instance has no holder");
	return typeKey(holder);
}

const BOX = "class Box<T> { value: T; constructor(value: T) { this.value = value; } }\ntype Seed = Box<boolean>;\n";

test "holderKey: a generic instance whose body is not built yet keys as its built body" {
	const box = declarationOf(BOX, "Seed");
	const before = holderKeyBeforeBody(box, [int32Type()]);
	const gi = createGenericInstance(box, [int32Type()]);
	instantiateGenericBody(gi, genericParamsOf(gi));
	assert gi.typeReturn != null;
	assert before == typeKey(unwrapRef(gi.typeReturn!)), `${before} is not the body key`;
}

test "holderKey: instances of one declaration with other arguments hold apart" {
	const box = declarationOf(BOX, "Seed");
	const a = holderKeyBeforeBody(box, [int32Type()]);
	const b = holderKeyBeforeBody(box, [float64Type()]);
	assert a != b, `Box<int32> and Box<float64> share ${a}`;
	const map = declarationOf("type Seed = HashMap<boolean, boolean>;", "Seed");
	const m = holderKeyBeforeBody(map, [stringType(), int32Type()]);
	const n = holderKeyBeforeBody(map, [int32Type(), stringType()]);
	assert m != n, `HashMap<string, int32> and HashMap<int32, string> share ${m}`;
}

const SEED = "interface Seed<PL> { key: string; }\ntype Probe = Seed<boolean>;\n";

test "holderKey: an instance of an interface whose fields never name its parameter keys as its own body, apart per type arguments" {
	const seed = declarationOf(SEED, "Probe");
	const a = holderKeyBeforeBody(seed, [int32Type()]);
	const b = holderKeyBeforeBody(seed, [float64Type()]);
	assert a != b, `Seed<int32> and Seed<float64> share ${a}`;
	const gi = createGenericInstance(seed, [int32Type()]);
	instantiateGenericBody(gi, genericParamsOf(gi));
	assert gi.typeReturn != null;
	assert a == typeKey(unwrapRef(gi.typeReturn!)), `${a} is not the body key`;
}
