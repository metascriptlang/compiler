import { Token } from "../../lexer/token";
import { Node, NodeKind, Expression, createNode } from "../../ast/node";
import { ParserState, isAtEnd, current, advance } from "../cursor";
import { parseParamList, extractParamNames, extractParamTypes, captureOptionalType, getLastTypeExpr, getLastParamTypeExprs, getLastParamLocations, getLastParamPatterns, getLastParsedDefaults, prependParamPatterns, isIdentLike, liftParamModifiers } from "../util";
import { callBlockParser } from "../statements/callbacks";

type ExprResult = Result<Expression, string>;

// ===== Function Expression Helper =====
// syntax: funcExpr = 'function' ID? '(' params ')' (':' type)? block
// Shared by async function expr and regular function expr paths, and by object-literal method shorthand

export function parseFuncExprBody(state: ParserState, token: Token, feFlags: string): ExprResult {
	// Optional name
	if (!isAtEnd(state) && isIdentLike(current(state))) {
		advance(state);
	}
	const raw = parseParamList(state, "");
	const feParamTypeExprs = getLastParamTypeExprs();
	const feParamLocs = getLastParamLocations();
	const fePatterns = getLastParamPatterns();
	const funcExprParams = extractParamNames(raw);
	feFlags = liftParamModifiers(funcExprParams, 0, feFlags);
	const funcExprParamTypes = extractParamTypes(raw);
	const rawDefaults = getLastParsedDefaults();
	const funcExprDefaults: Node[] = [];
	for (let i = 0; i < funcExprParams.length; i += 1) funcExprDefaults.push(i < rawDefaults.length ? rawDefaults[i] : null as unknown as Node);
	// Optional return type
	const funcExprReturnType = captureOptionalType(state);
	const funcExprRetTypeExpr = getLastTypeExpr();
	const feBody = prependParamPatterns(try callBlockParser(state), fePatterns, feParamLocs);
	const feNode = createNode(NodeKind.FunctionExpr, { funcExprParams, funcExprParamTypes, funcExprBody: feBody, funcExprFlags: feFlags, funcExprReturnType, funcExprDefaults }, token);
	feNode.typeExpr = funcExprRetTypeExpr;
	feNode.typeExprs = feParamTypeExprs;
	feNode.paramLocations = feParamLocs;
	return Result.ok(feNode);
}
