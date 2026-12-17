// console.log(a, b) becomes msPrintln(str(a) + " " + str(b)); a value type or class
// arrives already converted by the checker's std dump call.

import { Node, NodeKind, SourceLocation, CallExprData, SpreadExprData, ProgramData, DeclKind, Type, TypeKind, Symbol, SymbolKind, BuiltinKind } from "../../ast/node";
import { getBuiltinKind, isNumeric, isIntegerType, stringType, booleanType, int32Type, typeDisplayName, unwrapRef, isMaybeType, unwrapMaybeType, peelTransparentInstance, literalBase, isStringLike, isNullableBigInt, createFunction, unwrapRefNullUnion } from "../../checker/types";
import { TransformContext, mintSym, freshTempSym, newLoweredSym, reportTransformError } from "../context";
import { makeIdentResolved, makeTypedIdentResolved, declaredCompilerProc, makeCall, makeString, makeBool, makeBinary, makeMember, makeConditional, enumToStringSym, compilerProcRef, makeFnDecl, makeBlock, makeReturn, makeNull, makeVarDecl, makeAssign, makeExprStmt, makeWhile, makeNumber, makeArrayAccess, counterType, makeCounterStep } from "../util";
import { viewRef, bareArrayType } from "../desugar/arraySpreadLower";
import { bigIntEchoText } from "./bigIntOpLower";
import { walkNode } from "../walker";
import { charToString } from "./stringOpLower";
import { cloneIfPure } from "../place";
import { cloneNodeKeepSem } from "../../monomorphize/clone";

function echoCoerceArg(arg: Node, loc: SourceLocation, ctx: TransformContext): Node {
	if (arg.nodeType == null) return arg;
	const t = literalBase(peelTransparentInstance(arg.nodeType));
	if (isStringLike(t) || arg.kind == NodeKind.StringLiteral) return arg;
	if (t.kind == TypeKind.Char) return charToString(arg, loc, ctx);
	if (isIntegerType(t)) {
		const fn = t.kind == TypeKind.Uint64 ? "msUint64ToString" : "msIntToString";
		const call = makeCall(compilerProcRef(ctx, fn, loc), [arg], loc);
		call.nodeType = stringType();
		return call;
	}
	if (isNumeric(t)) {
		const call = makeCall(compilerProcRef(ctx, "msNumberToString", loc), [arg], loc);
		call.nodeType = stringType();
		return call;
	}
	// console.log(255n) prints the "n" suffix; interpolation and concat drop it.
	if (t.kind == TypeKind.BigInt && !ctx.jsBackend) {
		const call = makeCall(compilerProcRef(ctx, "msBigIntToDebugString", loc), [arg], loc);
		call.nodeType = stringType();
		return call;
	}
	if (t.kind == TypeKind.BigInt || isNullableBigInt(t)) {
		const call = makeCall(compilerProcRef(ctx, "msBigIntDebugText", loc), [arg], loc);
		call.nodeType = stringType();
		return call;
	}
	if (t.kind == TypeKind.Boolean) {
		const call = makeCall(compilerProcRef(ctx, "msBoolToString", loc), [arg], loc);
		call.nodeType = stringType();
		return call;
	}
	if (isMaybeType(t)) return nullableText(arg, t, (value: Node): Node => echoCoerceArg(value, loc, ctx), loc, ctx);
	const inner = unwrapRef(t);
	if (inner.kind == TypeKind.Union && inner.typeName != "" && isJsonValueData(inner)) {
		return buildJsonValueDebug(arg, loc, ctx);
	}
	if (t.kind == TypeKind.Enum && t.typeName != "") {
		const call = makeCall(makeTypedIdentResolved(enumToStringSym(ctx, t), null, loc), [arg], loc);
		call.nodeType = stringType();
		return call;
	}
	if (t.kind == TypeKind.Enum) {
		const call = makeCall(compilerProcRef(ctx, "msIntToString", loc), [arg], loc);
		call.nodeType = stringType();
		return call;
	}
	if (t.kind == TypeKind.Null) return evaluatedPlaceholder(arg, t, "null", loc, ctx);
	return evaluatedPlaceholder(arg, t, "<" + (t.typeName != "" ? t.typeName : "object") + ">", loc, ctx);
}

export function takePlaceholderFns(ctx: TransformContext): Node[] {
	const out = ctx.textRoutines;
	ctx.textRoutines = [];
	return out;
}

function nullableSlotType(arg: Node, t: Type): Type {
	const declared = t.kind == TypeKind.Null && arg.resolvedSym != null ? arg.resolvedSym.symbolType : t;
	return declared != null && declared.kind == TypeKind.Union && unwrapRefNullUnion(declared) != null ? declared : t;
}

export function evaluatedPlaceholder(arg: Node, t: Type, text: string, loc: SourceLocation, ctx: TransformContext): Node {
	if (t.kind == TypeKind.Void || t.kind == TypeKind.Never) {
		const unevaluated = makeString(text, loc);
		unevaluated.nodeType = stringType();
		return unevaluated;
	}
	const slotType = nullableSlotType(arg, t);
	const sym = mintSym(ctx, SymbolKind.Function, "$placeholder" + ctx.textRoutines.length.toString(), null);
	const valueSym = mintSym(ctx, SymbolKind.Parameter, "x", slotType);
	let placeholder = makeString(text, loc);
	placeholder.nodeType = stringType();
	if (t.kind != TypeKind.Null && slotType.kind == TypeKind.Union) {
		const absent = makeString("null", loc);
		absent.nodeType = stringType();
		placeholder = makeConditional(makeBinary(makeTypedIdentResolved(valueSym, slotType, loc), "==", makeNull(loc), loc), absent, placeholder, loc);
		placeholder.nodeType = stringType();
	}
	return callTextRoutine(sym, valueSym, slotType, placeholder, arg, ctx, loc);
}

export function nullableText(arg: Node, t: Type, payloadText: (value: Node) => Node, loc: SourceLocation, ctx: TransformContext): Node {
	if (cloneIfPure(arg) != null) return presentOrNull(arg, cloneNodeKeepSem(arg), t, payloadText, loc);
	const sym = mintSym(ctx, SymbolKind.Function, "$nullableText" + ctx.textRoutines.length.toString(), null);
	const carrierSym = mintSym(ctx, SymbolKind.Parameter, "x", t);
	const text = presentOrNull(makeTypedIdentResolved(carrierSym, t, loc), makeTypedIdentResolved(carrierSym, t, loc), t, payloadText, loc);
	return callTextRoutine(sym, carrierSym, t, text, arg, ctx, loc);
}

function presentOrNull(presenceRead: Node, payloadRead: Node, t: Type, payloadText: (value: Node) => Node, loc: SourceLocation): Node {
	const present = makeMember(presenceRead, "present", loc);
	present.nodeType = booleanType();
	const val = makeMember(payloadRead, "value", loc);
	val.nodeType = unwrapMaybeType(t);
	const absent = makeString("null", loc);
	absent.nodeType = stringType();
	const cond = makeConditional(present, payloadText(val), absent, loc);
	cond.nodeType = stringType();
	return cond;
}

function callTextRoutine(sym: Symbol, param: Symbol, paramType: Type, text: Node, arg: Node, ctx: TransformContext, loc: SourceLocation): Node {
	const fnNode = makeFnDecl(sym.name, [param], ["unknown"], makeBlock([makeReturn(text, loc)], loc), "", "string", loc);
	fnNode.nodeType = createFunction([paramType], ["x"], stringType());
	sym.symbolType = fnNode.nodeType;
	fnNode.resolvedSym = sym;
	ctx.textRoutines.push(fnNode);
	const call = makeCall(makeTypedIdentResolved(sym, fnNode.nodeType, loc), [arg], loc);
	call.nodeType = stringType();
	return call;
}

function hasSpread(args: Node[]): boolean {
	for (const arg of args) { if (arg.kind == NodeKind.SpreadExpr) return true; }
	return false;
}

// console.log(a, ...xs, b) prints every element of a spread as one argument, so a line holding a spread is
// built by a routine that walks each spread source; one space goes between items, and an empty spread adds none.
function spreadLineText(args: Node[], loc: SourceLocation, ctx: TransformContext, text: (value: Node) => Node): Node {
	const params: Symbol[] = [];
	const paramTypes: Type[] = [];
	const paramNames: string[] = [];
	const callArgs: Node[] = [];
	const line = lineLocal(ctx, "echoLine", loc);
	const sep = lineLocal(ctx, "echoSep", loc);
	const body: Node[] = [line.decl, sep.decl];
	for (const arg of args) {
		const spread = arg.kind == NodeKind.SpreadExpr;
		const value = spread ? (arg.data as SpreadExprData).spreadArg : text(arg);
		const valueType = value.nodeType;
		if (valueType == null) throw new Error("internal: a console.log argument reached its text lowering without a type");
		const param = mintSym(ctx, SymbolKind.Parameter, "x" + params.length.toString(), valueType);
		params.push(param);
		paramTypes.push(valueType);
		paramNames.push(param.name);
		callArgs.push(value);
		if (!spread) {
			appendItem(body, line.sym, sep.sym, makeTypedIdentResolved(param, valueType, loc), loc);
			continue;
		}
		const indexType = counterType(ctx);
		const at = freshTempSym(ctx, "echoAt", indexType);
		const atDecl = makeVarDecl(at.name, makeNumber(0, loc), DeclKind.Let, loc);
		atDecl.resolvedSym = at;
		atDecl.nodeType = indexType;
		body.push(atDecl);
		const item = makeArrayAccess(viewRef(param, valueType, loc), makeTypedIdentResolved(at, indexType, loc), loc);
		const source = bareArrayType(valueType);
		item.nodeType = isStringLike(peelTransparentInstance(valueType)) ? stringType() : source != null ? source.typeReturn : null;
		if (item.nodeType == null) {
			reportTransformError(ctx, `a spread of '${typeDisplayName(valueType)}' into console.log is unsupported: spread an array, a tuple or a string`, value.location);
			continue;
		}
		if (!textsWithoutConversion(item.nodeType)) {
			reportTransformError(ctx, `console.log cannot print the elements of a spread of '${typeDisplayName(valueType)}': an element of type '${typeDisplayName(item.nodeType)}' needs the text conversion a direct argument gets; pass the elements one by one`, value.location);
			continue;
		}
		const each: Node[] = [];
		appendItem(each, line.sym, sep.sym, text(item), loc);
		each.push(makeCounterStep(at, indexType, loc));
		const length = makeMember(viewRef(param, valueType, loc), "length", loc);
		length.nodeType = int32Type();
		const more = makeBinary(makeTypedIdentResolved(at, indexType, loc), "<", length, loc);
		more.nodeType = booleanType();
		body.push(makeWhile(more, makeBlock(each, loc), loc));
	}
	body.push(makeReturn(makeTypedIdentResolved(line.sym, stringType(), loc), loc));
	const sym = mintSym(ctx, SymbolKind.Function, "$echoLine" + ctx.textRoutines.length.toString(), null);
	const unknowns: string[] = [];
	for (const _ of params) unknowns.push("unknown");
	const fnNode = makeFnDecl(sym.name, params, unknowns, makeBlock(body, loc), "", "string", loc);
	fnNode.nodeType = createFunction(paramTypes, paramNames, stringType());
	sym.symbolType = fnNode.nodeType;
	fnNode.resolvedSym = sym;
	ctx.textRoutines.push(fnNode);
	const call = makeCall(makeTypedIdentResolved(sym, fnNode.nodeType, loc), callArgs, loc);
	call.nodeType = stringType();
	return call;
}

// The Raiser keeps console.log as its own opcode and formats each argument while concatenating, as its string `+`
// does, so its line routine leaves every item as it is but a bigint, whose `n` suffix a concatenation drops.
export function lowerEchoSpreadsRaiser(program: Node, ctx: TransformContext): Node {
	const result = walkNode(program, (node: Node): Node => {
		if (node.kind != NodeKind.CallExpr || echoSym(node) == null) return node;
		const cd = node.data as CallExprData;
		if (!hasSpread(cd.arguments)) return node;
		cd.arguments = [spreadLineText(cd.arguments, node.location, ctx, (value: Node): Node => bigIntEchoText(value, ctx))];
		return node;
	});
	const routines = takePlaceholderFns(ctx);
	if (result.kind == NodeKind.Program) {
		for (const decl of routines) (result.data as ProgramData).programStmts.push(decl);
	} else if (routines.length != 0) {
		throw new Error("internal: a console.log line routine was built outside a program");
	}
	return result;
}

// The checker plants the text conversion of a direct argument (a struct's dump, a union's member text, a
// declared toString); a spread element is read only here, so it prints only the types echoCoerceArg texts alone.
function textsWithoutConversion(t: Type): boolean {
	const b = literalBase(peelTransparentInstance(t));
	if (isStringLike(b) || isNumeric(b) || isNullableBigInt(b)) return true;
	if (b.kind == TypeKind.Char || b.kind == TypeKind.BigInt || b.kind == TypeKind.Boolean || b.kind == TypeKind.Enum || b.kind == TypeKind.Null) return true;
	if (isMaybeType(b)) return textsWithoutConversion(unwrapMaybeType(b));
	const inner = unwrapRef(b);
	return inner.kind == TypeKind.Union && inner.typeName != "" && isJsonValueData(inner);
}

interface LineLocal { sym: Symbol; decl: Node; }

function lineLocal(ctx: TransformContext, prefix: string, loc: SourceLocation): LineLocal {
	const sym = newLoweredSym(ctx, SymbolKind.Variable, "__" + prefix + "_" + ctx.tempCounter.toString(), stringType(), true);
	ctx.tempCounter += 1;
	const empty = makeString("", loc);
	empty.nodeType = stringType();
	const decl = makeVarDecl(sym.name, empty, DeclKind.Let, loc);
	decl.resolvedSym = sym;
	decl.nodeType = stringType();
	return { sym, decl };
}

// line = line + sep + text; sep = " ";
function appendItem(out: Node[], line: Symbol, sep: Symbol, text: Node, loc: SourceLocation): void {
	const withSep = makeBinary(makeTypedIdentResolved(line, stringType(), loc), "+", makeTypedIdentResolved(sep, stringType(), loc), loc);
	withSep.nodeType = stringType();
	const joined = makeBinary(withSep, "+", text, loc);
	joined.nodeType = stringType();
	out.push(makeExprStmt(makeAssign(makeTypedIdentResolved(line, stringType(), loc), joined, loc), loc));
	const space = makeString(" ", loc);
	space.nodeType = stringType();
	out.push(makeExprStmt(makeAssign(makeTypedIdentResolved(sep, stringType(), loc), space, loc), loc));
}

function isJsonValueData(t: Type): boolean {
	return getBuiltinKind(t) == BuiltinKind.JsonValueData;
}

function resolveDbgIdent(name: string, loc: SourceLocation, ctx: TransformContext): Node {
	const sym = declaredCompilerProc(ctx.checkerCtx, name);
	if (sym == null) {
		throw new Error(`internal: debug lowering asked for compiler routine '${name}' that the prelude does not declare (@compilerFunc)`);
	}
	return makeIdentResolved(sym, loc);
}

function buildJsonValueDebug(arg: Node, loc: SourceLocation, ctx: TransformContext): Node {
	const prefix = makeString("\x1b[35mJson \x1b[0m", loc);
	prefix.nodeType = stringType();
	const strCall = makeCall(resolveDbgIdent("stringify", loc, ctx), [arg, makeBool(true, loc)], loc);
	strCall.nodeType = stringType();
	let result = makeBinary(prefix, "+", strCall, loc);
	result.nodeType = stringType();
	return result;
}

function echoSym(node: Node): Symbol | null {
	if (node.resolvedSym != null && node.resolvedSym.builtinKind == BuiltinKind.Echo) return node.resolvedSym;
	const callee = (node.data as CallExprData).callee;
	return callee.resolvedSym != null && callee.resolvedSym.builtinKind == BuiltinKind.Echo ? callee.resolvedSym : null;
}

export function rewriteEcho(node: Node, ctx: TransformContext): Node {
	const cd = node.data as CallExprData;
	const loc = node.location;
	const echo = echoSym(node);
	const sink = echo != null && echo.nativeName != "" ? echo.nativeName : "msPrintln";
	if (cd.arguments.length == 0) {
		return makeCall(compilerProcRef(ctx, sink, loc), [makeString("", loc)], loc);
	}
	if (hasSpread(cd.arguments)) return makeCall(compilerProcRef(ctx, sink, loc), [spreadLineText(cd.arguments, loc, ctx, (value: Node): Node => echoCoerceArg(value, loc, ctx))], loc);
	const coerced: Node[] = [];
	for (const arg of cd.arguments) coerced.push(echoCoerceArg(arg, loc, ctx));
	if (coerced.length == 1) {
		return makeCall(compilerProcRef(ctx, sink, loc), [coerced[0]], loc);
	}
	let result = coerced[0];
	for (let i = 1; i < coerced.length; i += 1) {
		const space = makeString(" ", loc);
		space.nodeType = stringType();
		result = makeBinary(result, "+", space, loc);
		result.nodeType = stringType();
		result = makeBinary(result, "+", coerced[i], loc);
		result.nodeType = stringType();
	}
	return makeCall(compilerProcRef(ctx, sink, loc), [result], loc);
}
