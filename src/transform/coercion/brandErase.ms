// Brand erasure: a branded primitive exists only in the checker, so every BrandWiden
// Distinct is erased to its base before any lowering runs.

import { Node, Type, TypeKind, TypeFlag, ProgramData, ExprStmtData, BinaryExprData } from "../../ast/node";
import { copyTypeShallow, createBrandDistinct, createArray, createRef, createUnion, stringType, nullType } from "../../checker/types";
import { forEachChild } from "../../ast/visitor";
import { TransformContext, ModuleFact } from "../context";
import { factsOf } from "../moduleFacts";
import { parseInput, makeCtx } from "../testUtil";

const ERASE_MAX_DEPTH: int32 = 8;

function erasedCopy(t: Type): Type {
	const c = copyTypeShallow(t);
	c.typeValue = t.typeValue;
	c.defaultsFrom = t.defaultsFrom;
	return c;
}

function eraseBrandType(t: Type | null, depth: int32): Type | null {
	if (t == null || depth > ERASE_MAX_DEPTH) return t;
	if (t.kind == TypeKind.Distinct && t.typeFlags.has(TypeFlag.BrandWiden) && t.typeReturn != null) {
		return eraseBrandType(t.typeReturn, depth + 1);
	}
	if (t.kind == TypeKind.Union && t.typeChildren != null) {
		let out: Type | null = null;
		for (let i = 0; i < t.typeChildren.length; i += 1) {
			const erased = eraseBrandType(t.typeChildren[i], depth + 1) as Type;
			if (out == null && erased != t.typeChildren[i]) {
				out = erasedCopy(t);
				out.typeChildren = [];
				for (let j = 0; j < i; j += 1) out.typeChildren.push(t.typeChildren[j]);
			}
			if (out != null) out.typeChildren.push(erased);
		}
		if (out != null) return out;
	}
	const wrapsElement = match (t.kind) {
		TypeKind.Array | TypeKind.SizedArray | TypeKind.Ref | TypeKind.Ptr
			| TypeKind.Span | TypeKind.Var | TypeKind.Borrow => true,
		_ => false,
	};
	if (t.typeReturn != null && wrapsElement) {
		const erased = eraseBrandType(t.typeReturn, depth + 1) as Type;
		if (erased != t.typeReturn) {
			const c = erasedCopy(t);
			c.typeReturn = erased;
			return c;
		}
	}
	return t;
}

export function brandErasedType(t: Type): Type {
	return eraseBrandType(t, 0) as Type;
}

let seenFacts = 0 as BitSet<ModuleFact>;

function walkErase(node: Node): void {
	if (node.nodeType != null) {
		node.nodeType = eraseBrandType(node.nodeType, 0) as Type;
	}
	forEachChild(node, walkErase);
	seenFacts = seenFacts.union(factsOf(node));
}

export function eraseBrandTypes(program: Node, ctx: TransformContext): Node {
	seenFacts = 0 as BitSet<ModuleFact>;
	walkErase(program);
	ctx.facts = ctx.facts.union(seenFacts);
	ctx.factsCollected = true;
	return program;
}

function scannedFacts(src: string): BitSet<ModuleFact> {
	const parsed = parseInput(src);
	const ctx = makeCtx();
	if (parsed.ok) eraseBrandTypes(parsed.value, ctx);
	return ctx.facts;
}

function scansAs(src: string, f: ModuleFact): boolean {
	const facts = scannedFacts(src);
	return facts.has(f) && facts.size() == 1;
}

test "a module without a gated feature collects no fact" {
	const src = "const a = 1; function f(x: int32): int32 { return x > a ? x : a; }";
	assert parseInput(src).ok;
	assert scannedFacts(src).isEmpty();
}

test "the brand-erasure walk collects each gated feature wherever it sits" {
	assert scansAs("async function f(): Promise<void> {}", ModuleFact.Async);
	assert scansAs("const h = async () => 1;", ModuleFact.Async);
	assert scansAs("class C { async m(): Promise<void> {} }", ModuleFact.Async);
	assert scansAs("function* g() { yield 1; }", ModuleFact.Generator);
	assert scansAs("const g = function* () { yield 1; };", ModuleFact.Generator);
	assert scansAs("function f() { defer g(); }", ModuleFact.Defer);
	assert scansAs("const h = () => { defer { g(); } };", ModuleFact.Defer);
	assert scansAs("a?.b;", ModuleFact.OptionalChain);
	assert scansAs("function f() { return g(a.b?.c); }", ModuleFact.OptionalChain);
	assert scansAs("x ?? 1;", ModuleFact.Nullish);
	assert scansAs("class C { v = g() ?? 1; }", ModuleFact.Nullish);
	assert scansAs("f([...xs]);", ModuleFact.Spread);
	assert scansAs("const o = { ...p, a: 1 };", ModuleFact.Spread);
	assert scansAs("switch (x) { case 1: f(); }", ModuleFact.Switch);
	assert scansAs("function f() { while (c) { switch (x) { default: g(); } } }", ModuleFact.Switch);
}

test "a logical assignment collects the nullish fact, since the nullish pass lowers it" {
	const parsed = parseInput("x += 1;");
	assert parsed.ok;
	const stmt = (parsed.value.data as ProgramData).programStmts[0];
	const assign = (stmt.data as ExprStmtData).expr;
	for (const op of ["??=", "||=", "&&="]) {
		(assign.data as BinaryExprData).operator = op;
		const facts = factsOf(assign);
		assert facts.has(ModuleFact.Nullish) && facts.size() == 1, op;
	}
	(assign.data as BinaryExprData).operator = "+=";
	assert factsOf(assign).isEmpty();
}

test "an await collects both the await and its async routine" {
	const facts = scannedFacts("async function f() { await g(); }");
	assert facts.has(ModuleFact.Async) && facts.has(ModuleFact.Await) && facts.size() == 2;
}

test "erasing a node's brand leaves the checker's shared wrapper types as they were" {
	const brand = createBrandDistinct("Id", stringType());
	const ids = createArray(brand);
	const held = createRef(ids);
	const maybe = createUnion([brand, nullType()]);
	const parsed = parseInput("a; b; c;");
	assert parsed.ok;
	const stmts = (parsed.value.data as ProgramData).programStmts;
	const shared = [ids, held, maybe];
	for (let i = 0; i < 3; i += 1) (stmts[i].data as ExprStmtData).expr.nodeType = shared[i];
	eraseBrandTypes(parsed.value, makeCtx());
	assert ids.typeReturn == brand && held.typeReturn == ids && maybe.typeChildren[0] == brand;
	const erased = [0, 1, 2].map(i => (stmts[i].data as ExprStmtData).expr.nodeType!);
	assert erased[0].kind == TypeKind.Array && erased[0].typeReturn!.kind == TypeKind.String;
	assert erased[1].kind == TypeKind.Ref && erased[1].typeReturn!.typeReturn!.kind == TypeKind.String;
	assert erased[2].kind == TypeKind.Union && erased[2].typeChildren[0].kind == TypeKind.String;
}
