import { checkSource } from "./helpers";
import { lookupSymbol } from "../../checker/symbol";
import { createGenericInstance, instantiateGenericBody, substituteParams, typeKey, unwrapRef, int32Type, stringType } from "../../checker/types";
import { CheckerContext } from "../../checker/context";
import { Type, TypeKind } from "../../ast/node";

function declarationOf(ctx: CheckerContext, name: string): Type {
	const declared = lookupSymbol(ctx.table, name);
	if (declared == null) throw new Error(`${name} is not declared`);
	return unwrapRef(declared.symbolType);
}

function identityInstanceOf(decl: Type): Type {
	const param = decl.sym.typeParams[0];
	const identity = createGenericInstance(decl, [param]);
	instantiateGenericBody(identity, "T");
	return identity;
}

function substitutedKeyAgreesWithInstantiated(ctx: CheckerContext, name: string): string {
	const decl = declarationOf(ctx, name);
	const identity = identityInstanceOf(decl);
	const viaSubstitution = substituteParams(identity, [decl.sym.typeParams[0]], [int32Type()]);
	if (viaSubstitution.kind != TypeKind.GenericInstance || viaSubstitution.typeReturn == null) return `${name}<int32> by substitution has no body`;
	const made = createGenericInstance(decl, [int32Type()]);
	instantiateGenericBody(made, "T");
	if (made.typeReturn == null) return `${name}<int32> by instantiation has no body`;
	const body = unwrapRef(viaSubstitution.typeReturn);
	if (body.typeInst == null) return `${name}<int32> by substitution records no instance`;
	if (body.sym != null) return `${name}<int32> by substitution holds the declaration`;
	const left = typeKey(body);
	const right = typeKey(unwrapRef(made.typeReturn));
	return left == right ? "" : `${name}<int32> keys ${left} by substitution and ${right} by instantiation`;
}

test "phantomInstanceBody: a phantom generic instance made by substitution has the body an instantiation gives it" {
	const ctx = checkSource(`
class Ph<T> { n: int32 = 0; get len(): int32 { return this.n; } }
class Marker<T> { label: string = ""; }
`);
	assert ctx.errors.length == 0;
	assert substitutedKeyAgreesWithInstantiated(ctx, "Ph") == "", substitutedKeyAgreesWithInstantiated(ctx, "Ph");
	assert substitutedKeyAgreesWithInstantiated(ctx, "Marker") == "", substitutedKeyAgreesWithInstantiated(ctx, "Marker");
}

test "phantomInstanceBody: phantom instances of different arguments key apart, a non-phantom one keeps its substituted body" {
	const ctx = checkSource(`
class Ph<T> { n: int32 = 0; }
class Box<T> { value: T; constructor(value: T) { this.value = value; } }
`);
	assert ctx.errors.length == 0;
	const ph = declarationOf(ctx, "Ph");
	const phIdentity = identityInstanceOf(ph);
	const phParam = ph.sym.typeParams[0];
	const ofU8 = substituteParams(phIdentity, [phParam], [int32Type()]);
	const ofString = substituteParams(phIdentity, [phParam], [stringType()]);
	assert typeKey(unwrapRef(ofU8.typeReturn!)) != typeKey(unwrapRef(ofString.typeReturn!));
	const box = declarationOf(ctx, "Box");
	const boxIdentity = identityInstanceOf(box);
	const ofBox = substituteParams(boxIdentity, [box.sym.typeParams[0]], [int32Type()]);
	const body = unwrapRef(ofBox.typeReturn!);
	assert body.sym == null;
}
