// Expression Checker — type inference for all expression kinds
// Extracted from checkPass.ms. Uses checkerCallbacks for mutual recursion with checkStmt.

import { recordsConsumed } from "./bodyReads";
import { InstantiationState } from "./instantiationState";
import { membersOf } from "./unitsInCheck";
import { refuseUnassignedRead, refuseHookValue, refusePatternExternValue, requiresInit, noDefaultReason, hiddenHolder, refusePrivateField, refuseActorAsObject, declaresReadonlyField, hiddenPrivateField, declaringSymOf, fieldDeclarer, befriend, unfriend, expansionOf, markExpansion } from "./visibility";
import { callCheckStmt, checkInTypeSlot, callDemandReturn, callDemandBinding, callUndefinedVariableMessage, callExpandMacroInvocation, callEvalComptimeBlock } from "./checkerCallbacks";
import { Node, NodeKind, NodeData, backEdges, DeclKind, createNode, createNodeAt, NodeFlag, makeLoc, SourceLocation, IdentifierData, TestDeclData, WhileStmtData, DoWhileStmtData, ForStmtData, ForOfStmtData, ForInStmtData, BinaryExprData, UnaryExprData, UpdateExprData, NumberLiteralData, CallExprData, MemberExprData, ArrayAccessData, ObjectLiteralData, ArrayLiteralData, ConditionalExprData, TypeAssertionData, SatisfiesExprData, SpreadExprData, NewExprData, AwaitExprData, YieldExprData, MoveExprData, OutExprData, SizeofExprData, HiddenDerefData, HiddenStdConvData, MacroInvocationData, StringLiteralData, ArrowFunctionData, FunctionExprData, ActorDeclData, PropertyDeclData, DecoratedDeclData, BlockStmtData, ReturnStmtData, VariableDeclData, Type, TypeKind, Symbol, SymbolKind, SymbolState, BooleanLiteralData, collectConcatParts, JSXElementData, JSXFragmentData, JSXExpressionContainerData, JSXAttributeData, JSXSpreadAttributeData, ComputedPropertyData, AttachedOp, BuiltinKind } from "../ast/node";
import { getIdentId } from "./idents";
import { isAssignOp, isLogicalAssignOp } from "../ast/operators";
import { TokenKind, createToken } from "../lexer/token";
import { isJsKeptFunction, iterableElemType, signatureText, isLiteralKind, heldAt, isReadonlyArray, READONLY_ARRAY_WRITE, genericParamsOf, unownedSlotOf, ownedSlotOf, withoutOwned, isOwnedRef, peelTransparentInstance, isStdCollection, isTagCarriedUnion, symGenericParams, genericParamNamesOf, runtimeClassSym, soleUnionMember, isFunctionKind, isArrayShaped, inferredType, noneType, numberType, int32Type, float64Type, isFloatType, createReadonlyView, propagateReadonlyView, isReadonlyView, isNodeGraphType, createRef, createStruct, stringType, booleanType, charType, voidType, nullType, errorType, createArray, createTuple, isAtomicRef, createSpan, createFunction, createClosureType, closureStorageType, createPrimitive, anonStructName, isNumeric, isIntegerType, getElementType, getProperty, sizeOfType, typeNameOf, isIndexableMapType, unwrapRef, unwrapRefNullUnion, isDiscriminatedUnion, getDiscriminantName, findVariantByStringDiscriminant, findSharedStringDiscriminant, findSharedNumberDiscriminant, findVariantByNumberDiscriminant, findFieldInVariant, findUnionVariant, isAmbiguousVariant, hasGenericParams, getMinArity, setMinArity, skipModifier, createPromise, isAwaitable, isAffineAwaitable, awaitedType, asyncBodyType, isResult, getResultOkType, getAttachedOp, instantiateGenericBody, isStringLike, isPrimitiveKind, isStructType, isMaybeType, unwrapMaybeType, typeDisplayName, booleanLiteralValue, peelToStructOrUnion, unknownRefusal, unknownRefusalText, UnknownRefusal, smuggledIntoUnknown, objectConversion, ObjConv, isUnknownType, isUnresolvedType, distinctCallTarget, literalTagDiscriminant, withoutReadonlyView, isViewType, unwrapRefBase, spelled, peelThrough, PEEL_ALL, PEEL_ALIAS, literalBase, getResultErrType, isValuePointee, classParentOf, isNullableShape, isOutParam, distinctBody, genericInstanceMembers, functionSlotOf, holdsInferred, createNumberLiteral, numberLiteralBase, integerLiteralName, fractionLiteralName, widenNumberLiteralType, isIterator, isLockedRef, getBuiltinKind, withoutNullMember, nullableUnionOf, createUnion, isSendableFunction, copyTypeShallow, isLiteralSet, isEnumLiteral, withoutUnowned, classBodyOf, instantiatedUnionBehind, asyncIteratorYield, sendingIteratorSent, sendingAsyncIteratorSent, isGeneratorResult, generatorYieldType, generatorReturnType, asyncGeneratorReturnType, isSteppedIterator, findSharedBooleanDiscriminant, findVariantByBooleanDiscriminant } from "./types";
import { ScopeKind, SymbolFlag, defineSymbol, isCapturableValue, isCapturedAcross, isFrameValue, lookupSymbol, makeSymbol, makeSymbolState, openScope, closeScope, hasOverloads, hasFlag, isDeclaredCompileTime, setFlag, markConsumed, classDeclNodeOf, parentClassSymOf, isVisibleSymbol, scopeHolding, Scope, RoutineFlag, routineFlagSet } from "./symbol";
import { scratchOf, defaultsOf, flowMemosOf, stdSymbol, markUsedIn, noteDefaultSource, noteDefaultCheckedAtDeclaration, CheckerContext, Severity, addError, addErrorRange, addWarning, findAllExtensionsByName, resolveOperatorCall, resolveUserOperator, ExtensionMethod, isCancelled, filterExtsByReceiverType, getExtFnType, sgRecordSym, findExportedSymbol, isGenericFn, isEngineCheckMode, macroConverterFor, isGeneratorFlags, routineFlags, routineSuspends, refusesTypeAsValue, extDeclaresReceiver, addFatalError, hasAccessor, dispatchMethodOf, instantiationOf } from "./context";
import {
	isAssignable, isReinterpretUnsafe, isUnnamedShape,
	sameType, sameGenericBase, dropsReadonlyView, isValueStructDecl, sameNominal, expectsEnumMember, valueStructBaseDepth, numericConvRefuses, viewFieldNotHeld, numericRefusalReason, explainStructuralPrefix, fieldReprMismatch } from "./compat";
import { checkArcPointeeSendable } from "./sendable";
import { keyedProxyAccess, readIndexThroughProxy, refuseProxyOperator, updateThroughProxy, writeThroughProxy } from "./proxy";
import { destrIterates, destrPositionalElemType, destrIteratedElemType, destrRestElemType, viewTypeArgumentFault, distinctNumericBase, PEEL_MAX_DEPTH, isArrayType, typedArrayElement, isKeyConstraint, indexedAccessOf, createStringLiteral, createBooleanLiteral, numberLiteralTypeOf, enumMemberLiteralOf, evictionNeedsElementHook } from "./types";
import { isLocation, placeBehindAssertions, lvalueText, writeRefusal, readonlyPrefixType, readonlyRootType, writeThroughArc, WriteSite } from "./assignable";
import { annotatedType, resolveReturnAnnotation, predicateReturnOf, operandAt, builtinTypeNamed, resolveTypeExpr, resolveTypeExprs, ensureShaped, refuseUsedSuspendingViewParams, wrapModifierTypes, refuseViewField } from "./resolvePass";
import { cloneNodeForCheck, cloneNodeKeepSem } from "../monomorphize/clone";
import { findChar, splitTopLevel, parseNumberLiteral } from "../utils/string";
import { basename } from "std/fs/path";
import { checkPointerAddress } from "./pointerAddress";
import { markConsumedName, isConsumedName, reviveConsumedName, symbolConsumeKey, MOVED_PREFIX } from "./spawnAffinity";
import { forEachChild } from "../ast/visitor";
import { Overlap, Place, PlaceScope, RootKind, StepKind, overlap, placeOf, placesOf, readPlacesOf, placeScope, reachMemoOf, readsMovedValueThroughOwnCount } from "./places";
import { calledRoutineType, routineBody } from "./effects";
import { markInitialized, isInitialized, getDeclBlock, breaksBlock, BreakState } from "./initTracker";
import { bindContainerNames, releaseNames, paramSymbol } from "./bindNames";
import { getFlowTypeOfReference, isEndOfBodyReachable } from "./flow";
import { isTemplateSym, expandTemplate } from "./template";
import { slotRefuses, LAYOUT_DIFFERS_REASON, heldOfPlace, brandArrayBase, widenArrayBrand, releaseOwnedRead, storedTypeOfNullRead, branchFitsSlot, checkBitwiseOperands, checkNegatedIntLiteral, reportConstIndexBound, reportConstCast, tupleIndexType, checkRelationalOperands, checkBinaryOperands, recordLiteralContext, fitJoinedBranch, fitNode, inferBinaryOp, inferUnaryOp, isBitwiseAllowed, isBitwiseBinaryOp, isNodeIntLit, joinBranchTypes, branchContributesToJoin, literalFitsInType, narrowUnionToVariant, assertIntoNullable, checkedProjection, assertionNarrows, rejectBigIntMix, reportLiteralRange, cstringIntoStringHint, synthMaybeWrap, synthClosureThunk, synthStringify, tryAdoptAnonStruct, tryApplyConverter, convertsWithoutRoutine, operandConverter, slotTakesValue, reportedErrorSince, valueOfInPlace, ReadNeed, operandReadsValue, refuseFunctionTruthiness, isFunctionShaped, unaryArithFails, arrayIndexFails, widenVariantToUnion, wrapInConv, tagUnionMemberSlot, projectTagUnionMember, isSlotUnion, constantOperandAs, nullishPayloadType, exactConstantType, untypedIntegerLiteralType, wideOperandLiteralSlot, rejectLossyIntFloatMix, literalAdoptsFloat32, intLiteralExactInFloat, reportFloat32LiteralRange, constantAdoptsFloat32, compoundOperandRefuses, reportCompoundOperand, synthValueEquality, synthExplicitDump, objectPathHolders, isPayloadCarrier, isScalarPrimitive, narrowsToMember, isFittingNumericConstant, declaredTagUnionOf, settleYields, isBitwiseCompoundOp, compoundBase, refuseMixedSignedOperands, convertsBetweenUnions, unionConversionRefusal, convertUnionToUnion, nullableUnionPayloads, convertStoredUnionRead, heldInTarget, unionsOverlap, adoptLiteralArms, literalArmJoinsInto, fitLiteralArmInto, refuseDisjointStrings, fitComparedOperands, fitDistinctComparison, DistinctComparison, comparesAtBase, widenBrandOperands, typeofComparisonHint, UnionRead, readUnionOperand, integerLiteralText, convertedTo, wrapsIntoUnsignedTarget, rejectCharArith, rejectCharUnary, textlessValue, scalarConversionRefusal, scalarConversionReason, adoptLiteralTo, shortCircuitLeftShare, shortCircuitRightRuns, widenNumberLiteral, declaredTypeOfLocation, refuseMatchStructEquality, widenEqualityOperand, replaceWithCall, boundCallOf, refuseUninstantiatedGenericValue, refuseGenericRoutineBinding, openGenericRoutine, pickOverloadAsValue, instanceUnionBodies, sameDeclarationUnionBodies, attachAsyncGeneratorDriver, isGeneratorRoutine } from "./fit";
import { isUntypedIntegerConstant } from "./constFold";

// Extension receiver matching functions imported from context.ms (shared with LSP)

function literalElemType(el: Node): Type | null {
	if (el.kind != NodeKind.SpreadExpr) return el.nodeType;
	const tuple = spreadTuple(el);
	if (tuple != null) return joinBranchTypes(tuple.typeChildren);
	const arg = (el.data as SpreadExprData).spreadArg.nodeType;
	const src = arg != null ? withoutRef(peelTransparentInstance(withoutRef(arg))) : null;
	if (src != null && (src.kind == TypeKind.Array || src.kind == TypeKind.SizedArray || src.kind == TypeKind.Span)
			&& src.typeReturn != null) return isReadonlyView(arg) || isReadonlyView(src) ? propagateReadonlyView(src.typeReturn) : src.typeReturn;
	if (src != null && src.kind == TypeKind.String) return src;
	return el.nodeType;
}

function withoutRef(t: Type): Type {
	return t.kind == TypeKind.Ref && t.typeReturn != null ? t.typeReturn : t;
}

function spreadTuple(spread: Node): Type | null {
	const src = (spread.data as SpreadExprData).spreadArg.nodeType;
	const bare = src != null ? peelTransparentInstance(src) : null;
	return bare != null && bare.kind == TypeKind.Tuple && bare.typeChildren.length > 0 ? bare : null;
}

function fitTupleLength(ctx: CheckerContext, node: Node, elements: Node[], tuple: Type): void {
	for (const e of elements) { if (e.kind == NodeKind.SpreadExpr) return; }
	const required = getMinArity(tuple);
	const allowed = tuple.typeChildren.length;
	if (elements.length > allowed || elements.length < required) {
		const bound = elements.length > allowed ? "allows only " + String(allowed) : "requires " + String(required);
		addError(ctx, "Source has " + String(elements.length) + " element(s) but target '" + typeDisplayName(tuple) + "' " + bound,
			node.location.line, node.location.column);
		return;
	}
	while (elements.length < allowed) {
		const slot = tuple.typeChildren[elements.length];
		const lit = createNodeAt(NodeKind.NullLiteral, { nullPlaceholder: true }, node.location);
		checkExpr(ctx, lit, slot);
		elements.push(fitNode(ctx, lit, slot, lit.nodeType));
	}
}

function refuseSpreadElements(ctx: CheckerContext, spread: Node, elem: Type | null): void {
	const tuple = spreadTuple(spread);
	if (tuple == null) {
		refuseSpreadElement(ctx, spread, literalElemType(spread), elem);
		return;
	}
	for (const from of tuple.typeChildren) {
		if (refuseSpreadElement(ctx, spread, from, elem)) return;
	}
}

function refuseSpreadElement(ctx: CheckerContext, spread: Node, from: Type | null, elem: Type | null): boolean {
	if (from == null || elem == null || isUnresolvedType(from) || isUnresolvedType(elem)) return false;
	if (hasGenericParams(from) || hasGenericParams(elem) || (sameType(from, elem) && !dropsReadonlyView(from, elem))) return false;
	const numeric = isNumeric(from) && isNumeric(elem);
	const wraps = !numeric && (isMaybeType(elem) || (elem.kind == TypeKind.Union && unwrapRefNullUnion(elem) == null));
	if (numeric ? !numericConvRefuses(from, elem) : (!wraps && isAssignable(from, elem))) return false;
	const why = numeric ? `implicit ${typeDisplayName(from)} → ${typeDisplayName(elem)} conversion ${numericRefusalReason(from, elem)}`
		: wraps ? `each '${typeDisplayName(from)}' would have to be converted to '${typeDisplayName(elem)}'`
		: `'${typeDisplayName(from)}' is not assignable to '${typeDisplayName(elem)}'${explainStructuralPrefix(from, elem)}`;
	addError(ctx, `a spread copies its elements into the array as they are: ${why} — convert them first, e.g. with map`,
		spread.location.line, spread.location.column);
	return true;
}

function isComparisonOp(op: string): boolean {
	return op == "<" || op == "<=" || op == ">" || op == ">=" || op == "==" || op == "!=" || op == "===" || op == "!==";
}

function isStructOperand(t: Type): boolean {
	return isStructType(t) || (t.kind == TypeKind.GenericInstance && isStructType(t.typeReturn));
}

// Binds `node` to the operator routine the program declares for its operands, chosen in the scope
// the operator is written in, and returns the routine's result type; lowering calls the bound routine.
function bindDeclaredOperator(ctx: CheckerContext, node: Node, op: string, operands: Type[]): Type | null {
	if (ctx.extensionRegistry == null) return null;
	for (const t of operands) {
		if (!operandTypeSettled(t)) return null;
	}
	const ext = resolveUserOperator(ctx, op, operands);
	if (ext == null || preludeTextOperator(ctx, ext, op, operands) || comparesAtBase(ctx, ext.sym)) return null;
	const fnType = getExtFnType(ext);
	if (fnType == null || fnType.typeReturn == null) return null;
	node.flags = node.flags.incl(NodeFlag.UserOp);
	node.resolvedSym = ext.sym;
	return fnType.typeReturn;
}

// Overload scoring lets an operand of a generic parameter, of `unknown` or still inferred match any
// routine; such an operator binds in each instance, and an `unknown` operand is compared as itself,
// since a call refuses it for a typed parameter.
function operandTypeSettled(t: Readonly<Type>): boolean {
	return !hasGenericParams(t) && t.kind != TypeKind.Unknown && t.kind != TypeKind.Inferred && t.kind != TypeKind.None;
}

// Text operands keep the prelude's text operators built in, which constant folding and the Raiser
// rely on; a routine declared in scope for text operands is bound like any other.
function preludeTextOperator(ctx: CheckerContext, ext: ExtensionMethod, op: string, operands: Type[]): boolean {
	for (const t of operands) {
		if (!isStringLike(t)) return false;
	}
	const everywhere = resolveOperatorCall(null, ctx.extensionRegistry, op, operands);
	return everywhere != null && everywhere.sym == ext.sym;
}

// A compound assignment or an equality over operands of a declared type calls the routine its
// operator is declared by.
function bindAssignOrEqualityOperator(ctx: CheckerContext, node: Node, d: BinaryExprData, left: Type | null, right: Type | null): void {
	if (left == null || right == null || left.kind == TypeKind.Null || right.kind == TypeKind.Null) return;
	const op = d.operator;
	if (compoundBase(op) != op) {
		bindCompoundOperator(ctx, node, d, left, right);
		return;
	}
	if (op != "==" && op != "!=" && op != "===" && op != "!==") return;
	if (bindDeclaredOperator(ctx, node, op, [left, right]) == null && op == "===") bindDeclaredOperator(ctx, node, "==", [left, right]);
}

// Over a declared type an arithmetic compound assignment stores the result of its base operator's
// routine, as `a = a + b`; otherwise, or without that routine, it calls its own operator's routine.
function bindCompoundOperator(ctx: CheckerContext, node: Node, d: BinaryExprData, left: Type, right: Type): void {
	const base = compoundBase(d.operator);
	const derives = base == "+" || base == "-" || base == "*" || base == "/" || base == "%";
	if (derives && !isBuiltinOperand(left) && (d.left.kind == NodeKind.Identifier || d.left.kind == NodeKind.MemberExpr)
		&& bindDeclaredOperator(ctx, node, base, [left, right]) != null) {
		node.flags = node.flags.incl(NodeFlag.UserOpStores);
		return;
	}
	bindDeclaredOperator(ctx, node, d.operator, [left, right]);
}

function isBuiltinOperand(t: Type): boolean {
	let cur: Type | null = peelTransparentInstance(peelThrough(t, PEEL_ALIAS) ?? t);
	while (cur != null && cur.typeReturn != null
		&& (cur.kind == TypeKind.Sink || cur.kind == TypeKind.Lent || cur.kind == TypeKind.Ref || cur.kind == TypeKind.Ptr)) {
		cur = cur.typeReturn;
	}
	return cur != null && ((isNumeric(cur) && cur.kind != TypeKind.Char) || cur.kind == TypeKind.Boolean);
}

function markAssignedTargets(ctx: CheckerContext, target: Node): void {
	if (target.kind == NodeKind.Identifier) markInitialized(ctx.initTracker, (target.data as IdentifierData).name);
	else if (target.kind == NodeKind.SpreadExpr) markAssignedTargets(ctx, (target.data as SpreadExprData).spreadArg);
	else if (target.kind == NodeKind.ArrayLiteral) for (const el of (target.data as ArrayLiteralData).elements) markAssignedTargets(ctx, el);
}

const NOT_A_LOCATION = "this expression cannot be assigned to — it is not a variable, nor a field or element reached from one or through a reference";
export const REST_NOT_LAST = "A rest element must be last in a destructuring pattern.";

function checkAssignTarget(ctx: CheckerContext, target: Node): void {
	if (target.kind != NodeKind.ArrayLiteral) {
		if (target.kind == NodeKind.Identifier) ctx.initTracker.assignTarget = target;
		const savedDefinite = ctx.initTracker.definiteTarget;
		ctx.initTracker.definiteTarget = target;
		checkExpr(ctx, target, null);
		ctx.initTracker.assignTarget = null;
		ctx.initTracker.definiteTarget = savedDefinite;
		const k = target.kind;
		if (k != NodeKind.Identifier && k != NodeKind.MemberExpr && k != NodeKind.ArrayAccess && k != NodeKind.ObjectLiteral) {
			addError(ctx, "a destructuring assignment target must be a variable, a field or an element", target.location.line, target.location.column);
		} else {
			refuseTargetWrite(ctx, target, "=", null);
		}
		return;
	}
	const d = target.data as ArrayLiteralData;
	const types: Unowned<Type>[] = [];
	let restElem: Type | null = null;
	let untyped = false;
	for (let i = 0; i < d.elements.length; i += 1) {
		const el = d.elements[i];
		if (el.kind == NodeKind.SpreadExpr && i != d.elements.length - 1) {
			addError(ctx, REST_NOT_LAST, el.location.line, el.location.column);
			untyped = true;
			continue;
		}
		if (el.kind == NodeKind.SpreadExpr) {
			checkAssignTarget(ctx, (el.data as SpreadExprData).spreadArg);
			el.nodeType = inferredType();
			restElem = literalElemType(el);
			continue;
		}
		checkAssignTarget(ctx, el);
		if (el.nodeType == null) { untyped = true; continue; }
		types.push(el.nodeType);
	}
	if (untyped) {
		target.nodeType = errorType();
		return;
	}
	let shared: Type | null = restElem != null ? restElem : (types.length > 0 ? types[0] : null);
	for (const t of types) {
		if (shared == null || !sameType(t, shared)) { shared = null; break; }
	}
	if (shared != null) {
		target.nodeType = createRef(createArray(shared));
	} else if (restElem == null) {
		target.nodeType = createTuple(types);
	} else {
		addError(ctx, "a rest element in a destructuring assignment needs every other target to have its element type", target.location.line, target.location.column);
		target.nodeType = errorType();
	}
}

function refuseImportWrite(ctx: CheckerContext, target: Node): boolean {
	if (target.kind != NodeKind.Identifier || target.resolvedSym == null || !ctx.importSet.has(target.resolvedSym)) return false;
	addError(ctx, `Cannot assign to '${(target.data as IdentifierData).name}' because it is an import.`, target.location.line, target.location.column);
	return true;
}

function reportArcWrite(ctx: CheckerContext, target: Node): void {
	addError(ctx, "cannot write through 'Arc<T>' — SHARE is immutable; shared mutable state is Locked<T> (PARALOCK Amendment I)",
		target.location.line, target.location.column);
}

function reportReadonlyWrite(ctx: CheckerContext, ro: Type, verb: string, line: int32, column: int32): void {
	const why = isReadonlyArray(ro) ? READONLY_ARRAY_WRITE : " — a read-only view never converts back to the mutable type (PARALOCK E24)";
	addError(ctx, "cannot " + verb + " " + typeDisplayName(withoutUnowned(ro)) + why, line, column);
}

function reportSharedWrite(ctx: CheckerContext, target: Node): void {
	if (writeThroughArc(target)) { reportArcWrite(ctx, target); return; }
	const ro = readonlyPrefixType(target);
	if (ro != null) {
		reportReadonlyWrite(ctx, ro, "write through", target.location.line, target.location.column);
		return;
	}
	const refusal = writeRefusal(target, WriteSite.Assign);
	if (refusal != null) addError(ctx, refusal, target.location.line, target.location.column);
}

function refuseTargetWrite(ctx: CheckerContext, target: Node, operator: string, storedValue: Node | null): boolean {
	const errorsBefore = ctx.errors.length;
	if (target.kind == NodeKind.ArrayLiteral || target.kind == NodeKind.ObjectLiteral) {
		const parts = target.kind == NodeKind.ArrayLiteral ? (target.data as ArrayLiteralData).elements : (target.data as ObjectLiteralData).properties;
		for (const part of parts) refuseTargetWrite(ctx, part.kind == NodeKind.SpreadExpr ? (part.data as SpreadExprData).spreadArg : part, "=", null);
		return ctx.errors.length > errorsBefore;
	}
	if (!refuseImportWrite(ctx, target)) reportSharedWrite(ctx, target);
	if (!isLocation(target) && target.nodeType != null && target.nodeType.kind != TypeKind.Error) {
		addError(ctx, NOT_A_LOCATION, target.location.line, target.location.column);
	}
	if (target.kind != NodeKind.MemberExpr) return ctx.errors.length > errorsBefore;
	const md = target.data as MemberExprData;
	reportReadonlyField(ctx, target);
	if (md.property == "length" && md.object.nodeType != null) {
		if (isStringLike(md.object.nodeType) || md.object.nodeType.kind == TypeKind.CString) {
			addError(ctx, "cannot assign to 'length' on string (strings are immutable)", target.location.line, target.location.column);
		} else if (md.object.nodeType.kind == TypeKind.SizedArray) {
			addError(ctx, "cannot modify 'length' on fixed-size array", target.location.line, target.location.column);
		} else if (peelTransparentInstance(unwrapRef(md.object.nodeType)).kind == TypeKind.Tuple) {
			addError(ctx, "cannot assign to 'length' on a tuple: its length is the number of its elements", target.location.line, target.location.column);
		} else if (md.object.nodeType.kind == TypeKind.Array && operator != "=") {
			addError(ctx, "compound assignment to 'length' is not allowed; use 'arr.length = arr.length " + operator.slice(0, operator.length - 1) + " n' instead", target.location.line, target.location.column);
		}
		refuseLengthGrowth(ctx, target, operator == "=" ? storedValue : null, md.object.nodeType);
	}
	const discUnion = literalDiscriminantOwner(md);
	if (discUnion != null) {
		addError(ctx, `cannot assign to '${md.property}': it is the discriminant of '${typeDisplayName(discUnion)}' — assign a whole value of the other variant instead`,
			target.location.line, target.location.column);
	}
	const recvType = md.object.nodeType;
	if (target.nodeType != null && isUnresolvedType(target.nodeType) && recvType != null
			&& !hasAccessor(ctx, recvType, "set_" + md.property) && hasAccessor(ctx, recvType, "get_" + md.property)) {
		addError(ctx, `Cannot assign to '${md.property}' because it is a read-only property: it has a getter and no setter`, target.location.line, target.location.column);
	}
	return ctx.errors.length > errorsBefore;
}

function literalDiscriminantOwner(md: MemberExprData): Type | null {
	let obj = md.object;
	while (obj.kind == NodeKind.HiddenDeref || obj.kind == NodeKind.HiddenSubConv || obj.kind == NodeKind.HiddenStdConv) {
		obj = obj.kind == NodeKind.HiddenDeref ? (obj.data as HiddenDerefData).expr : (obj.data as HiddenStdConvData).convExpr;
	}
	const declared = obj.resolvedSym != null && (obj.kind == NodeKind.Identifier || obj.kind == NodeKind.MemberExpr) ? obj.resolvedSym.symbolType : obj.nodeType;
	const u = peelToStructOrUnion(declared);
	if (u == null || u.kind != TypeKind.Union) return null;
	return literalTagDiscriminant(u) == md.property ? u : null;
}

function readonlyFieldDeclarer(classSym: Symbol, propName: string): Symbol {
	let sym = classSym;
	let depth = 0;
	while (sym != null && depth < 64) {
		const decl = classDeclNodeOf(sym);
		if (decl == null) return declaresReadonlyField(sym, propName) ? sym : null as unknown as Symbol;
		const body = decl.kind == NodeKind.ClassDecl ? membersOf(decl) : (decl.data as ActorDeclData).actorBody;
		for (const m of body) {
			let prop = m;
			if (prop.kind == NodeKind.DecoratedDecl) {
				const dd = prop.data as DecoratedDeclData;
				if (dd.decoratedNode != null) prop = dd.decoratedNode;
			}
			if (prop.kind != NodeKind.PropertyDecl) continue;
			const pd = prop.data as PropertyDeclData;
			if (pd.propName != propName) continue;
			return pd.propIsReadonly ? sym : (null as unknown as Symbol);
		}
		sym = parentClassSymOf(sym);
		depth += 1;
	}
	return null as unknown as Symbol;
}

function isDeclaringStaticBlockWrite(ctx: CheckerContext, declaring: Symbol): boolean {
	const cls = ctx.staticBlockClass;
	if (cls == null) return false;
	return cls == declaring || classDeclNodeOf(cls) == classDeclNodeOf(declaring);
}

function isDeclaringCtorThisWrite(ctx: CheckerContext, object: Node, declaring: Symbol): boolean {
	let receiverNode = object;
	while (receiverNode != null && receiverNode.kind == NodeKind.HiddenDeref) {
		receiverNode = (receiverNode.data as HiddenDerefData).expr;
	}
	if (receiverNode == null || receiverNode.kind != NodeKind.Identifier) return false;
	if ((receiverNode.data as IdentifierData).name != "this") return false;
	const fn = ctx.currentFunction;
	if (fn == null || fn.declNode == null || fn.declNode.kind != NodeKind.ConstructorDecl) return false;
	if (fn.symbolType == null || fn.symbolType.kind != TypeKind.Function || fn.symbolType.typeChildren.length == 0) return false;
	const receiver = unwrapRef(fn.symbolType.typeChildren[0]);
	if (receiver == null || receiver.sym == null) return false;
	return receiver.sym == declaring || classDeclNodeOf(receiver.sym) == classDeclNodeOf(declaring);
}

function isReadonlyAttachedStatic(owner: Node, field: Symbol | null): boolean {
	if (owner.resolvedSym == null || owner.resolvedSym.symbolKind != SymbolKind.Function) return false;
	if (field == null || field.declNode == null || field.declNode.kind != NodeKind.PropertyDecl) return false;
	return (field.declNode.data as PropertyDeclData).propIsReadonly;
}

function refuseNamespaceWrite(ctx: CheckerContext, target: Node): boolean {
	const object = (target.data as MemberExprData).object;
	const viaNamespace = (object.resolvedSym != null && object.resolvedSym.symbolKind == SymbolKind.Module)
		|| (object.nodeType != null && object.nodeType.kind == TypeKind.Module);
	if (!viaNamespace) return false;
	addError(ctx, `cannot assign to '${(target.data as MemberExprData).property}' because it is a read-only property of a module namespace: only the module that declares it can write it`,
		target.location.line, target.location.column);
	return true;
}

export function reportReadonlyField(ctx: CheckerContext, target: Node): void {
	const md = target.data as MemberExprData;
	if (refuseNamespaceWrite(ctx, target)) return;
	if (md.object.nodeType == null) return;
	if (isReadonlyAttachedStatic(md.object, target.resolvedSym)) {
		addError(ctx, `cannot assign to '${md.property}' because it is a read-only property`,
			target.location.line, target.location.column);
		return;
	}
	const literalOwner = peelToStructOrUnion(md.object.nodeType);
	if (literalOwner != null && literalOwner.readonlyFields != null && literalOwner.readonlyFields.includes(md.property)) {
		addError(ctx, `cannot assign to '${md.property}' because it is a read-only property`,
			target.location.line, target.location.column);
		return;
	}
	let ownerType = md.object.nodeType;
	if (ownerType.kind == TypeKind.Ref && ownerType.typeReturn != null) ownerType = ownerType.typeReturn;
	if (ownerType.sym == null) return;
	if (ownerType.sym.symbolKind == SymbolKind.Actor && md.property == "pid") {
		addError(ctx, `cannot assign to 'pid' because it is a read-only property`,
			target.location.line, target.location.column);
	}
	const declaring = readonlyFieldDeclarer(ownerType.sym, md.property);
	if (declaring == null || isDeclaringCtorThisWrite(ctx, md.object, declaring)) return;
	if (!isDeclaringStaticBlockWrite(ctx, declaring)) {
		addError(ctx, `cannot assign to '${md.property}' because it is a read-only property`,
			target.location.line, target.location.column);
	} else if (target.resolvedSym != null && target.resolvedSym.symFlags.has(SymbolFlag.Static)) {
		setFlag(target.resolvedSym, SymbolFlag.Mutable);
	}
}

// ===== Expression Checker =====




function checkedInstanceSym(ctx: CheckerContext, target: Type | null): Symbol | null {
	const held = target != null ? skipModifier(target) : null;
	const ref = held != null && held.kind == TypeKind.Union ? unwrapRefNullUnion(held) : held;
	const body = ref != null && ref.kind == TypeKind.Ref ? ref.typeReturn : null;
	if (body == null || body.kind != TypeKind.GenericInstance) return null;
	const cls = runtimeClassSym(body);
	if (cls == null) return null;
	const names = splitTopLevel(genericParamNamesOf(symGenericParams(cls)), ",").map((n: string): string => n.trim());
	return instantiateClassConstructor(cls, names, body.typeChildren, ctx);
}

function stampCheckedInstance(ctx: CheckerContext, node: Node, target: Type): void {
	const instance = checkedInstanceSym(ctx, target);
	if (instance == null) return;
	if (node.typeExpr == null) node.typeExpr = createNodeAt(NodeKind.Identifier, { name: instance.name } as IdentifierData, node.location);
	node.typeExpr!.resolvedSym = instance;
}

export function checkExpr(ctx: CheckerContext, node: Node, expectedType: Type | null): void {
	if (node == null) return;
	if (node.flags.has(NodeFlag.Sem) && node.nodeType != null) return;
	if (isCancelled(ctx.cancelCtx, ctx.cancelVersion)) { node.nodeType = errorType(); return; }
	const slotType = node.flags.has(NodeFlag.Folded) && node.nodeType != null
		? node.nodeType
		: (expectedType != null && (expectedType.kind == TypeKind.Sink || expectedType.kind == TypeKind.Lent) && expectedType.typeReturn != null)
		? expectedType.typeReturn
		: expectedType;
	const recordsWereOff = ctx.symRecordsOff;
	ctx.symRecordsOff = node.flags.has(NodeFlag.FromTemplate);
	checkExprInner(ctx, node, slotType != null ? withoutUnowned(slotType) : slotType);
	if (node.nodeType != null && joinsValues(node)) node.nodeType = withoutUnowned(node.nodeType);
	ctx.symRecordsOff = recordsWereOff;
	viewThroughReadonlyBase(node);
	node.flags = node.flags.incl(NodeFlag.Sem);
	derefBorrowResult(node);
	checkOverloadResult(ctx, node);
}

function joinsValues(node: Node): boolean {
	if (node.kind == NodeKind.ConditionalExpr) return true;
	if (node.kind != NodeKind.BinaryExpr) return false;
	const op = (node.data as BinaryExprData).operator;
	return op == "??" || op == "||" || op == "&&";
}

function checkOverloadResult(ctx: CheckerContext, node: Node): void {
	if (node.kind != NodeKind.CallExpr || !node.flags.has(NodeFlag.ObjCheck)) return;
	node.flags = node.flags.excl(NodeFlag.ObjCheck);
	if (node.nodeType == null) return;
	const routine = calledRoutineType(node);
	const ran = routine != null ? routine.typeReturn : null;
	const result = node.nodeType;
	if (ran == null || hasGenericParams(ran) || hasGenericParams(result) || sameType(ran, result) || objectConversion(ran, result) != ObjConv.Checked) return;
	const call = createNodeAt(NodeKind.CallExpr, node.data, node.location);
	call.nodeType = ran;
	call.resolvedSym = node.resolvedSym;
	call.flags = node.flags;
	call.typeExpr = node.typeExpr;
	call.typeArg = node.typeArg;
	call.typeExprs = node.typeExprs;
	call.flowNode = node.flowNode;
	node.kind = NodeKind.TypeAssertion;
	node.data = { asExpr: call, asType: typeDisplayName(result) } as TypeAssertionData;
	node.resolvedSym = null;
	node.typeExprs = null;
	node.typeArg = "";
	node.typeExpr = createNodeAt(NodeKind.Identifier, { name: typeDisplayName(result) } as IdentifierData, node.location);
	node.typeExpr!.flags = node.typeExpr!.flags.incl(NodeFlag.BoundSym);
	node.typeExpr!.nodeType = result;
	node.flags = (0 as BitSet<NodeFlag>).incl(NodeFlag.Sem).incl(NodeFlag.ObjCheck);
	stampCheckedInstance(ctx, node, result);
}

function derefBorrowResult(node: Node): void {
	const view = node.nodeType;
	if (node.kind != NodeKind.CallExpr || view == null || view.kind != TypeKind.Borrow || view.typeReturn == null) return;
	const call = createNodeAt(NodeKind.CallExpr, node.data, node.location);
	call.nodeType = view;
	call.resolvedSym = node.resolvedSym;
	call.flags = node.flags;
	call.typeExpr = node.typeExpr;
	call.typeArg = node.typeArg;
	call.typeExprs = node.typeExprs;
	call.flowNode = node.flowNode;
	node.kind = NodeKind.HiddenDeref;
	node.data = { expr: call };
	node.nodeType = view.typeReturn;
	node.resolvedSym = null;
	node.typeExpr = null;
	node.flags = (0 as BitSet<NodeFlag>).incl(NodeFlag.Sem);
}

function viewThroughReadonlyBase(node: Node): void {
	if (node.nodeType == null) return;
	let base: Node | null = null;
	if (node.kind == NodeKind.MemberExpr) base = (node.data as MemberExprData).object;
	else if (node.kind == NodeKind.ArrayAccess) base = (node.data as ArrayAccessData).array;
	if (base == null) return;
	let ro = base.nodeType != null && isReadonlyView(base.nodeType);
	if (!ro && base.kind == NodeKind.HiddenDeref) {
		const inner = (base.data as HiddenDerefData).expr;
		ro = inner != null && inner.nodeType != null && isReadonlyView(inner.nodeType);
	}
	if (ro) node.nodeType = propagateReadonlyView(node.nodeType);
}


function converterSlotTarget(t: Type): Type {
	if (isMaybeType(t)) {
		const payload = unwrapMaybeType(t);
		if (payload != null) return payload;
	}
	const refPayload = unwrapRefNullUnion(t);
	if (refPayload != null) return refPayload;
	return t;
}

function reportUnconsumedJsx(ctx: CheckerContext, node: Node, what: string, expectedType: Type | null): void {
	if (ctx.jsxMacroArgDepth == 0) {
		let msg = what + " must be consumed by a macro (it produces a compile-time Node)";
		if (expectedType != null && !isUnresolvedType(expectedType)) {
			msg = msg + "; import a converter targeting '" + typeDisplayName(converterSlotTarget(expectedType)) + "' to lower it at this boundary";
		}
		addError(ctx, msg, node.location.line, node.location.column);
	}
}

// Converter boundary lowering (LANG-JSX.md): JSX at a settled expected-runtime-type position
// rewrites in place into a MacroInvocation of the in-scope converter for that target, then
// re-checks — the eager-expansion branch expands and re-checks against the same expected type.
// Never fires inside macro args (jsxMacroArgDepth) or where no expected type is settled.
function tryConverterAtBoundary(ctx: CheckerContext, node: Node, expectedType: Type | null): boolean {
	if (expectedType == null) return false;
	if (isUnresolvedType(expectedType) || expectedType.kind == TypeKind.GenericParam) return false;
	if (ctx.jsxMacroArgDepth > 0) return false;
	const convSym = macroConverterFor(ctx, converterSlotTarget(expectedType));
	if (convSym == null || macroDeclOf(convSym) == null) return false;
	markUsedIn(ctx, convSym);
	const jsxArg = createNodeAt(node.kind, node.data, node.location);
	jsxArg.typeExpr = node.typeExpr;
	node.kind = NodeKind.MacroInvocation;
	node.data = { macroName: convSym.name, macroArgs: [jsxArg], macroHasParens: true };
	node.nodeType = null as unknown as Type;
	node.resolvedSym = convSym;
	node.flags = 0 as BitSet<NodeFlag>;
	node.variantSlot = 0;
	checkExpr(ctx, node, expectedType);
	return true;
}

// Record the JSX tag's base name as a symbol reference for LSP go-to-def / rename. An uppercase
// tag is a component reference (binds to the function symbol); a lowercase tag is a platform
// string (no binding). node.typeExpr is the positioned Identifier the parser stored for the tag.
export function jsxComponentSym(ctx: CheckerContext, node: Node): Symbol | null {
	const path = jsxTagPath(ctx, node);
	const segments = (node.data as JSXElementData).jsxTag.split(".").length;
	return path.length == segments ? path[path.length - 1] : null;
}

// The symbols a component tag names, one per resolved segment: TS reads `<Ui.Card>` as the value
// `Ui.Card` and a simple tag as a value only when it is capitalised. A segment that does not
// resolve ends the path quietly, because the consuming macro decides what an unbound tag means.
export function jsxTagPath(ctx: CheckerContext, node: Node): Symbol[] {
	const path: Symbol[] = [];
	if (node.typeExpr == null) return path;
	const segments = (node.data as JSXElementData).jsxTag.split(".");
	const base = (node.typeExpr.data as IdentifierData).name;
	const capitalised = base.byteLength > 0 && base.byteAt(0) >= "A".code && base.byteAt(0) <= "Z".code;
	if (segments.length == 1 && !capitalised) return path;
	let sym: Symbol | null = lookupSymbol(ctx.table, base);
	let i = 1;
	while (sym != null) {
		path.push(sym);
		if (i >= segments.length || sym.symbolKind != SymbolKind.Module || sym.modulePath == "") break;
		const member = findExportedSymbol(ctx.exportRegistry, sym.modulePath, segments[i]);
		sym = member != null ? member.sym : null;
		i += 1;
	}
	return path;
}

export function recordJsxTagSym(ctx: CheckerContext, node: Node, withProps: boolean): void {
	if (node.typeExpr == null) return;
	const tag = node.typeExpr;
	const base = (tag.data as IdentifierData).name;
	const dotted = (node.data as JSXElementData).jsxTag.indexOf(".") >= 0;
	const intrinsics = withProps && !dotted ? jsxNamespaceMember(ctx, "IntrinsicElements") : null;
	if (intrinsics != null) ensureShaped(intrinsics, ctx);
	const path = jsxTagPath(ctx, node);
	for (let i = 0; i < path.length && tag.paramLocations != null && i < tag.paramLocations.length; i += 1) {
		const at = tag.paramLocations[i];
		sgRecordSym(ctx, at.line, at.column, at.column + path[i].name.byteLength, path[i], path[i].symbolType, path[i].symbolKind, path[i].name, "", false);
	}
	const sym = jsxComponentSym(ctx, node);
	if (sym != null) {
		tag.resolvedSym = sym;
		const fn = sym.symbolType;
		if (withProps && fn != null && fn.kind == TypeKind.Function && fn.typeChildren != null && fn.typeChildren.length > 0) recordJsxAttrs(ctx, node, fn.typeChildren[0]);
	} else if (intrinsics != null) {
		const attrs = recordJsxProperty(ctx, intrinsics.symbolType, base, tag.location);
		if (attrs != null) recordJsxAttrs(ctx, node, attrs);
	}
	// The tag's contextual type (TS completes a tag from IntrinsicElements' properties). Its span
	// includes the column after the name, where the cursor sits while the tag is typed; recorded
	// after the tag's own symbol so hover keeps finding that first.
	if (intrinsics != null) {
		sgRecordSym(ctx, tag.location.line, tag.location.column, tag.location.column + base.byteLength + 1,
			null, intrinsics.symbolType, SymbolKind.Interface, "", intrinsics.name, false);
	}
}

// TS resolves a lowercase tag as a property of `JSX.IntrinsicElements`, taking `JSX` from the
// module of the element's factory, else from scope; the consumer macro is that factory here.
function jsxNamespaceMember(ctx: CheckerContext, name: string): Symbol | null {
	const consumer = ctx.jsxConsumer;
	let ns: Symbol | null = null;
	if (consumer != null && consumer.modulePath != "") {
		const exported = findExportedSymbol(ctx.exportRegistry, consumer.modulePath, "JSX");
		if (exported != null) ns = exported.sym;
	}
	if (ns == null) ns = lookupSymbol(ctx.table, "JSX");
	if (ns == null || ns.symbolKind != SymbolKind.Module || ns.modulePath == "") return null;
	const member = findExportedSymbol(ctx.exportRegistry, ns.modulePath, name);
	return member != null ? member.sym : null;
}

function recordJsxProperty(ctx: CheckerContext, owner: Type, name: string, loc: SourceLocation): Type | null {
	const t = getProperty(peelToStructOrUnion(owner), name);
	if (isUnresolvedType(t)) return null;
	const container = declaringSymOf(owner);
	const declarer = fieldDeclarer(container, name);
	const fieldSym = makeSymbolState(name, SymbolKind.Property, t, false, SymbolState.Shaped);
	inheritContainerInfo(fieldSym, container);
	sgRecordSym(ctx, loc.line, loc.column, loc.column + name.byteLength, fieldSym, t, SymbolKind.Property, name, declarer != null ? declarer.name : "", false);
	return t;
}

// An element's attributes are the properties of its props type: an intrinsic tag's field type,
// a function component's first parameter. The props type is also the contextual type of the
// attributes, recorded at the element's `<` for attribute completion.
function recordJsxAttrs(ctx: CheckerContext, node: Node, props: Type): void {
	const at = node.location;
	sgRecordSym(ctx, at.line, at.column, at.column + 1, null, props, SymbolKind.Interface, "", "", false);
	for (const attr of (node.data as JSXElementData).jsxAttrs) {
		if (attr.kind == NodeKind.JSXAttribute) recordJsxProperty(ctx, props, (attr.data as JSXAttributeData).jsxAttrName, attr.location);
	}
}


function admitsNull(t: Type | null): boolean {
	const inner = skipModifier(t);
	return inner != null && (isUnknownType(inner) || isNullableShape([inner]));
}

function isLocalToFunction(ctx: CheckerContext, name: string, sym: Symbol): boolean {
	const nameId = getIdentId(ctx.table.identCache, name);
	let scope = ctx.table.current;
	while (scope != null) {
		if (scope.scopeKind == ScopeKind.Module || scope.scopeKind == ScopeKind.Global) return false;
		if (scope.symbols.get(nameId) == sym) return true;
		if (scope.scopeKind == ScopeKind.Function) return false;
		scope = scope.parent;
	}
	return false;
}

function crossesFunction(ctx: CheckerContext, name: string, sym: Symbol): boolean | null {
	const nameId = getIdentId(ctx.table.identCache, name);
	let crossed = false;
	let scope = ctx.table.current;
	while (scope != null && scope.symbols.get(nameId) != sym) {
		if (scope.scopeKind == ScopeKind.Function) crossed = true;
		scope = scope.parent;
	}
	return scope == null ? null : crossed;
}

function capturesView(ctx: CheckerContext, sym: Symbol, crossed: boolean): boolean {
	const suspended = !crossed && sym.symbolKind == SymbolKind.Parameter &&
		routineSuspends(ctx.currentFunction);
	return (crossed || suspended) && isViewType(sym.symbolType);
}

function viewTypeText(t: Type | null): string {
	if (t == null || t.typeReturn == null) return typeDisplayName(t);
	return match (t.kind) {
		TypeKind.Array => `Vec<${viewTypeText(t.typeReturn)}>`,
		TypeKind.Span => `Span<${viewTypeText(t.typeReturn)}>`,
		_ => typeDisplayName(t),
	};
}

function viewCaptureRefusal(ctx: CheckerContext, name: string, sym: Symbol): string {
	const t = sym.symbolType;
	const shown = t.kind == TypeKind.Var && t.typeReturn != null ? t.typeReturn : t;
	const decl = sym.declNode;
	const at = decl != null && decl.kind == NodeKind.VariableDecl
		? (decl.data as VariableDeclData).nameLocation
		: sym.location;
	const file = basename(ctx.modulePath);
	const where = at != null ? `${file}(${at.line}, ${at.column})` : file;
	const hint = t.kind == TypeKind.Var && shown.kind == TypeKind.Ref
		? `drop the parameter modifier: a ${viewTypeText(shown)} is already shared by reference`
		: "return the value instead";
	return `'${name}' is of type <${viewTypeText(shown)}> which cannot be captured` +
		` as it would violate memory safety, declared here: ${where}; ${hint}`;
}

function typeLiteralAgainstPayload(ctx: CheckerContext, node: Node, expectedType: Type | null): boolean {
	if (expectedType == null || !isMaybeType(expectedType) || expectedType.typeReturn == null) return false;
	checkExprInner(ctx, node, expectedType.typeReturn);
	return true;
}

// Internal: compute type for node. All match arms and sub-functions return Type.
function checkExplicitDeref(ctx: CheckerContext, node: Node, target: Node): void {
	const written = target.nodeType;
	const ptr = written == null ? null : withoutReadonlyView(written);
	const pointee = ptr != null && (ptr.kind == TypeKind.Ptr || ptr.kind == TypeKind.Ref) ? ptr.typeReturn : null;
	if (pointee == null || !derefablePointee(ptr!, pointee)) {
		addError(ctx, explicitDerefRefusal(ptr, pointee), node.location.line, node.location.column);
		node.nodeType = errorType();
		return;
	}
	node.nodeType = isReadonlyView(written) ? propagateReadonlyView(pointee) : pointee;
}

function explicitDerefRefusal(ptr: Type | null, pointee: Type | null): string {
	if (ptr == null) return "'x[]' dereferences a Ptr<T> or a Ref<T>; this operand has no type";
	if (ptr.kind == TypeKind.Ptr) return "'x[]' cannot dereference Ptr<void>; cast it to a Ptr<T> first";
	if (pointee == null) return "'x[]' dereferences a Ptr<T> or a Ref<T>; this operand is " + typeDisplayName(ptr) + ", a value";
	const shown = ptr.sym != null ? ptr.sym.name : pointee.sym != null ? pointee.sym.name : typeDisplayName(ptr);
	return "'x[]' dereferences a Ptr<T> or a Ref<T>; this operand is " + shown + ", which is already a reference: use it without '[]'";
}

function derefablePointee(ptr: Type, pointee: Type): boolean {
	if (pointee.kind == TypeKind.Void) return false;
	if (ptr.kind == TypeKind.Ptr) return true;
	return isValuePointee(pointee);
}

function checkExprInner(ctx: CheckerContext, node: Node, expectedType: Type | null): void {
	if (startsOptionalChain(node)) { checkOptionalChain(ctx, node, expectedType); return; }
	checkExprKind(ctx, node, expectedType);
}

function checkExprKind(ctx: CheckerContext, node: Node, expectedType: Type | null): void {
	const result = match (node.kind) {
		NodeKind.NumberLiteral => { checkNumberLiteral(ctx, node, expectedType); return; },
		NodeKind.BigIntLiteral => {
			node.nodeType = createPrimitive(TypeKind.BigInt);
			return;
		},
		NodeKind.StringLiteral => { checkStringLiteral(ctx, node, expectedType); return; },
		NodeKind.BooleanLiteral => { checkBooleanLiteral(ctx, node, expectedType); return; },
		NodeKind.NullLiteral => nullType(),
		NodeKind.QuoteExpr => {
			if (tryConverterAtBoundary(ctx, node, expectedType)) { return; }
			reportUnconsumedJsx(ctx, node, "quote", expectedType);
			node.nodeType = noneType(); return;
		},
		NodeKind.RegexLiteral | NodeKind.JSXText => noneType(),
		// JSX is a compile-time `Node` (like quote {}) — typed unknown, consumed by a macro before
		// codegen. Still walk the embedded expressions/attribute values so their symbols resolve.
		NodeKind.JSXElement => {
			const d = node.data as JSXElementData;
			recordJsxTagSym(ctx, node, ctx.jsxMacroArgDepth > 0);
			if (tryConverterAtBoundary(ctx, node, expectedType)) { return; }
			reportUnconsumedJsx(ctx, node, "JSX expression", expectedType);
			checkJsxConsumed(ctx, d.jsxAttrs);
			checkJsxConsumed(ctx, d.jsxChildren);
			node.nodeType = noneType(); return;
		},
		NodeKind.JSXFragment => {
			const d = node.data as JSXFragmentData;
			if (tryConverterAtBoundary(ctx, node, expectedType)) { return; }
			reportUnconsumedJsx(ctx, node, "JSX fragment", expectedType);
			checkJsxConsumed(ctx, d.jsxFragChildren);
			node.nodeType = noneType(); return;
		},
		NodeKind.JSXExpressionContainer => {
			const d = node.data as JSXExpressionContainerData;
			checkExpr(ctx, d.jsxExpr, null);
			node.nodeType = noneType(); return;
		},
		NodeKind.JSXAttribute => {
			const d = node.data as JSXAttributeData;
			checkExpr(ctx, d.jsxAttrValue, null);
			node.nodeType = noneType(); return;
		},
		NodeKind.JSXSpreadAttribute => {
			const d = node.data as JSXSpreadAttributeData;
			checkExpr(ctx, d.jsxSpreadArg, null);
			node.nodeType = noneType(); return;
		},
		NodeKind.ComputedProperty => {
			const d = node.data as ComputedPropertyData;
			if (ctx.jsxMacroArgDepth == 0) {
				addError(ctx, "a computed key must be a string literal: an object literal's fields are fixed at compile time; use a Map<string, T> for keys known only at run time",
					node.location.line, node.location.column);
			}
			checkExpr(ctx, d.computedKey, null);
			checkExpr(ctx, d.computedValue, null);
			node.nodeType = noneType(); return;
		},
		NodeKind.SpliceMany => { checkSpliceMany(ctx, node, expectedType); return; },
		NodeKind.ComptimeBlock => { checkComptimeBlock(ctx, node, expectedType); return; },
		NodeKind.Identifier => {
			checkIdentifier(ctx, node, expectedType);
			refuseHookValue(ctx, node);
			refusePatternExternValue(ctx, node);
			return;
		},
		NodeKind.BinaryExpr => { checkBinaryExpr(ctx, node, expectedType); return; },
		NodeKind.UnaryExpr => { checkUnaryExpr(ctx, node, expectedType); return; },
		NodeKind.UpdateExpr => { checkUpdateExpr(ctx, node, expectedType); return; },
		NodeKind.CallExpr => {
			node.nodeType = checkCallExpr(ctx, node, expectedType);
			synthExplicitDump(ctx, node);
			return;
		},
		NodeKind.MemberExpr => {
			node.nodeType = checkMemberExpr(ctx, node, expectedType);
			refuseHookValue(ctx, node);
			refusePatternExternValue(ctx, node);
			return;
		},
		NodeKind.ArrayAccess => { checkArrayAccess(ctx, node, expectedType); return; },
		NodeKind.ObjectLiteral => { scratchOf(ctx).objectLiteralsOpen += 1; checkObjectLiteral(ctx, node, expectedType); scratchOf(ctx).objectLiteralsOpen -= 1; return; },
		NodeKind.ArrayLiteral => { checkArrayLiteral(ctx, node, expectedType); return; },
		NodeKind.ArrowFunction => checkArrowExpr(ctx, node, expectedType),
		NodeKind.FunctionExpr => checkFuncExpr(ctx, node, expectedType),
		NodeKind.ConditionalExpr => { checkConditionalExpr(ctx, node, expectedType); return; },
		NodeKind.TypeAssertion => { checkTypeAssertion(ctx, node, expectedType); return; },
		NodeKind.SatisfiesExpr => { checkSatisfiesExpr(ctx, node, expectedType); return; },
		NodeKind.SpreadExpr => {
			const d = node.data as SpreadExprData;
			checkExpr(ctx, d.spreadArg, null);
			d.spreadArg = widenArrayBrand(d.spreadArg);
			const typedElement = typedArrayElement(d.spreadArg.nodeType);
			if (typedElement != null) d.spreadArg = wrapInConv(d.spreadArg, createSpan(typedElement));
			if (isFunctionShaped(d.spreadArg.nodeType) && !valueOfInPlace(ctx, d.spreadArg)) {
				addError(ctx, "a function value cannot be spread — call it first", node.location.line, node.location.column);
			}
			node.nodeType = inferredType(); return;
		},
		NodeKind.NewExpr => refuseViewTypeArguments(ctx, node, checkNewExpr(ctx, node, expectedType)),
		NodeKind.TryExpr => checkTryExpr(ctx, node),
		NodeKind.MatchExpr => checkMatchExpr(ctx, node, expectedType),
		NodeKind.AwaitExpr => { checkAwaitExpr(ctx, node, expectedType); return; },
		NodeKind.YieldExpr => {
			checkYield(ctx, node);
			node.nodeType = node == ctx.stmtPosExpr ? voidType() : yieldedValueType(ctx, node);
			return;
		},
		NodeKind.MoveExpr => { checkMoveExpr(ctx, node, expectedType); return; },
		NodeKind.OutExpr => {
			const d = node.data as OutExprData;
			if (d.outArg.kind == NodeKind.Identifier) ctx.initTracker.assignTarget = d.outArg;
			checkExpr(ctx, d.outArg, null);
			ctx.initTracker.assignTarget = null;
			const roOut = readonlyRootType(d.outArg);
			if (roOut != null) reportReadonlyWrite(ctx, roOut, "pass an 'out' argument through", node.location.line, node.location.column);
			node.nodeType = d.outArg.nodeType; return;
		},
		NodeKind.SizeofExpr => { checkSizeofExpr(ctx, node, expectedType); return; },
		NodeKind.HiddenDeref => { checkHiddenDeref(ctx, node, expectedType); return; },
		NodeKind.HiddenAddr => {
			const d = node.data as HiddenDerefData;
			checkExpr(ctx, d.expr, null); node.nodeType = d.expr.nodeType; return;
		},
		NodeKind.HiddenStdConv | NodeKind.HiddenSubConv => {
			const d = node.data as HiddenStdConvData;
			checkExpr(ctx, d.convExpr, isMaybeType(d.convType) ? d.convType.typeReturn : null);
			node.nodeType = d.convType; return;
		},
		NodeKind.MacroInvocation => { checkMacroInvocation(ctx, node, expectedType); return; },
		_ => inferredType(),
	};
	node.nodeType = result;
}

function numberLiteralName(node: Node, negated: boolean): string {
	const d = node.data as NumberLiteralData;
	if (d.isFloat) return fractionLiteralName(negated ? 0 - d.value : d.value);
	if (!literalFitsInType(node, createPrimitive(TypeKind.Int64), negated)) return "";
	return integerLiteralName(negated ? 0 - d.intVal : d.intVal);
}

function sameNumberValue(node: Node, negated: boolean, member: Type): boolean {
	const d = node.data as NumberLiteralData;
	if (d.isFloat == isFloatType(numberLiteralBase(member))) return false;
	const value = d.isFloat ? d.value : d.intVal as number;
	return (negated ? 0 - value : value) == parseNumberLiteral(member.typeName);
}

function numberLiteralMember(expectedType: Type, node: Node, negated: boolean): Type | null {
	const name = numberLiteralName(node, negated);
	if (name == "") return null;
	const members = expectedType.kind == TypeKind.Union ? expectedType.typeChildren : [expectedType];
	for (const child of members) {
		if (child != null && child.kind == TypeKind.NumberLiteral && child.typeName == name) return child;
	}
	for (const child of members) {
		if (child != null && child.kind == TypeKind.NumberLiteral && sameNumberValue(node, negated, child)) {
			const d = node.data as NumberLiteralData;
			if (d.isFloat) d.intVal = d.value as int64;
			else d.value = d.intVal as number;
			d.isFloat = !d.isFloat;
			return child;
		}
	}
	return null;
}

function expectsNumberLiteral(expectedType: Type | null): boolean {
	if (expectedType == null) return false;
	if (expectedType.kind == TypeKind.NumberLiteral) return true;
	if (expectedType.kind != TypeKind.Union) return false;
	let literal = false;
	for (const child of expectedType.typeChildren) {
		if (child == null) continue;
		if (child.kind == TypeKind.NumberLiteral) literal = true;
		else if (isNumeric(child)) return false;
	}
	return literal;
}

function isNumberLiteralTyped(t: Type | null): boolean {
	return t != null && widenNumberLiteralType(t) != t;
}

function keepsFoldedNominalType(node: Node, slot: Type | null): boolean {
	if (!node.flags.has(NodeFlag.Folded) || !isNominalLiteralType(slot)) return false;
	node.nodeType = slot!;
	return true;
}

function checkNumberLiteral(ctx: CheckerContext, node: Node, expectedType: Type | null): void {
	if (typeLiteralAgainstPayload(ctx, node, expectedType)) return;
	if (keepsFoldedNominalType(node, expectedType)) return;
	reportLiteralRange(ctx, node);
	if (expectedType != null) {
		const member = numberLiteralMember(expectedType, node, false);
		if (member != null) { node.nodeType = member; return; }
		const name = numberLiteralName(node, false);
		if (name != "" && expectsNumberLiteral(expectedType)) {
			node.nodeType = createNumberLiteral(name, isNodeIntLit(node) ? untypedIntegerLiteralType(ctx, node, false) : float64Type()); return;
		}
	}
	if (expectedType != null && isIntegerType(expectedType)) {
		if (literalFitsInType(node, expectedType, false)) {
			node.nodeType = expectedType; return;
		} else if (isNodeIntLit(node) && wrapsIntoUnsignedTarget(ctx, node)) {
			node.nodeType = untypedIntegerLiteralType(ctx, node, false); return;
		} else if (isNodeIntLit(node)) {
			// Reference parity: standard reference's type change diagnostic emits compile-time error for out-of-range literals
			const nd = node.data as NumberLiteralData;
			const shown = nd.outOfRangeText != "" ? nd.outOfRangeText : integerLiteralText(nd);
			addError(ctx, "cannot convert " + shown + " to " + typeDisplayName(convertedTo(ctx, node, expectedType)), node.location.line, node.location.column);
			node.nodeType = expectedType; return;
		} else {
			node.nodeType = float64Type(); return;
		}
	} else if (expectedType != null && (expectedType.kind == TypeKind.Float64 || expectedType.kind == TypeKind.Float32
			|| expectedType.kind == TypeKind.Number)) {
		if (isNodeIntLit(node) && !intLiteralExactInFloat(node, expectedType)) {
			node.nodeType = untypedIntegerLiteralType(ctx, node, false); return;
		}
		if (expectedType.kind == TypeKind.Float32) reportFloat32LiteralRange(ctx, node);
		node.nodeType = expectedType.kind == TypeKind.Number ? numberType() : expectedType; return;
	} else if (expectedType != null && expectedType.kind == TypeKind.Union) {
		// Mirror the StringLiteral/BooleanLiteral arms below: a numeric
		// member of the expected union types the literal, so `width: 400.0`
		// fits `float32 | string | null`. An integer literal takes an
		// integer member before a float one, whatever the member order.
		if (isNodeIntLit(node)) {
			for (const child of expectedType.typeChildren) {
				if (child != null && isIntegerType(child) && literalFitsInType(node, child, false)) {
					node.nodeType = child; return;
				}
			}
		}
		for (const child of expectedType.typeChildren) {
			if (child == null) continue;
			if (isIntegerType(child) && literalFitsInType(node, child, false)) {
				node.nodeType = child; return;
			}
			if ((child.kind == TypeKind.Float64 || child.kind == TypeKind.Float32 || child.kind == TypeKind.Number)
				&& (!isNodeIntLit(node) || intLiteralExactInFloat(node, child))) {
				if (child.kind == TypeKind.Float32) reportFloat32LiteralRange(ctx, node);
				node.nodeType = child; return;
			}
		}
		if (isNodeIntLit(node)) { node.nodeType = untypedIntegerLiteralType(ctx, node, false); return; }
		node.nodeType = float64Type(); return;
	} else {
		// Default inference: integer literals → int32 (int64 past its range), float literals → float64
		if (isNodeIntLit(node)) { node.nodeType = untypedIntegerLiteralType(ctx, node, false); return; }
		node.nodeType = float64Type(); return;
	}
}

function checkStringLiteral(ctx: CheckerContext, node: Node, expectedType: Type | null): void {
	recordLiteralContext(ctx, node, expectedType);
	if (typeLiteralAgainstPayload(ctx, node, expectedType)) return;
	if (keepsFoldedNominalType(node, expectedType)) return;
	// TypeScript parity: string literals get StringLiteral type when expectedType demands it
	if (expectedType != null && expectedType.kind == TypeKind.GenericParam && isKeyConstraint(expectedType.typeExtra)) {
		// A type parameter constrained to property names infers the literal (`K extends keyof T`);
		// the call checks it against the constraint once the type parameters are bound.
		node.nodeType = createStringLiteral((node.data as StringLiteralData).value);
		return;
	}
	if (expectedType != null) {
		const sd = node.data as StringLiteralData;
		if (expectedType.kind == TypeKind.StringLiteral && expectedType.typeName == sd.value) {
			node.nodeType = expectedType; return;
		}
		if (expectedType.kind == TypeKind.Union) {
			for (const child of expectedType.typeChildren) {
				if (child != null && child.kind == TypeKind.StringLiteral && child.typeName == sd.value) {
					node.nodeType = child; return;
				}
			}
			// All members are StringLiteral but value not found → type error
			let allStrLit = true;
			for (const child of expectedType.typeChildren) {
				if (child == null || child.kind != TypeKind.StringLiteral) allStrLit = false;
			}
			if (allStrLit && expectedType.typeChildren.length > 0) {
				addError(ctx, `Type '"${sd.value}"' is not assignable to type '${typeDisplayName(expectedType)}'` + typeofComparisonHint(expectedType, null), node.location.line, node.location.column);
				node.nodeType = stringType(); return;
			}
		}
	}
	node.nodeType = stringType(); return;
}

function checkBooleanLiteral(ctx: CheckerContext, node: Node, expectedType: Type | null): void {
	if (typeLiteralAgainstPayload(ctx, node, expectedType)) return;
	if (keepsFoldedNominalType(node, expectedType)) return;
	// TypeScript parity: boolean literals get BooleanLiteral type when expectedType demands it.
	// Required for discriminated union narrowing on `ok: true | false` discriminants.
	if (expectedType != null) {
		const bd = node.data as BooleanLiteralData;
		if (expectedType.kind == TypeKind.BooleanLiteral
			&& booleanLiteralValue(expectedType) == bd.boolValue) {
			node.nodeType = expectedType; return;
		}
		if (expectedType.kind == TypeKind.Union) {
			for (const child of expectedType.typeChildren) {
				if (child != null && child.kind == TypeKind.BooleanLiteral
					&& booleanLiteralValue(child) == bd.boolValue) {
					node.nodeType = child; return;
				}
			}
		}
	}
	node.nodeType = booleanType(); return;
}

function checkSpliceMany(ctx: CheckerContext, node: Node, expectedType: Type | null): void {
	if (node == ctx.stmtPosExpr) { node.nodeType = inferredType(); return; }
	const splice = createNodeAt(NodeKind.SpliceMany, node.data, node.location);
	const spliceValue = unwrapSpliceManyAtExpr(ctx, node, splice);
	if (spliceValue == null) { node.nodeType = errorType(); return; }
			adoptExpansionResult(node, spliceValue);
	checkExpr(ctx, node, expectedType);
	bindRefsToHoistedPrefix(node, splice);
	node.nodeType = node.nodeType; return;
}

export function checkComptimeStmt(ctx: CheckerContext, node: Node): void {
	markNamesUsed(ctx, node);
	if (insideGenericTemplate(ctx)) return;
	callEvalComptimeBlock(node, ctx);
	node.kind = NodeKind.BlockStmt;
	node.data = { statements: [] } as BlockStmtData;
}

function checkComptimeBlock(ctx: CheckerContext, node: Node, expectedType: Type | null): void {
	// Eagerly fold @comptime block — mirrors Phase B+ macro eager
	// expansion below. Without this, `const X = @comptime { ... }`
	// fossilizes X's symbol type as `unknown`, emitting `void* X` in C
	// codegen, because the post-check evaluateComptimeBlocks pass
	// replaces the AST node AFTER the variable's symbol type is set.
	markNamesUsed(ctx, node);
	if (insideGenericTemplate(ctx)) {
		node.nodeType = expectedType != null ? expectedType : inferredType();
		return;
	}
	const expanded = callEvalComptimeBlock(node, ctx);
	const staticType = expanded.nodeType;
	let expandedValue = expanded;
	const hoists = isHoistingSplice(ctx, node, expanded);
	if (hoists) {
		expandedValue = unwrapSpliceManyAtExpr(ctx, node, expanded);
		if (expandedValue == null) { node.nodeType = errorType(); return; }
	}
	adoptExpansionResult(node, expandedValue);
	if (!hoists) keepComptimeNominalType(node, staticType);
	const valueType = expectedType != null || hoists || staticType == null || isUnresolvedType(staticType)
		|| staticType.kind == TypeKind.Error || staticType.kind == TypeKind.Void || isNodeGraphType(staticType)
		? expectedType : staticType;
	checkExpr(ctx, node, valueType);
	if (hoists) bindRefsToHoistedPrefix(node, expanded);
	node.nodeType = node.nodeType; return;
}

function checkUpdateExpr(ctx: CheckerContext, node: Node, expectedType: Type | null): void {
	const d = node.data as UpdateExprData;
	if (d.updateArg.kind == NodeKind.MemberExpr || d.updateArg.kind == NodeKind.ArrayAccess) {
		checkInTypeSlot(ctx, d.updateArg.kind == NodeKind.MemberExpr ? (d.updateArg.data as MemberExprData).object : (d.updateArg.data as ArrayAccessData).array);
		if (updateThroughProxy(ctx, node)) return;
	}
	checkExpr(ctx, d.updateArg, null);
	if (!isLocation(d.updateArg) && d.updateArg.nodeType != null && d.updateArg.nodeType.kind != TypeKind.Error) {
		addError(ctx, NOT_A_LOCATION, d.updateArg.location.line, d.updateArg.location.column);
	}
	d.updateArg = placeBehindAssertions(d.updateArg);
	if (!refuseImportWrite(ctx, d.updateArg)) reportSharedWrite(ctx, d.updateArg);
	if (d.updateArg.kind == NodeKind.MemberExpr) {
		const umd = d.updateArg.data as MemberExprData;
		refuseNamespaceWrite(ctx, d.updateArg);
		if (umd.property == "length" && umd.object.nodeType != null &&
			(umd.object.nodeType.kind == TypeKind.Array || umd.object.nodeType.kind == TypeKind.SizedArray || umd.object.nodeType.kind == TypeKind.Span || isStringLike(umd.object.nodeType) || umd.object.nodeType.kind == TypeKind.CString)) {
			if (umd.object.nodeType.kind == TypeKind.SizedArray) {
				addError(ctx, "cannot modify 'length' on fixed-size array", d.updateArg.location.line, d.updateArg.location.column);
			} else {
				addError(ctx, "cannot use increment/decrement on 'length'; use 'arr.length = n' instead", d.updateArg.location.line, d.updateArg.location.column);
			}
		}
	}
	const ut = d.updateArg.nodeType;
	if (ut != null && (isNumeric(ut) || ut.kind == TypeKind.BigInt)) { node.nodeType = ut; return; }
	if (ut != null && ut.kind != TypeKind.Error) {
		addError(ctx, `increment/decrement needs a numeric operand, got '${typeDisplayName(ut)}'`, d.updateArg.location.line, d.updateArg.location.column);
	}
	node.nodeType = int32Type(); return;
}

function optionalRootOf(end: Node): Node | null {
	let link: Node = end;
	while (true) {
		if (link.flags.has(NodeFlag.OptionalLink)) return link;
		if (link.kind == NodeKind.MemberExpr) {
			const d = link.data as MemberExprData;
			if (d.isOptional) return link;
			link = d.object;
		} else if (link.kind == NodeKind.ArrayAccess) {
			link = (link.data as ArrayAccessData).array;
		} else if (link.kind == NodeKind.CallExpr) {
			link = (link.data as CallExprData).callee;
		} else if (link.kind == NodeKind.TypeAssertion && (link.data as TypeAssertionData).asType == "!") {
			link = (link.data as TypeAssertionData).asExpr;
		} else {
			return null;
		}
	}
	return null;
}

function startsOptionalChain(node: Node): boolean {
	return node.flags.has(NodeFlag.OptionalChainEnd) || node.flags.has(NodeFlag.OptionalLink) || (node.kind == NodeKind.MemberExpr && (node.data as MemberExprData).isOptional);
}

function optionalOperand(root: Node): Node {
	return match (root.kind) {
		NodeKind.CallExpr => (root.data as CallExprData).callee,
		NodeKind.ArrayAccess => (root.data as ArrayAccessData).array,
		_ => (root.data as MemberExprData).object,
	};
}

function setOptionalOperand(root: Node, operand: Node): void {
	match (root.kind) {
		NodeKind.CallExpr => { (root.data as CallExprData).callee = operand; },
		NodeKind.ArrayAccess => { (root.data as ArrayAccessData).array = operand; },
		_ => { (root.data as MemberExprData).object = operand; },
	}
}

function endOptionalRoot(root: Node): void {
	root.flags = root.flags.excl(NodeFlag.OptionalLink);
	if (root.kind == NodeKind.MemberExpr) (root.data as MemberExprData).isOptional = false;
}

function checkOptionalChain(ctx: CheckerContext, node: Node, expectedType: Type | null): void {
	node.flags = node.flags.excl(NodeFlag.OptionalChainEnd);
	const root = optionalRootOf(node);
	if (root == null) {
		checkExprKind(ctx, node, expectedType);
		return;
	}
	const tested = optionalOperand(root);
	checkInTypeSlot(ctx, tested);
	if (tested.nodeType == null) {
		checkExprKind(ctx, node, expectedType);
		return;
	}
	if (!isNullableShape([tested.nodeType])) {
		checkExprKind(ctx, node, expectedType);
		endOptionalRoot(root);
		return;
	}
	const loc = node.location;
	const probe = readsOnlyNames(tested) ? cloneNodeKeepSem(tested) : tested;
	setOptionalOperand(root, createNodeAt(NodeKind.TypeAssertion, { asExpr: tested, asType: "!" }, tested.location));
	endOptionalRoot(root);
	const chain = createNodeAt(node.kind, node.data, loc);
	chain.flags = node.flags;
	chain.typeArg = node.typeArg;
	chain.typeExprs = node.typeExprs;
	chain.typeExpr = node.typeExpr;
	const cond = createNodeAt(NodeKind.BinaryExpr, { operator: "!==", left: probe, right: typedNull(loc) }, loc);
	cond.nodeType = booleanType();
	const arms = { ternaryCondition: cond, ternaryConsequent: chain, ternaryAlternate: typedNull(loc) } as ConditionalExprData;
	ctx.condEvalDepth = ctx.condEvalDepth + 1;
	checkExpr(ctx, chain, null);
	ctx.condEvalDepth = ctx.condEvalDepth - 1;
	node.kind = NodeKind.ConditionalExpr;
	node.data = arms;
	node.resolvedSym = null;
	node.typeArg = "";
	node.typeExprs = null;
	node.typeExpr = null;
	node.nodeType = fitConditionalArms(ctx, arms, expectedType, false);
}

function typedNull(loc: SourceLocation): Node {
	const n = createNodeAt(NodeKind.NullLiteral, { nullPlaceholder: true }, loc);
	n.nodeType = nullType();
	return n;
}

function checkConditionalExpr(ctx: CheckerContext, node: Node, expectedType: Type | null): void {
	const d = node.data as ConditionalExprData;
	checkExpr(ctx, d.ternaryCondition, null);
	refuseFunctionTruthiness(ctx, d.ternaryCondition);
	const ternCondT = d.ternaryCondition.nodeType;
	if (ternCondT != null && ternCondT.kind == TypeKind.Void) {
		addError(ctx, "an expression of type 'void' cannot be tested for truthiness",
			d.ternaryCondition.location.line, d.ternaryCondition.location.column);
	}
	ctx.condEvalDepth = ctx.condEvalDepth + 1;
	checkExpr(ctx, d.ternaryConsequent, expectedType);
	checkExpr(ctx, d.ternaryAlternate, expectedType);
	ctx.condEvalDepth = ctx.condEvalDepth - 1;
	if (node != ctx.stmtPosExpr && (expectedType == null || expectedType.kind != TypeKind.Void)) refuseVoidArmAsValue(ctx, d);
	node.nodeType = fitConditionalArms(ctx, d, expectedType, node == ctx.conversionOperand); return;
}

function refuseVoidArmAsValue(ctx: CheckerContext, d: ConditionalExprData) {
	const consequent = d.ternaryConsequent.nodeType;
	const alternate = d.ternaryAlternate.nodeType;
	const consequentVoid = consequent != null && consequent.kind == TypeKind.Void;
	const alternateVoid = alternate != null && alternate.kind == TypeKind.Void;
	if (consequentVoid == alternateVoid) return;
	const voidArm = consequentVoid ? d.ternaryConsequent : d.ternaryAlternate;
	const valueType = consequentVoid ? alternate : consequent;
	if (!branchContributesToJoin(valueType)) return;
	addError(ctx, "a conditional used as a value cannot have a 'void' arm beside '" + typeDisplayName(valueType!)
		+ "' — a void call produces no value; use the conditional as a statement", voidArm.location.line, voidArm.location.column);
}

function isSpawnCall(n: Node): boolean {
	return n.kind == NodeKind.CallExpr && n.resolvedSym != null && n.resolvedSym.builtinKind == BuiltinKind.PromiseSpawn;
}

// `await Promise.all([...])` waits with a timed spawn's deadline only when every
// element is a spawn, because only then does the group lowering take the wait.
function refuseMixedTimedGroup(ctx: CheckerContext, arg: Node): void {
	if (arg.kind != NodeKind.CallExpr) return;
	const cd = arg.data as CallExprData;
	const sym = arg.resolvedSym != null ? arg.resolvedSym : cd.callee.resolvedSym;
	if (sym == null || sym.builtinKind != BuiltinKind.PromiseAll) return;
	const args = cd.arguments;
	if (args.length != 1 || args[0].kind != NodeKind.ArrayLiteral) return;
	const els = (args[0].data as ArrayLiteralData).elements;
	let timed: Node | null = null;
	let allSpawns = els.length >= 2;
	for (const el of els) {
		if (!isSpawnCall(el)) allSpawns = false;
		else if (timed == null && (el.data as CallExprData).arguments.length >= 2) timed = el;
	}
	if (timed != null && !allSpawns) {
		addError(ctx, "a spawn with { timeout } in 'await Promise.all([...])' needs every element of the array to be a spawn, at least two of them, because only that group waits with the deadline; await the timed spawn on its own", timed.location.line, timed.location.column);
	}
}

function checkAwaitExpr(ctx: CheckerContext, node: Node, expectedType: Type | null): void {
	const d = node.data as AwaitExprData;
	const savedAwaited = ctx.awaitedCall;
	ctx.awaitedCall = d.awaitArg;
	ctx.awaitedPayload = null;
	checkExpr(ctx, d.awaitArg, null);
	ctx.awaitedCall = savedAwaited;
	const signaturePayload = ctx.awaitedPayload;
	ctx.awaitedPayload = null;
	refuseMixedTimedGroup(ctx, d.awaitArg);
	adoptAwaitedThenable(ctx, d);
	adoptAwaitedValue(ctx, d);
	const argType = d.awaitArg.nodeType;
	if (argType != null && isAwaitable(argType)) {
		const promiseInner = awaitedType(argType);
		node.nodeType = promiseInner != null ? promiseInner : inferredType();
		if (signaturePayload != null && promiseInner != null) readSignatureReturn(node, promiseInner, signaturePayload);
		// PARALOCK Phase 1: consuming an affine-awaitable identifier records on
		// TWO channels:
		//   1. Branch-aware tracker (markConsumedName) — drives reuse detection
		//      (R2/E3) path-sensitively, so `if { await h; return; } await h`
		//      correctly sees h as free on the fall-through path.
		//   2. Monotonic symbol flag (markConsumed) — ensures scope-exit check
		//      passes for handles consumed on any branch, including exiting
		//      branches whose tracker state gets rolled back by the merge.
		if (isAffineAwaitable(argType) && d.awaitArg.kind == NodeKind.Identifier) {
			const idSym = d.awaitArg.resolvedSym;
			if (idSym != null) {
				markConsumedName(ctx.affineTracker, symbolConsumeKey(idSym));
				markConsumed(idSym);
			}
		}
		node.nodeType = node.nodeType; return;
	}
	node.nodeType = inferredType(); return;
}

function refuseCapturedMove(ctx: CheckerContext, node: Node): void {
	const arg = (node.data as MoveExprData).moveArg;
	addError(ctx, `cannot move '${(arg.data as IdentifierData).name}': a closure captures it, and a captured variable lives in the closure's environment, so moving it would leave the closure reading an empty slot; copy it instead, or stop capturing it`, node.location.line, node.location.column);
}

function recordCapture(ctx: CheckerContext, sym: Symbol): void {
	if (ctx.capturedSyms.has(sym)) return;
	ctx.capturedSyms.add(sym);
	const pending: Node[] = [];
	for (const node of ctx.identifierMoves) {
		if ((node.data as MoveExprData).moveArg.resolvedSym == sym) refuseCapturedMove(ctx, node);
		else pending.push(node);
	}
	ctx.identifierMoves = pending;
}

function elementSlotType(access: Node): Type | null {
	let held = skipModifier((access.data as ArrayAccessData).array.nodeType);
	if (held != null && held.kind == TypeKind.Ref) held = held.typeReturn;
	held = held != null ? peelTransparentInstance(held) : null;
	if (held == null || (held.kind != TypeKind.Array && held.kind != TypeKind.SizedArray && held.kind != TypeKind.Span)) return null;
	return held.typeReturn;
}

function refuseEmptiedSlot(ctx: CheckerContext, place: Node, move: Node): void {
	const isField = place.kind == NodeKind.MemberExpr;
	const slot = (isField ? declaredTypeOfLocation(place) : elementSlotType(place)) ?? place.nodeType;
	if (!requiresInit(ctx, slot) || refilledInPlace(ctx, place, move) || lockedUntilRefill(ctx, place, move)) return;
	const holders: Type[] = [];
	const root = ownedPathRoot(ctx, place, holders);
	const body = root != null ? routineBodyOf(ctx.currentFunction) : null;
	const reuse = body != null ? destroyHookReuse(instantiationOf(ctx), holders, (root!.data as IdentifierData).name) || laterUse((root!.data as IdentifierData).name, root!.resolvedSym!, body, move) : "";
	if (body != null && reuse == "") return;
	const what = isField ? "field" : "element";
	const why = `${noDefaultReason(ctx, slot)}, so the move would leave the ${what} without a value` + (body != null ? ` and ${reuse}` : "");
	addError(ctx, `cannot move '${lvalueText(place)}': ${why} — read it without 'move' (a class reference is shared, not copied), declare the ${what} nullable ('${typeDisplayName(slot)} | null'), put it back in the same assignment ('${lvalueText(place)} = f(move ${lvalueText(place)})'), or exchange it with swap(a, b)`, place.location.line, place.location.column);
}

function checkRefillValue(ctx: CheckerContext, target: Node, value: Node, expected: Type | null): void {
	const savedTarget = ctx.refillTarget;
	const savedValue = ctx.refillValue;
	ctx.refillTarget = target;
	ctx.refillValue = value;
	checkExpr(ctx, value, expected);
	ctx.refillTarget = savedTarget;
	ctx.refillValue = savedValue;
}

// `p = f(move p)`: the slot keeps sharing the moved value until the same assignment refills it, so nothing in
// between may name p's root, write its index, or suspend.
function refilledInPlace(ctx: CheckerContext, place: Node, move: Node): boolean {
	const target = ctx.refillTarget;
	const value = ctx.refillValue;
	const routine = ctx.currentFunction != null ? ctx.currentFunction.declNode : null;
	if (target == null || value == null || routine == null || !reachedAsArgument(value, move)) return false;
	const scope = placeScope(reachMemoOf(ctx), routine, routineBodyOf(ctx.currentFunction));
	const moved = placeOf(scope, place);
	const refilled = placeOf(scope, target);
	if (moved == null || refilled == null || moved.root == null || !ownsPathRoot(moved.rootKind)) return false;
	if (overlap(scope.reach, moved, refilled, false) != Overlap.Same) return false;
	const named = placesOf(scope, place);
	if (named.some((m: Place): boolean => m.root != null && ctx.capturedSyms.has(m.root))) return false;
	return !touchedBeforeRefill(scope, value, move, named);
}

// A move out of a path whose root the frame owns leaves the slot sharing the value; the routine may not read it,
// anything inside it or its holders until it writes it back (checked after the routine, moveCheck.ms).
function lockedUntilRefill(ctx: CheckerContext, place: Node, move: Node): boolean {
	const routine = ctx.currentFunction != null ? ctx.currentFunction.declNode : null;
	if (routine == null) return false;
	const scope = placeScope(reachMemoOf(ctx), routine, routineBodyOf(ctx.currentFunction));
	const moved = placeOf(scope, place);
	if (moved == null || moved.root == null || ctx.capturedSyms.has(moved.root) || placesOf(scope, place).length > 1) return false;
	if (moved.rootKind != RootKind.Local && moved.rootKind != RootKind.OwnedParam && moved.rootKind != RootKind.SinkParam) return false;
	const holders: Type[] = [];
	if (!reachedOnlyThroughOwners(place, holders) || destroyHookReuse(instantiationOf(ctx), holders, "") != "") return false;
	ctx.lockedMoves.push({ move, routine });
	return true;
}

function reachedOnlyThroughOwners(place: Node, holders: Type[]): boolean {
	let n = place;
	while (true) {
		while (n.kind == NodeKind.MemberExpr || n.kind == NodeKind.ArrayAccess) {
			const holder = pathHolder(n.kind == NodeKind.MemberExpr ? (n.data as MemberExprData).object : (n.data as ArrayAccessData).array);
			const stored = storageType(holder);
			if (stored != null) holders.push(stored);
			if (holder.kind != NodeKind.Identifier && !holdsInPlaceOrOwns(stored)) return false;
			n = holder;
		}
		const aliased = n.kind == NodeKind.Identifier ? aliasedPath(n) : null;
		if (aliased == null) return n.kind == NodeKind.Identifier;
		if (!holdsInPlaceOrOwns(storageType(n))) return false;
		n = aliased;
	}
}

function pathHolder(at: Node): Node {
	let holder = at;
	while (holder.kind == NodeKind.HiddenDeref || holder.kind == NodeKind.HiddenSubConv || holder.kind == NodeKind.HiddenStdConv || holder.kind == NodeKind.TypeAssertion) {
		holder = holder.kind == NodeKind.HiddenDeref ? (holder.data as HiddenDerefData).expr
			: holder.kind == NodeKind.TypeAssertion ? (holder.data as TypeAssertionData).asExpr
			: (holder.data as HiddenStdConvData).convExpr;
	}
	return holder;
}

function aliasedPath(local: Node): Node | null {
	const decl = local.resolvedSym != null ? local.resolvedSym.declNode : null;
	const init = decl != null && decl.kind == NodeKind.VariableDecl ? (decl.data as VariableDeclData).initializer : null;
	const path = init != null ? pathHolder(init) : null;
	return path != null && (path.kind == NodeKind.MemberExpr || path.kind == NodeKind.ArrayAccess) ? path : null;
}

function holdsInPlaceOrOwns(t: Type | null): boolean {
	const held = skipModifier(t);
	if (held == null) return false;
	if (heldByValue(held) || isOwnedRef(held)) return true;
	return held.kind == TypeKind.Union && held.typeChildren.every((m: Type): boolean => m.kind == TypeKind.Null || isOwnedRef(m));
}

function ownsPathRoot(kind: RootKind): boolean {
	return kind == RootKind.Local || kind == RootKind.OwnedParam || kind == RootKind.SinkParam || kind == RootKind.RefParam || kind == RootKind.OutParam;
}

function reachedAsArgument(at: Node, move: Node): boolean {
	if (at == move) return true;
	if (at.kind == NodeKind.CallExpr) return (at.data as CallExprData).arguments.some((a: Node): boolean => reachedAsArgument(a, move));
	if (at.kind == NodeKind.NewExpr) return (at.data as NewExprData).newArguments.some((a: Node): boolean => reachedAsArgument(a, move));
	if (at.kind == NodeKind.HiddenStdConv || at.kind == NodeKind.HiddenSubConv) return reachedAsArgument((at.data as HiddenStdConvData).convExpr, move);
	if (at.kind == NodeKind.TypeAssertion) return reachedAsArgument((at.data as TypeAssertionData).asExpr, move);
	return false;
}

function touchedBeforeRefill(scope: PlaceScope, value: Node, move: Node, moved: Place[]): boolean {
	const indexSyms: Symbol[] = [];
	for (const m of moved) {
		for (const s of m.steps) {
			if (s.kind == StepKind.Index && s.indexSym != null) indexSyms.push(s.indexSym);
		}
	}
	let touched = false;
	const visit = (n: Node): void => {
		if (touched || n == move) return;
		if (n.kind == NodeKind.AwaitExpr || n.kind == NodeKind.YieldExpr) { touched = true; return; }
		if (n.kind == NodeKind.Identifier && n.resolvedSym != null) {
			const sym = n.resolvedSym;
			const reaches = (named: Place): boolean => moved.some((m: Place): boolean => named.root == m.root && !readsMovedValueThroughOwnCount(sym, named, m));
			if (readPlacesOf(scope, n, moved).some(reaches)) { touched = true; return; }
		}
		const written = n.kind == NodeKind.UpdateExpr ? (n.data as UpdateExprData).updateArg
			: n.kind == NodeKind.BinaryExpr && isAssignOp((n.data as BinaryExprData).operator) ? (n.data as BinaryExprData).left : null;
		if (written != null && written.kind == NodeKind.Identifier && written.resolvedSym != null && indexSyms.includes(written.resolvedSym)) { touched = true; return; }
		forEachChild(n, visit);
	};
	visit(value);
	return touched;
}

function ownedPathRoot(ctx: CheckerContext, place: Node, holders: Type[]): Node | null {
	let n = place;
	while (n.kind == NodeKind.MemberExpr || n.kind == NodeKind.ArrayAccess) {
		let holder = n.kind == NodeKind.MemberExpr ? (n.data as MemberExprData).object : (n.data as ArrayAccessData).array;
		while (holder.kind == NodeKind.HiddenDeref || holder.kind == NodeKind.HiddenSubConv || holder.kind == NodeKind.HiddenStdConv) {
			holder = holder.kind == NodeKind.HiddenDeref ? (holder.data as HiddenDerefData).expr : (holder.data as HiddenStdConvData).convExpr;
		}
		const stored = storageType(holder);
		if (stored == null || !heldByValue(stored)) return null;
		holders.push(stored);
		n = holder;
	}
	const sym = n.resolvedSym;
	if (n.kind != NodeKind.Identifier || sym == null) return null;
	if (sym.symbolKind != SymbolKind.Variable && sym.symbolKind != SymbolKind.Temp) return null;
	return hasFlag(sym, SymbolFlag.Global) || ctx.capturedSyms.has(sym) ? null : n;
}

function destroyHookReuse(st: InstantiationState, holders: Type[], name: string): string {
	for (const held of holders) {
		const owner = destroyHookOwner(st, held);
		if (owner != null) return `${typeDisplayName(owner)}'s onDestroy reads it when '${name}' is destroyed`;
	}
	return "";
}

function destroyHookOwner(st: InstantiationState, t: Type): Type | null {
	let held = skipModifier(t);
	while (held != null) {
		const declared = held.sym != null && held.kind != TypeKind.GenericInstance && held.sym.instantiatedFrom == null ? getAttachedOp(unwrapRef(held.sym.symbolType), AttachedOp.AttachedDestructor) : null;
		if (lookupInstanceHook(st, held, AttachedOp.AttachedDestructor) != null || declared != null) return held;
		if (held.kind != TypeKind.Alias && held.kind != TypeKind.Distinct && held.kind != TypeKind.GenericInstance) return null;
		held = held.typeReturn;
	}
	return null;
}

function storageType(holder: Node): Type | null {
	if (holder.kind == NodeKind.Identifier && holder.resolvedSym != null) return holder.resolvedSym.symbolType;
	if (holder.kind == NodeKind.MemberExpr) return declaredTypeOfLocation(holder) ?? holder.nodeType;
	return holder.nodeType;
}

function heldByValue(t: Type | null): boolean {
	let held = skipModifier(t);
	while (held != null && !isResult(held) && (held.kind == TypeKind.Alias || held.kind == TypeKind.GenericInstance) && held.typeReturn != null) held = held.typeReturn;
	if (held == null || unwrapRefNullUnion(held) != null) return false;
	if (isResult(held)) return true;
	return match (held.kind) {
		TypeKind.Struct => isStructType(held),
		TypeKind.Union => held.typeChildren.every((m: Type): boolean => m.kind == TypeKind.Null || isPrimitiveKind(m.kind) || heldByValue(m)),
		TypeKind.Array | TypeKind.SizedArray | TypeKind.Tuple => true,
		_ => false,
	};
}

function routineBodyOf(fn: Symbol | null): Node | null {
	const decl = fn != null ? fn.declNode : null;
	if (decl != null && decl.kind == NodeKind.TestDecl) return (decl.data as TestDeclData).testBody;
	return routineBody(decl);
}

function laterUse(name: string, sym: Symbol, body: Node, move: Node): string {
	const at = move.location;
	let found = "";
	let onPath: Node[] = [];
	const visit = (n: Node, path: Node[]): void => {
		if (n == move) { onPath = path.slice(); return; }
		if (n.kind == NodeKind.Identifier && (n.data as IdentifierData).name == name && found == ""
			&& (n.location.line > at.line || (n.location.line == at.line && n.location.column > at.column))) found = `'${name}' is used again at line ${n.location.line}`;
		const looping = isLoopNode(n);
		if (looping) path.push(n);
		forEachChild(n, (child: Node): void => { visit(child, path); });
		if (looping) path.pop();
	};
	visit(body, []);
	if (found != "") return found;
	for (const loop of onPath) {
		if (!declaresInside(loop, name, sym)) return `the loop at line ${loop.location.line} runs the move again on the same '${name}'`;
	}
	return "";
}

function isLoopNode(n: Node): boolean {
	return n.kind == NodeKind.WhileStmt || n.kind == NodeKind.DoWhileStmt || n.kind == NodeKind.ForStmt
		|| n.kind == NodeKind.ForOfStmt || n.kind == NodeKind.ForInStmt;
}

function loopBody(loop: Node): Node {
	if (loop.kind == NodeKind.WhileStmt) return (loop.data as WhileStmtData).whileBody;
	if (loop.kind == NodeKind.DoWhileStmt) return (loop.data as DoWhileStmtData).doBody;
	if (loop.kind == NodeKind.ForStmt) return (loop.data as ForStmtData).forBody;
	if (loop.kind == NodeKind.ForOfStmt) return (loop.data as ForOfStmtData).forOfBody;
	if (loop.kind == NodeKind.ForInStmt) return (loop.data as ForInStmtData).forInBody;
	throw new Error(`internal: loopBody on a ${loop.kind} node`);
}

function declaresInside(loop: Node, name: string, sym: Symbol): boolean {
	const body = loopBody(loop);
	if (loop.kind == NodeKind.ForOfStmt && (loop.data as ForOfStmtData).forOfBinding == name) return true;
	if (loop.kind == NodeKind.ForInStmt && (loop.data as ForInStmtData).forInBinding == name) return true;
	let declared = false;
	const visit = (n: Node): void => {
		if (n.kind != NodeKind.Identifier && n.resolvedSym == sym) declared = true;
		if (!declared) forEachChild(n, visit);
	};
	visit(body);
	return declared;
}

function checkMoveExpr(ctx: CheckerContext, node: Node, expectedType: Type | null): void {
	const d = node.data as MoveExprData;
	// Validate operand: only identifiers, member access, array access, and calls allowed
	if (d.moveArg.kind != NodeKind.Identifier
		&& d.moveArg.kind != NodeKind.MemberExpr
		&& d.moveArg.kind != NodeKind.ArrayAccess
		&& d.moveArg.kind != NodeKind.CallExpr) {
		addError(ctx, "invalid 'move' operand: expected identifier, field access, array access, or call expression", node.location.line, node.location.column);
	}
	checkExpr(ctx, d.moveArg, null);
	const roMove = readonlyRootType(d.moveArg);
	if (roMove != null) {
		addError(ctx, "cannot move out of " + typeDisplayName(roMove) + " — a read-only view is borrowed, not owned; to hand a value to a spawn thunk, list it in spawn(fn, { move: [x] }) (PARALOCK E24)", node.location.line, node.location.column);
	} else if (d.moveArg.kind == NodeKind.MemberExpr && unownedSlotOf(d.moveArg)) {
		addError(ctx, "cannot move '" + lvalueText(d.moveArg) + "': an Unowned<T> field holds no ownership of its target, so there is nothing to move out — read it without 'move', and assign null to the field when the edge should go", d.moveArg.location.line, d.moveArg.location.column);
	} else if (d.moveArg.kind == NodeKind.MemberExpr || d.moveArg.kind == NodeKind.ArrayAccess) {
		const refusal = writeRefusal(d.moveArg, WriteSite.Assign);
		if (refusal != null) addError(ctx, refusal, d.moveArg.location.line, d.moveArg.location.column);
		if (d.moveArg.kind == NodeKind.MemberExpr) reportReadonlyField(ctx, d.moveArg);
		refuseEmptiedSlot(ctx, d.moveArg, node);
	}
	if (d.moveArg.kind == NodeKind.Identifier && d.moveArg.resolvedSym != null && isFrameValue(d.moveArg.resolvedSym)) {
		if (ctx.capturedSyms.has(d.moveArg.resolvedSym)) refuseCapturedMove(ctx, node);
		else ctx.identifierMoves.push(node);
	}
	// PARALOCK Phase 1: `move h` on an affine Promise counts as consumption.
	// Ownership transfers out of the current scope, so the binding must
	// not be awaited again — same consumption semantics as `await h`.
	const moveArgType = d.moveArg.nodeType;
	if (moveArgType != null && isAffineAwaitable(moveArgType) && d.moveArg.kind == NodeKind.Identifier) {
		const idSym = d.moveArg.resolvedSym;
		if (idSym != null) {
			markConsumedName(ctx.affineTracker, symbolConsumeKey(idSym));
			markConsumed(idSym);
		}
	}
	node.nodeType = d.moveArg.nodeType; return;
}

function checkSizeofExpr(ctx: CheckerContext, node: Node, expectedType: Type | null): void {
	const d = node.data as SizeofExprData;
	const resolved = annotatedType(d.sizeofType, node.typeExpr, ctx, 0, 0);
	resolveTypeExpr(node.typeExpr, ctx);
	// Generic operand: leave unfolded so mono substitutes sizeofType→concrete, then the instance re-check folds the real size.
	if (resolved.kind == TypeKind.GenericParam || hasGenericParams(resolved)) { node.nodeType = int32Type(); return; }
	const size = sizeOfType(ctx.targetInfo, resolved);
	if (size < 0) {
		if (resolved.kind == TypeKind.Void || isUnresolvedType(resolved) || isUnknownType(resolved)) {
			addError(ctx, `'sizeof' needs a type with a known layout — '${d.sizeofType}' has none here`,
				node.location.line, node.location.column);
			node.nodeType = int32Type(); return;
		}
		d.sizeofResolved = resolved;
		node.nodeType = int32Type(); return;
	}
	node.kind = NodeKind.NumberLiteral;
	node.data = { value: size as number, isFloat: false, intVal: size as int64 };
	node.nodeType = int32Type(); return;
}

function checkHiddenDeref(ctx: CheckerContext, node: Node, expectedType: Type | null): void {
	const d = node.data as HiddenDerefData;
	checkExpr(ctx, d.expr, null);
	if (node.flags.has(NodeFlag.ExplicitDeref)) {
		checkExplicitDeref(ctx, node, d.expr);
		return;
	}
	if (node.nodeType == null) {
		const inner = d.expr.nodeType;
		node.nodeType = (inner != null && inner.kind == TypeKind.Ref && inner.typeReturn != null)
			? inner.typeReturn
			: inner;
	}
	return;
}

function refuseLengthGrowth(ctx: CheckerContext, target: Node, value: Node | null, arrType: Type): void {
	if (arrType.kind != TypeKind.Array || !requiresInit(ctx, arrType.typeReturn)) return;
	if (value != null && value.kind == NodeKind.NumberLiteral && (value.data as NumberLiteralData).value == 0) return;
	addError(ctx, `'length' cannot be assigned on an array whose elements have no default value, because it could grow: ${noDefaultReason(ctx, arrType.typeReturn)} — push values to grow, shrink(n) to cut, or length = 0 to empty it`, target.location.line, target.location.column);
}

function lowerLengthAssignment(ctx: CheckerContext, node: Node, arr: Node, n: Node): boolean {
	const toZero = n.kind == NodeKind.NumberLiteral && (n.data as NumberLiteralData).value == 0;
	const name = toZero ? "shrink" : "setLength";
	const routine = ctx.compilerFuncs.get(name);
	if (routine == null) return false;
	const inRoutine = ctx.currentFunction != null && ctx.currentFunction.instantiatedFrom == routine;
	if (inRoutine) return false;
	const method = createNodeAt(NodeKind.MemberExpr, { object: arr, property: name, isOptional: false }, node.location);
	method.resolvedSym = routine;
	method.flags = method.flags.incl(NodeFlag.BoundSym);
	const call = createNodeAt(NodeKind.CallExpr, { callee: method, arguments: [n], isDirectCall: true, resolvedOverloadIdx: -1 }, node.location);
	checkCallExpr(ctx, call, null);
	replaceWithCall(node, call, false);
	return true;
}

function underNonNullAssertions(node: Node): Node {
	let cur = node;
	while (cur.kind == NodeKind.TypeAssertion && (cur.data as TypeAssertionData).asType == "!") cur = (cur.data as TypeAssertionData).asExpr;
	return cur;
}

function checkBinaryExpr(ctx: CheckerContext, node: Node, expectedType: Type | null): void {
	const d = node.data as BinaryExprData;
	// Ref parity: leftPartOfAsgn
	const isAsgn = isAssignOp(d.operator);
	const storesRight = d.operator == "=" || isLogicalAssignOp(d.operator);
	if (isAsgn && node != ctx.stmtPosExpr) {
		addError(ctx, "assignment is a statement, not an expression - assign first, then use the variable: 'x = f(); while (x !== null) { ... }'", node.location.line, node.location.column);
	}
	if (d.operator == "=" && d.left.kind == NodeKind.ArrayAccess && (d.left.data as ArrayAccessData).array != null) {
		const target = d.left.data as ArrayAccessData;
		ctx.initTracker.leftPartOfAsgn = ctx.initTracker.leftPartOfAsgn + 1;
		checkExpr(ctx, target.array, null);
		ctx.initTracker.leftPartOfAsgn = ctx.initTracker.leftPartOfAsgn - 1;
		if (target.array.nodeType != null && declaresSubscript(ctx, peelTransparentInstance(target.array.nodeType), "[]=")) {
			const sargs: Node[] = [];
			sargs.push(target.index);
			sargs.push(d.right);
			const savedTarget = ctx.refillTarget;
			const savedValue = ctx.refillValue;
			ctx.refillTarget = d.left;
			ctx.refillValue = d.right;
			node.nodeType = rewriteAsMethodCall(ctx, node, target.array, "[]=", sargs);
			ctx.refillTarget = savedTarget;
			ctx.refillValue = savedValue;
			return;
		}
	}
	if (isAsgn) {
		ctx.initTracker.leftPartOfAsgn = ctx.initTracker.leftPartOfAsgn + 1;
	}
	if (isAsgn && d.left.kind == NodeKind.ArrayAccess && (d.left.data as ArrayAccessData).array != null) {
		checkInTypeSlot(ctx, (d.left.data as ArrayAccessData).array);
		const keyed = keyedProxyAccess(ctx, d.left);
		if (keyed == "refused" || keyed == "index") {
			ctx.initTracker.leftPartOfAsgn = ctx.initTracker.leftPartOfAsgn - 1;
			if (keyed == "refused" || !writeThroughProxy(ctx, node)) node.nodeType = errorType();
			return;
		}
	}
	if (isAsgn && d.left.kind == NodeKind.MemberExpr) {
		checkInTypeSlot(ctx, (d.left.data as MemberExprData).object);
		if (writeThroughProxy(ctx, node)) { ctx.initTracker.leftPartOfAsgn = ctx.initTracker.leftPartOfAsgn - 1; return; }
	}
	const storedInto = isAsgn ? underNonNullAssertions(d.left) : d.left;
	if (d.operator == "=" && storedInto.kind == NodeKind.Identifier) ctx.initTracker.assignTarget = storedInto;
	const savedDefinite = ctx.initTracker.definiteTarget;
	if (storesRight) ctx.initTracker.definiteTarget = storedInto;
	if (isAsgn && d.left.kind == NodeKind.ArrayLiteral) {
		if (d.operator != "=") addError(ctx, "a destructuring pattern can only be assigned with '='", d.left.location.line, d.left.location.column);
		checkAssignTarget(ctx, d.left);
	} else {
		checkExpr(ctx, d.left, wideOperandLiteralSlot(d.left));
	}
	ctx.initTracker.assignTarget = null;
	ctx.initTracker.definiteTarget = savedDefinite;
	const storedSlot = isAsgn && d.operator != "=" ? declaredTypeOfLocation(d.left) ?? d.left.nodeType : null;
	if (storedSlot != null && isNumberLiteralTyped(storedSlot)) {
		addError(ctx, `'${d.operator}' would store a '${typeDisplayName(widenNumberLiteralType(storedSlot))}' in '${typeDisplayName(storedSlot)}': assign a literal of that type instead`, node.location.line, node.location.column);
		node.nodeType = errorType(); return;
	}
	if (!isAsgn) d.left = widenNumberLiteral(d.left);
	let leftType = d.left.nodeType;
	if (isAsgn) {
		ctx.initTracker.leftPartOfAsgn = ctx.initTracker.leftPartOfAsgn - 1;
	}
	const refused = isAsgn && d.left.kind != NodeKind.ArrayLiteral && refuseTargetWrite(ctx, d.left, d.operator, d.right);
	if (isAsgn && d.left.kind != NodeKind.ArrayLiteral) d.left = placeBehindAssertions(d.left);
	if (!refused && d.operator == "=" && d.left.kind == NodeKind.MemberExpr) {
		const md = d.left.data as MemberExprData;
		if (md.property == "length" && md.object.nodeType != null && md.object.nodeType.kind == TypeKind.Array
				&& evictionNeedsElementHook(md.object.nodeType.typeReturn) && lowerLengthAssignment(ctx, node, md.object, d.right)) {
			return;
		}
	}
	const heldTarget = storesRight ? heldOfPlace(d.left) : null;
	const rightExpected = storesRight ? heldTarget ?? leftType : (d.operator == "??" ? nullishRightExpected(expectedType, leftType, d.right) : wideOperandLiteralSlot(d.right));
	const rhsGuarded = d.operator == "&&" || d.operator == "||" || d.operator == "??";
	if (rhsGuarded) ctx.condEvalDepth = ctx.condEvalDepth + 1;
	if (d.operator == "instanceof") checkInTypeSlot(ctx, d.right);
	else if (d.operator == "=") checkRefillValue(ctx, d.left, d.right, rightExpected);
	else checkExpr(ctx, d.right, rightExpected);
	if (rhsGuarded) ctx.condEvalDepth = ctx.condEvalDepth - 1;
	if (isAsgn && d.operator == "=" && d.left.kind == NodeKind.ArrayLiteral && destrIterates(d.right.nodeType)) {
		checkIteratedTargets(ctx, d.left, d.right.nodeType!);
		markAssignedTargets(ctx, d.left);
		node.nodeType = d.right.nodeType;
		return;
	}
	if (d.operator != "=") d.right = widenNumberLiteral(d.right);
	let rightType = d.right.nodeType;
	if (!isAsgn && d.operator != "??") {
		if (d.operator == "&&" || d.operator == "||") {
			refuseFunctionTruthiness(ctx, d.left);
			leftType = d.left.nodeType;
		}
		const leftConverted = operandConverter(ctx, d.operator, d.left, leftType, rightType, true);
		if (leftConverted != null) { d.left = leftConverted; leftType = leftConverted.nodeType; }
		const rightConverted = leftConverted != null ? null : operandConverter(ctx, d.operator, d.right, leftType, rightType, false);
		if (rightConverted != null) { d.right = rightConverted; rightType = rightConverted.nodeType; }
		if (operandReadsValue(ctx, d.operator, leftType, rightType, true) && valueOfInPlace(ctx, d.left)) leftType = d.left.nodeType;
		if (operandReadsValue(ctx, d.operator, leftType, rightType, false) && valueOfInPlace(ctx, d.right, node.flags.has(NodeFlag.TemplateStep) ? ReadNeed.Text : ReadNeed.Value)) rightType = d.right.nodeType;
		const leftUnion = readUnionOperand(ctx, d.operator, node, d.left, d.right, true);
		if (leftUnion == UnionRead.Read) leftType = d.left.nodeType;
		const rightUnion = leftUnion == UnionRead.Refused ? UnionRead.Untouched : readUnionOperand(ctx, d.operator, node, d.right, d.left, false);
		if (rightUnion == UnionRead.Read) rightType = d.right.nodeType;
		if (leftUnion == UnionRead.Refused || rightUnion == UnionRead.Refused) { node.nodeType = booleanType(); return; }
	} else if (isAsgn) {
		const rightConverted = operandConverter(ctx, d.operator, d.right, leftType, rightType, false);
		if (rightConverted != null) {
			d.right = rightConverted;
			rightType = rightConverted.nodeType;
		} else if (operandReadsValue(ctx, d.operator, leftType, rightType, false) && valueOfInPlace(ctx, d.right)) {
			rightType = d.right.nodeType;
		}
	}
	if (d.operator == "=" && d.left.kind == NodeKind.ArrayLiteral) refuseHeldDestructuring(ctx, d.left, d.right);
	// Parity: standard reference node fitting — insert HiddenStdConv for narrowing assignment
	if (storesRight && leftType != null) {
		const assignMark = ctx.errors.length;
		if (heldTarget != null) d.right = fitNode(ctx, d.right, heldTarget, rightType);
		if (heldTarget == null || (!reportedErrorSince(ctx, assignMark) && d.right.nodeType != null)) {
			d.right = fitNode(ctx, d.right, ownedSlotOf(d.left) ? withoutOwned(leftType) : leftType, heldTarget != null ? d.right.nodeType : rightType);
		}
	}
	// Null RHS routes through the same relation as literal-field init
	// (semAsgn→fitNode→typeRel parity, scoped to Null: no flow-narrowing
	// dependency, so the terminal fitNode scope is not re-opened).
	if (d.operator == "=" && leftType != null && d.right.nodeType != null
			&& d.right.nodeType.kind == TypeKind.Null
			&& !isUnresolvedType(leftType)
			&& leftType.kind != TypeKind.Error
			&& !isAssignable(d.right.nodeType, heldTarget ?? leftType)) {
		addError(ctx,
			"Type 'null' is not assignable to type '" + typeDisplayName(heldTarget ?? leftType) + "'",
			d.right.location.line, d.right.location.column);
	}
	if (isAsgn && d.left.kind == NodeKind.MemberExpr && d.left.nodeType != null && isUnresolvedType(d.left.nodeType)) {
		const md = d.left.data as MemberExprData;
		const recvType = md.object.nodeType;
		if (recvType != null && hasAccessor(ctx, recvType, "set_" + md.property)) {
			node.nodeType = callSetter(ctx, node, d, md); return;
		}
		if (recvType != null && hasAccessor(ctx, recvType, "get_" + md.property)) {
			node.nodeType = errorType(); return;
		}
	}
	// Convention-based dynamic field write protocol:
	//   obj.foo = x  →  obj.setDynamicField("foo", x)
	// when:
	//   - foo is not a real field of obj's declared type, AND
	//   - obj's type has a registered extension `setDynamicField(this T, key: string, value: U): void`.
	// Mirrors the getDynamicField synthesis for reads and the
	// HashMap `m[k]=v` rewrite below. Compound ops (`+=`, etc.) are rejected
	// with a clear error since they need a read-modify-write cycle that the
	// protocol does not express.
	if (checkAssignmentWrite(ctx, node, d, isAsgn)) return;
	// Ref parity: initVar on assignment LHS
	if (isAsgn && d.left.kind == NodeKind.Identifier) {
		const lhsId = d.left.data as IdentifierData;
		// Ref parity: nfFirstWrite — set when first assignment is in same block as declaration
		if (!isInitialized(ctx.initTracker, lhsId.name)) {
			if (getDeclBlock(ctx.initTracker, lhsId.name) == ctx.initTracker.currentBlock) {
				node.flags = node.flags.incl(NodeFlag.FirstWrite);
			}
		}
		markInitialized(ctx.initTracker, lhsId.name);
		// Phase 4: reassignment invalidation now flows through the
		// binder's FlowAssignment node — no fact stack to purge.
	}
	if (d.operator == "=" && d.left.kind == NodeKind.ArrayLiteral) markAssignedTargets(ctx, d.left);
	if (isAsgn && ctx.ctorExits != null && d.left.kind == NodeKind.MemberExpr) {
		const lhsMember = d.left.data as MemberExprData;
		let lhsObject = lhsMember.object;
		if (lhsObject.kind == NodeKind.HiddenDeref) lhsObject = (lhsObject.data as HiddenDerefData).expr;
		if (lhsObject.kind == NodeKind.Identifier && (lhsObject.data as IdentifierData).name == "this") {
			markInitialized(ctx.initTracker, "this." + lhsMember.property);
		}
	}
	const brandWidened = widenBrandOperands(ctx, d, leftType, rightType);
	typeBinaryOperands(ctx, node, d, isAsgn, brandWidened ? d.left.nodeType : leftType, brandWidened ? d.right.nodeType : rightType, expectedType);
}

function checkAssignmentWrite(ctx: CheckerContext, node: Node, d: BinaryExprData, isAsgn: boolean): boolean {
	if (isAsgn && d.left.kind == NodeKind.MemberExpr
			&& d.left.nodeType != null
			&& isUnresolvedType(d.left.nodeType)
			&& ctx.extensionRegistry != null) {
		const md = d.left.data as MemberExprData;
		if (md.object.nodeType != null && md.property != "setDynamicField") {
			// Receiver-match against the un-peeled type (preserves Ref<T>
			// wrapping for reference types like JsonValue). Property-lookup
			// mirrors `checkMember`'s full chain: peel Alias/Ref/Struct/Union,
			// try `getProperty`, fall back to `lookupSymbol`+shape on the
			// type's name (the same "class-aware field delegation" path).
			// Skipping the fallback would mis-fire synthesis
			// on real fields like `MacroInvocationData.macroArgs` whose
			// alias isn't shaped until a read primes it.
			const recvType = md.object.nodeType;
			let probeType = recvType;
			let _peelHops = 0;
			while (_peelHops < 4) {
				_peelHops = _peelHops + 1;
				if (probeType.kind == TypeKind.Alias && probeType.typeReturn != null) {
					probeType = probeType.typeReturn;
					continue;
				}
				if (probeType.kind == TypeKind.Ref && probeType.typeReturn != null) {
					probeType = probeType.typeReturn;
					continue;
				}
				break;
			}
			const peeled = peelToStructOrUnion(probeType);
			if (peeled != null) probeType = peeled;
			let propertyExists = !isUnresolvedType(getProperty(probeType, md.property))
				|| (probeType.typeNames != null && probeType.typeNames.indexOf(md.property) >= 0);
			if (!propertyExists && probeType.sym != null) propertyExists = declaresField(ctx, probeType.sym, md.property);
			if (!propertyExists && recvType.sym != null) propertyExists = declaresField(ctx, recvType.sym, md.property);
			if (!propertyExists) {
				const setExts = findAllExtensionsByName(ctx.extensionRegistry, "setDynamicField");
				let extMatch = false;
						for (const e of setExts) {
							if (extDeclaresReceiver(e, recvType) || extDeclaresReceiver(e, probeType)) { extMatch = true; break; }
				}
				if (extMatch) {
					if (d.operator != "=") {
						const lhsRead = d.operator.slice(0, d.operator.length - 1);
						addError(ctx,
							`compound assignment '${d.operator}' is not supported on dynamic field '${md.property}'; rewrite as 'expr.${md.property} = expr.${md.property} ${lhsRead} value'`,
							node.location.line, node.location.column);
						node.nodeType = errorType(); return true;
					}
					const keyLit = createNodeAt(NodeKind.StringLiteral, { value: md.property }, node.location);
					const wargs: Node[] = [];
					wargs.push(keyLit);
					wargs.push(d.right);
					node.nodeType = rewriteAsMethodCall(ctx, node, md.object, "setDynamicField", wargs); return true;
				}
			}
		}
	}
	// Strings are immutable at the surface (docs/STRING-CONTRACT.md);
	// the byte-mutation story is the uint8[] buffer tier.
	if (isAsgn && d.left.kind == NodeKind.ArrayAccess) {
		const sad = d.left.data as ArrayAccessData;
		let strObjType = sad.array.nodeType;
		if (strObjType != null && strObjType.kind == TypeKind.Ref && strObjType.typeReturn != null) {
			strObjType = strObjType.typeReturn;
		}
		if (strObjType != null && isStringLike(strObjType)) {
			addError(ctx, "strings are immutable - mutate bytes via uint8[] (asBytes/asString) instead",
				node.location.line, node.location.column);
			node.nodeType = errorType(); return true;
		}
	}
	// HashMap<K,V> subscript write: `m[k] = v` → `m.set(k, v)`. Mutate the
	// whole BinaryExpr into a method call so the existing extension
	// resolution + lowering path handles it. Counterpart of the read-case
	// mutation in the ArrayAccess arm above.
	if (d.operator == "=" && d.left.kind == NodeKind.ArrayAccess) {
		const ad = d.left.data as ArrayAccessData;
		let setObjType = ad.array.nodeType;
		if (setObjType != null && setObjType.kind == TypeKind.Ref && setObjType.typeReturn != null) {
			setObjType = setObjType.typeReturn;
		}
		// cstring is an immutable FFI bridge — caller must materialise a
		// `string` before mutating bytes, as in the reference.
		if (setObjType != null && setObjType.kind == TypeKind.CString) {
			addError(ctx, "cstring doesn't support `[]=` operator — convert to string first",
				node.location.line, node.location.column);
			node.nodeType = errorType(); return true;
		}
		if (setObjType != null && setObjType.kind == TypeKind.GenericInstance
			&& isIndexableMapType(setObjType)) {
			const wargs: Node[] = [];
			wargs.push(ad.index);
			wargs.push(d.right);
			node.nodeType = rewriteAsMethodCall(ctx, node, ad.array, "set", wargs); return true;
		}
	}
	return false;
}

function typeBinaryOperands(ctx: CheckerContext, node: Node, d: BinaryExprData, isAsgn: boolean, leftType: Type | null, rightType: Type | null, expectedType: Type | null): void {
	// Post-hoc literal coercion: if one side is typed integer and other is integer literal that fits, coerce.
	// Example: `h: int64; h * 33` — coerces literal 33 (default int32) to int64.
	let effLeft = leftType != null ? peelTransparentInstance(leftType) : null;
	let effRight = rightType != null ? peelTransparentInstance(rightType) : null;
	const rightAsFloat32 = leftType != null && leftType.kind == TypeKind.Float32 ? constantAdoptsFloat32(d.right) : null as unknown as Node;
	const leftAsFloat32 = rightAsFloat32 == null && !isAsgn && rightType != null && rightType.kind == TypeKind.Float32 ? constantAdoptsFloat32(d.left) : null as unknown as Node;
	if (isIntegerType(leftType) && rightType != null
		&& isNodeIntLit(d.right) && literalFitsInType(d.right, leftType!, false)) {
		effRight = leftType;
		d.right.nodeType = leftType;
	} else if (isIntegerType(rightType) && leftType != null
		&& isNodeIntLit(d.left) && literalFitsInType(d.left, rightType!, false)) {
		effLeft = rightType;
		d.left.nodeType = rightType;
	} else if (leftType != null && leftType.kind == TypeKind.Float32 && literalAdoptsFloat32(d.right)) {
		reportFloat32LiteralRange(ctx, d.right);
		effRight = leftType;
		d.right.nodeType = leftType;
	} else if (rightType != null && rightType.kind == TypeKind.Float32 && literalAdoptsFloat32(d.left)) {
		reportFloat32LiteralRange(ctx, d.left);
		effLeft = rightType;
		d.left.nodeType = rightType;
	} else if (rightAsFloat32 != null) {
		reportFloat32LiteralRange(ctx, rightAsFloat32);
		d.right = rightAsFloat32;
		effRight = leftType;
	} else if (leftAsFloat32 != null) {
		reportFloat32LiteralRange(ctx, leftAsFloat32);
		d.left = leftAsFloat32;
		effLeft = rightType;
	} else {
		const constRight = constantOperandAs(d.right, d.left, leftType);
		const constLeft = constRight == null && !isAsgn ? constantOperandAs(d.left, d.right, rightType) : null as unknown as Node;
		if (constRight != null) {
			d.right = constRight;
			effRight = leftType;
		} else if (constLeft != null) {
			d.left = constLeft;
			effLeft = rightType;
		}
	}
	if (d.operator == "instanceof" && d.right.resolvedSym != null
		&& d.right.resolvedSym.symbolKind == SymbolKind.Class && symGenericParams(d.right.resolvedSym) != "") {
		if (genericInstanceMembers(effLeft, d.right.resolvedSym) == null) {
			addError(ctx, "instanceof cannot test the generic class " + d.right.resolvedSym.name + " without its type arguments — each instance has its own identity; read it with `as " + d.right.resolvedSym.name + "<…>`", d.right.location.line, d.right.location.column);
		} else {
			for (const m of effLeft!.typeChildren) instantiateParentClass(m, ctx);
		}
	}
	// Bitwise ops require integer operands (reference parity: no float overloads)
	// Insert implicit number → int32 cast for C backend
	if ((isUnknownType(effLeft) || isUnknownType(effRight))
		&& d.operator != "=" && d.operator != "===" && d.operator != "!=="
		&& d.operator != "==" && d.operator != "!="
		&& d.operator != "&&" && d.operator != "||" && d.operator != "??"
		&& d.operator != "&&=" && d.operator != "||=" && d.operator != "??="
		&& d.operator != "instanceof") {
		addError(ctx, "operator '" + d.operator + "' cannot be applied to 'unknown' — narrow with an explicit cast", node.location.line, node.location.column);
	}
	if (d.operator == "+=" && effLeft != null && effRight != null && isNumeric(effLeft) && isStringLike(effRight)) {
		addError(ctx, "Type 'string' is not assignable to type '" + typeDisplayName(effLeft) + "'", d.right.location.line, d.right.location.column);
		node.nodeType = errorType();
		return;
	}
	if ((d.operator == "+" || d.operator == "+=") && effLeft != null && effRight != null) {
		const textOperand = isStringLike(effLeft) ? d.right : (isStringLike(effRight) ? d.left : null);
		const textless = textOperand != null ? textlessValue(textOperand == d.right ? effRight : effLeft) : "";
		if (textless != "") {
			addError(ctx, textless, textOperand!.location.line, textOperand!.location.column);
			node.nodeType = errorType();
			return;
		}
	}
	const voidLeft = effLeft != null && effLeft.kind == TypeKind.Void;
	const voidRight = effRight != null && effRight.kind == TypeKind.Void;
	if ((voidLeft || voidRight) && d.operator != "=") {
		const voidOther = voidLeft ? effRight : effLeft;
		const isEqOp = d.operator == "===" || d.operator == "!=="
			|| d.operator == "==" || d.operator == "!=";
		const otherNullish = voidOther != null
			&& (voidOther.kind == TypeKind.Null || voidOther.kind == TypeKind.Void);
		const nullishOk = d.operator == "??" || d.operator == "??=";
		if (d.operator == "&&" || d.operator == "||"
			|| d.operator == "&&=" || d.operator == "||=") {
			addError(ctx, "an expression of type 'void' cannot be tested for truthiness",
				node.location.line, node.location.column);
		} else if (isEqOp && !otherNullish) {
			addError(ctx, "comparison of 'void' and '" + typeDisplayName(voidOther!)
				+ "' — the types have no overlap; a void result only equals null",
				node.location.line, node.location.column);
		} else if (!isEqOp && !nullishOk) {
			addError(ctx, "operator '" + d.operator
				+ "' cannot be applied to 'void' — a void call produces no value",
				node.location.line, node.location.column);
		}
	}
	if (isBitwiseBinaryOp(d.operator)) {
		const userBitwise = effLeft != null && effRight != null ? bindDeclaredOperator(ctx, node, d.operator, [effLeft, effRight]) : null;
		if (userBitwise != null) {
			node.nodeType = userBitwise; return;
		}
		checkBitwiseOperands(ctx, d.operator, effLeft!, effRight!, node);
		if (effLeft != null && effLeft.kind == TypeKind.Number) {
			d.left = wrapInConv(d.left, createPrimitive(TypeKind.Int32));
			effLeft = createPrimitive(TypeKind.Int32);
		}
		if (effRight != null && effRight.kind == TypeKind.Number) {
			d.right = wrapInConv(d.right, createPrimitive(TypeKind.Int32));
			effRight = createPrimitive(TypeKind.Int32);
		}
	} else if (isBitwiseCompoundOp(d.operator)) {
		const bitMark = ctx.errors.length;
		checkBitwiseOperands(ctx, d.operator, effLeft!, effRight!, node);
		if (reportedErrorSince(ctx, bitMark)) { node.nodeType = errorType(); return; }
		if (effRight != null && effRight.kind == TypeKind.Number) {
			d.right = wrapInConv(d.right, createPrimitive(TypeKind.Int32));
			effRight = createPrimitive(TypeKind.Int32);
		}
	}
	if (d.operator == "+" && effLeft != null && effRight != null) {
		if (effLeft.kind == TypeKind.CString && isStringLike(effRight)) {
			addError(ctx, "Type 'cstring' is not assignable to type 'string'" + cstringIntoStringHint(effLeft, stringType()) + " in parentheses, (… as string), because 'as' binds looser than '+'", d.left.location.line, d.left.location.column);
		}
		if (effRight.kind == TypeKind.CString && isStringLike(effLeft)) {
			addError(ctx, "Type 'cstring' is not assignable to type 'string'" + cstringIntoStringHint(effRight, stringType()) + " in parentheses, (… as string), because 'as' binds looser than '+'", d.right.location.line, d.right.location.column);
		}
	}
	if ((d.operator == "+" || d.operator == "+=") && effLeft != null && effRight != null) {
		if (isStringLike(effLeft) && !isStringLike(effRight)) {
			const convRight = synthStringify(ctx, d.right);
			if (convRight != null) {
				d.right = convRight;
				effRight = stringType();
			}
		} else if (d.operator == "+" && isStringLike(effRight) && !isStringLike(effLeft)) {
			const convLeft = synthStringify(ctx, d.left);
			if (convLeft != null) {
				d.left = convLeft;
				effLeft = stringType();
			}
		}
	}
	const isArithmeticOp = d.operator == "+" || d.operator == "-" || d.operator == "*"
		|| d.operator == "/" || d.operator == "%" || d.operator == "**";
			const isEqualityOp = d.operator == "==" || d.operator == "!=" || d.operator == "===" || d.operator == "!==";
			if (isArithmeticOp || (isComparisonOp(d.operator) && !isEqualityOp)) {
		const userResult = effLeft != null && effRight != null ? bindDeclaredOperator(ctx, node, d.operator, [effLeft, effRight]) : null;
		if (userResult != null) {
			node.nodeType = userResult; return;
		}
	}
	const isRelational = d.operator == "<" || d.operator == ">" || d.operator == "<=" || d.operator == ">=";
	const isConcat = d.operator == "+" && (isStringLike(effLeft) || isStringLike(effRight));
	if ((isArithmeticOp || isRelational) && !isConcat
		&& (isMaybeType(effLeft) || isMaybeType(effRight))) {
		const maybeSide = isMaybeType(effLeft) ? effLeft : effRight;
		const innerName = maybeSide.typeReturn != null ? typeDisplayName(maybeSide.typeReturn) : "T";
		addError(ctx, "operand of '" + d.operator + "' is possibly null (" + innerName + " | null) — unwrap with '!', '??', or a null check first", node.location.line, node.location.column);
		node.nodeType = isRelational ? booleanType() : ((maybeSide.typeReturn != null) ? maybeSide.typeReturn : inferredType());
		return;
	}
	if (refuseDisjointStrings(ctx, d.operator, d.left, d.right, node)) { node.nodeType = errorType(); return; }
	if (refuseProxyOperator(ctx, d.operator, d.left.nodeType, d.right.nodeType, node)) { node.nodeType = errorType(); return; }
	if (isEqualityOp && effLeft != null && effRight != null && effLeft.kind != TypeKind.Null && effRight.kind != TypeKind.Null && (holdsJsKept(effLeft) || holdsJsKept(effRight))) {
		addError(ctx, "a JsFunction is compared only against null: keep the owner under a key of your own (an id, or the closure's own variable) and compare that", node.location.line, node.location.column);
		node.nodeType = booleanType();
		return;
	}
	const distinctCompared = (isEqualityOp || isRelational) && effLeft != null && effRight != null
		? fitDistinctComparison(ctx, node, d, effLeft, effRight) : DistinctComparison.None;
	if (distinctCompared == DistinctComparison.Refused) { node.nodeType = errorType(); return; }
	if (distinctCompared == DistinctComparison.Bound) {
		if (node.kind == NodeKind.BinaryExpr) node.nodeType = bindDeclaredOperator(ctx, node, d.operator, [d.left.nodeType!, d.right.nodeType!]) ?? errorType();
		return;
	}
	if (distinctCompared == DistinctComparison.AtBase) {
		effLeft = peelTransparentInstance(d.left.nodeType!);
		effRight = peelTransparentInstance(d.right.nodeType!);
		const userAtBase = isRelational ? bindDeclaredOperator(ctx, node, d.operator, [effLeft, effRight]) : null;
		if (userAtBase != null) { node.nodeType = userAtBase; return; }
	}
	if (isEqualityOp && effLeft != null && effRight != null && refuseMatchStructEquality(ctx, node, d, effLeft, effRight)) { node.nodeType = booleanType(); return; }
	if ((isEqualityOp || isRelational) && effLeft != null && effRight != null && fitComparedOperands(ctx, d, effLeft, effRight)) {
		effLeft = peelTransparentInstance(d.left.nodeType!);
		effRight = peelTransparentInstance(d.right.nodeType!);
	}
	const tplOpName = (d.operator == "!=" || d.operator == "!==") ? "!="
		: ((d.operator == ">" || d.operator == ">=") ? d.operator : "");
	if (tplOpName != "" && effLeft != null && effRight != null
		&& !isMaybeType(effLeft) && !isMaybeType(effRight)
		&& effLeft.kind != TypeKind.Null && effRight.kind != TypeKind.Null
		&& !hasGenericParams(effLeft) && !hasGenericParams(effRight)
		&& ((isStringLike(effLeft) && isStringLike(effRight))
					|| (isStructOperand(effLeft) && isStructOperand(effRight) && sameType(effLeft, effRight))
			|| (effLeft.kind == TypeKind.Tuple && effRight.kind == TypeKind.Tuple)
			|| (tplOpName == "!=" && effLeft.kind == TypeKind.SizedArray
				&& effRight.kind == TypeKind.SizedArray)
					|| (effLeft.kind == TypeKind.Ref && effRight.kind == TypeKind.Ref && sameType(effLeft, effRight))
			|| (tplOpName == "!=" && !isBuiltinOperand(effLeft) && sameType(effLeft, effRight) && ctx.extensionRegistry != null
				&& resolveUserOperator(ctx, "==", [effLeft, effRight]) != null))) {
		const opConc = ctx.extensionRegistry != null
			? resolveOperatorCall(ctx.table, ctx.extensionRegistry, tplOpName, [effLeft, effRight])
			: null as unknown as ExtensionMethod;
		if (opConc == null) {
			const opSym = lookupSymbol(ctx.table, tplOpName);
			if (opSym != null) {
				const tplCands = [opSym];
				for (const ov of opSym.overloads) tplCands.push(ov);
				for (const cand of tplCands) {
					if (!isTemplateSym(cand)) continue;
					const synthCall = { callee: null as unknown as Node, arguments: [d.left, d.right], isDirectCall: false, resolvedOverloadIdx: -1 } as CallExprData;
					node.nodeType = expandTemplate(ctx, cand, node, synthCall, expectedType);
					return;
				}
			}
		}
	}
	const beforeLeft = d.left;
	const beforeRight = d.right;
	const beforeLeftType = d.left.nodeType;
	const beforeRightType = d.right.nodeType;
	widenEqualityOperand(ctx, d);
	if (d.left != beforeLeft || d.left.nodeType != beforeLeftType) effLeft = d.left.nodeType;
	if (d.right != beforeRight || d.right.nodeType != beforeRightType) effRight = d.right.nodeType;
	if (isEqualityOp && effLeft != null && effRight != null
		&& d.left.kind != NodeKind.NullLiteral && d.right.kind != NodeKind.NullLiteral) {
		effLeft = storedTypeOfNullRead(d.left, effLeft, effLeft);
		effRight = storedTypeOfNullRead(d.right, effRight, effRight);
	}
			if (effLeft != null && effRight != null && synthValueEquality(ctx, node, d, effLeft, effRight)) return;
	if (isRelational) checkRelationalOperands(ctx, d.operator, effLeft!, effRight!, node);
	if (isComparisonOp(d.operator) || (isArithmeticOp && d.operator != "**")) refuseMixedSignedOperands(ctx, d.operator, effLeft, effRight, node);
	if (rejectBigIntMix(ctx, d.operator, effLeft, effRight, node)) { node.nodeType = errorType(); return; }
	if (rejectCharArith(ctx, d.operator, effLeft, effRight, node)) { node.nodeType = errorType(); return; }
	if (rejectLossyIntFloatMix(ctx, d.operator, d.left, d.right, effLeft, effRight)) { node.nodeType = errorType(); return; }
	if (checkBinaryOperands(ctx, d.operator, effLeft!, effRight!, node)) { node.nodeType = errorType(); return; }
	if (compoundOperandRefuses(d.operator, effLeft, effRight)) {
		reportCompoundOperand(ctx, d.operator, d.left, d.right, effRight!, effLeft!);
		node.nodeType = errorType();
		return;
	}
	if (isBitwiseCompoundOp(d.operator) && effLeft != null && effRight != null) {
		const base = d.operator.slice(0, d.operator.length - 1);
		const stored = inferBinaryOp(base, effLeft, effRight);
		if (stored != null && !isAssignable(stored, effLeft)) {
			addError(ctx, "'" + d.operator + "' cannot store the '" + typeDisplayName(stored) + "' result of '" + base + "' in '"
				+ typeDisplayName(effLeft) + "'", node.location.line, node.location.column);
			node.nodeType = errorType();
			return;
		}
	}
	const nullishJoined = d.operator == "??" ? fitNullishArms(ctx, d, effLeft, effRight, expectedType, node == ctx.conversionOperand) : null;
	if (nullishJoined != null) { node.nodeType = nullishJoined; return; }
	const shortJoined = d.operator == "&&" || d.operator == "||" ? shortCircuitType(ctx, d, effLeft) : null;
	if (shortJoined != null) { node.nodeType = shortJoined; return; }
	bindAssignOrEqualityOperator(ctx, node, d, effLeft, effRight);
	node.nodeType = exactConstantType(ctx, node, inferBinaryOp(d.operator, effLeft!, effRight!));
	if (d.operator == "??" && node.nodeType != null && isMaybeType(node.nodeType)) {
		d.right = fitJoinedBranch(ctx, d.right, node.nodeType);
	}
}

// The type an object literal is stamped with: the expected type without ownership modifiers,
// Maybe<T> reduced to T so fitNode sees the T -> Maybe<T> gap and inserts the wrap (otherwise
// codegen writes the literal's fields into the Maybe slot), Ref|null reduced to Ref so a class
// literal still heap-allocates.
function literalStampType(expectedType: Type | null, fallback: Type): Type {
	let stampType = skipModifier(expectedType);
	if (stampType != null && isMaybeType(stampType)) {
		stampType = stampType.typeReturn != null ? stampType.typeReturn : fallback;
	}
	const stampRef = stampType != null ? unwrapRefNullUnion(stampType) : null;
	if (stampRef != null) stampType = stampRef;
	return stampType != null ? stampType : fallback;
}

function putLiteralField(names: string[], types: Type[] | null, name: string, t: Type | null): void {
	const at = names.indexOf(name);
	if (at < 0) {
		names.push(name);
		if (types != null) types.push(t!);
	} else if (types != null) {
		types[at] = t!;
	}
}

function literalFields(ctx: CheckerContext, d: ObjectLiteralData, names: string[], types: Type[] | null): void {
	for (let i = 0; i < d.keys.length && i < d.properties.length; i += 1) {
		const value = d.properties[i];
		if (d.keys[i] == "..." && value.kind == NodeKind.SpreadExpr) {
			checkExpr(ctx, value, null);
			const fields = spreadFieldsOf((value.data as SpreadExprData).spreadArg.nodeType);
			if (fields != null) {
				for (let fi = 0; fi < fields.typeNames.length && fi < fields.typeChildren.length; fi += 1) {
					putLiteralField(names, types, fields.typeNames[fi], fields.typeChildren[fi]);
				}
				continue;
			}
		}
		let probed: Type | null = null;
		if (types != null) {
			const probe = cloneNodeForCheck(value);
			checkExpr(ctx, probe, null);
			probed = probe.nodeType;
		}
		putLiteralField(names, types, d.keys[i], probed);
	}
}

function soleMapMember(union: Type): int32 {
	let found: int32 = -1;
	for (let mi: int32 = 0; mi < union.typeChildren.length; mi += 1) {
		if (!isIndexableMapType(union.typeChildren[mi])) continue;
		if (found >= 0) return -1;
		found = mi;
	}
	return found;
}

function memberBuiltFromSpread(d: ObjectLiteralData, union: Type, names: string[]): int32 {
	if (!d.keys.includes("...") || d.keys.includes("__computed__") || names.includes("...")) return -1;
	let built: int32 = -1;
	for (let mi: int32 = 0; mi < union.typeChildren.length; mi += 1) {
		const body = objectTypeBody(union.typeChildren[mi]);
		if (body == null) return -1;
		let whole = true;
		for (const field of body.typeNames) {
			if (!names.includes(field) && (body.optionalFields == null || !body.optionalFields.includes(field))) whole = false;
		}
		if (whole && (built < 0 || body.typeNames.length > objectTypeBody(union.typeChildren[built])!.typeNames.length)) built = mi;
	}
	if (built < 0) return -1;
	const builtFields = objectTypeBody(union.typeChildren[built])!.typeNames;
	for (const name of names) {
		if (builtFields.includes(name)) continue;
		if (d.keys.includes(name)) return -1;
		for (const member of union.typeChildren) {
			if (objectTypeBody(member)!.typeNames.includes(name)) return -1;
		}
	}
	return built;
}

function refuseLiteralNoMemberHolds(ctx: CheckerContext, node: Node, d: ObjectLiteralData, union: Type, names: string[]): boolean {
	if (d.keys.length == 0 || d.keys.includes("__computed__") || names.includes("...")) return false;
	for (const member of union.typeChildren) {
		if (objectTypeBody(member) == null) return false;
	}
	const shown = typeDisplayName(union);
	let unknownKey = false;
	for (let ki = 0; ki < d.keys.length; ki += 1) {
		const key = d.keys[ki];
		let declared = key == "...";
		for (const member of union.typeChildren) {
			if (objectTypeBody(member)!.typeNames.includes(key)) declared = true;
		}
		if (declared) continue;
		unknownKey = true;
		if (d.keyLocations != null && ki < d.keyLocations.length) {
			const kl = d.keyLocations[ki];
			addErrorRange(ctx, `'${key}' does not exist in type '${shown}'`, kl.line, kl.column, kl.column + key.length);
		} else {
			addError(ctx, `'${key}' does not exist in type '${shown}'`, node.location.line, node.location.column);
		}
	}
	if (!unknownKey) {
		const fit = d.keys.includes("...") ? `the fields '${names.join("', '")}' fit no single member of '${shown}'` : `no member of '${shown}' declares '${names.join("' and '")}' together`;
		addError(ctx, `${fit} — a value of the union is one member, so give the fields of one member`, node.location.line, node.location.column);
	}
	for (const value of d.properties) {
		if (value.kind != NodeKind.SpreadExpr) checkExpr(ctx, value, null);
	}
	return true;
}

// A field written `name?` holds null when the key was left out; a spread of it then keeps
// the value given before it, as a spread skips a missing key (reference: getSpreadType).
function spreadFieldOptional(entry: Node, name: string): boolean {
	if (entry.kind != NodeKind.SpreadExpr) return false;
	const fields = spreadFieldsOf((entry.data as SpreadExprData).spreadArg.nodeType);
	return fields != null && fields.optionalFields != null && fields.optionalFields.indexOf(name) >= 0;
}

function givenBefore(d: ObjectLiteralData, at: int32, name: string): boolean {
	for (let j = 0; j < at && j < d.properties.length; j += 1) {
		if (d.keys[j] == name || (d.keys[j] == "..." && spreadFieldType(d.properties[j], name) != null)) return true;
	}
	return false;
}

function spreadFieldType(entry: Node, name: string): Type | null {
	if (entry.kind != NodeKind.SpreadExpr) return null;
	const fields = spreadFieldsOf((entry.data as SpreadExprData).spreadArg.nodeType);
	if (fields == null) return null;
	const at = fields.typeNames.indexOf(name);
	return at >= 0 && at < fields.typeChildren.length ? fields.typeChildren[at] : null;
}

function spreadGivenLast(ctx: CheckerContext, d: ObjectLiteralData, name: string): Type | null {
	let given: Type | null = null;
	for (let i = 0; i < d.keys.length && i < d.properties.length; i += 1) {
		if (d.keys[i] == name) {
			given = null;
		} else if (d.keys[i] == "..." && d.properties[i].kind == NodeKind.SpreadExpr) {
			checkExpr(ctx, d.properties[i], null);
			const t = spreadFieldType(d.properties[i], name);
			if (t != null) given = t;
		}
	}
	return given;
}

function givenAfter(d: ObjectLiteralData, at: int32, name: string): boolean {
	for (let j = at + 1; j < d.keys.length && j < d.properties.length; j += 1) {
		if (d.keys[j] == name) return true;
		if (d.keys[j] == "..." && spreadFieldType(d.properties[j], name) != null && !spreadFieldOptional(d.properties[j], name)) return true;
	}
	return false;
}

function refuseViewTypeArguments(ctx: CheckerContext, node: Node, built: Type): Type {
	const fault = viewTypeArgumentFault(built);
	if (fault != "") addError(ctx, fault, node.location.line, node.location.column);
	return built;
}

function refuseOverwrittenKeys(ctx: CheckerContext, d: ObjectLiteralData, spreadAt: int32, name: string): void {
	for (let j = spreadAt - 1; j >= 0; j -= 1) {
		if (j >= d.properties.length) continue;
		if (d.keys[j] == "..." && spreadFieldType(d.properties[j], name) != null) return;
		if (d.keys[j] != name) continue;
		const at = d.keyLocations != null && j < d.keyLocations.length && d.keyLocations[j].line > 0 ? d.keyLocations[j] : d.properties[j].location;
		addErrorRange(ctx, `'${name}' is specified more than once, so this usage will be overwritten: the spread after it gives '${name}'`,
			at.line, at.column, at.column + name.length);
	}
}

function fitSpreadField(ctx: CheckerContext, entry: Node, name: string, held: Type, slot: Type): void {
	const read = createNodeAt(NodeKind.MemberExpr, { object: (entry.data as SpreadExprData).spreadArg, property: name, isOptional: false } as MemberExprData, entry.location);
	read.nodeType = held;
	read.flags = read.flags.incl(NodeFlag.Sem);
	const mark = ctx.errors.length;
	fitNode(ctx, read, slot, held);
	if (!reportedErrorSince(ctx, mark)) return;
	let why = "";
	for (let i = mark; i < ctx.errors.length && why == ""; i += 1) {
		if (ctx.errors[i].severity == Severity.Error) why = ctx.errors[i].message;
	}
	while (ctx.errors.length > mark) { ctx.errors.pop(); }
	addError(ctx, `field '${name}' from the spread does not fit the literal's '${name}': ${why}; write '${name}' after the spread`,
		entry.location.line, entry.location.column);
}

function spreadsUnionOfObjects(operand: Type | null): boolean {
	const bare = skipModifier(operand);
	return bare != null && bare.kind == TypeKind.Union && !isMaybeType(bare)
		&& unwrapRefNullUnion(bare) == null && !hasGenericParams(bare);
}

function judgeSpreadFields(ctx: CheckerContext, d: ObjectLiteralData, target: Type | null): void {
	for (let i = 0; i < d.keys.length && i < d.properties.length; i += 1) {
		const entry = d.properties[i];
		if (d.keys[i] != "..." || entry.kind != NodeKind.SpreadExpr) continue;
		const operand = (entry.data as SpreadExprData).spreadArg.nodeType;
		if (getBuiltinKind(operand) != BuiltinKind.None) {
			addError(ctx, `cannot spread a ${typeDisplayName(operand!)} into an object literal: its contents are not fields; copy the entries with a loop`,
				entry.location.line, entry.location.column);
			continue;
		}
		if (refuseActorAsObject(ctx, declaringSymOf(operand), "spread", entry.location.line, entry.location.column)) continue;
		const fields = spreadFieldsOf(operand);
		if (fields == null && spreadsUnionOfObjects(operand)) {
			addError(ctx, `cannot spread a value of '${typeDisplayName(operand!)}' into an object literal: a union has no single set of fields; narrow it to one member first`,
				entry.location.line, entry.location.column);
			continue;
		}
		if (fields == null) continue;
		for (let fi = 0; fi < fields.typeNames.length && fi < fields.typeChildren.length; fi += 1) {
			const name = fields.typeNames[fi];
			const optional = fields.optionalFields != null && fields.optionalFields.indexOf(name) >= 0;
			if (!optional) refuseOverwrittenKeys(ctx, d, i, name);
			const at = target != null && target.typeNames != null ? target.typeNames.indexOf(name) : -1;
			if (target == null || at < 0 || at >= target.typeChildren.length || givenAfter(d, i, name)) continue;
			const held = optional && givenBefore(d, i, name) ? withoutNullMember(fields.typeChildren[fi]) : fields.typeChildren[fi];
			fitSpreadField(ctx, entry, name, held, target.typeChildren[at]);
		}
	}
}

function genericFieldContext(formal: Type, key: string): Type | null {
	const at = formal.typeNames.indexOf(key);
	if (at < 0 || at >= formal.typeChildren.length) return null;
	const field = formal.typeChildren[at];
	if (field.kind == TypeKind.GenericParam) return field;
	const inner = peelToStructOrUnion(field);
	return inner != null && inner.kind == TypeKind.Struct && hasGenericParams(inner) ? field : null;
}

function checkObjectLiteral(ctx: CheckerContext, node: Node, expectedType: Type | null): void {
	const d = node.data as ObjectLiteralData;
	// Unwrap ownership modifiers (Sink/Lent/Var) and Ref — transparent wrappers.
	// Reference parity: skipTypes({tySink, tyOwned})
	let objExpected = skipModifier(expectedType);
	if (objExpected != null && objExpected.kind == TypeKind.Borrow && objExpected.typeReturn != null) {
		expectedType = objExpected.typeReturn;
		objExpected = skipModifier(expectedType);
	}
	// Union(Ref<T>, Null) — pick the Ref member for context propagation.
	// Source-level nullable type is preserved on node.nodeType below; this
	// only affects how field-types flow into the literal's properties.
	if (objExpected != null) {
		const refMember = unwrapRefNullUnion(objExpected);
		if (refMember != null) objExpected = refMember;
	}
	if (objExpected != null && isAtomicRef(objExpected) && !isLockedRef(objExpected)
		&& objExpected.typeReturn != null && !hasGenericParams(objExpected.typeReturn)) {
		checkArcPointeeSendable(ctx, objExpected.typeReturn, (owner: Type): boolean => declaresUserHook(instantiationOf(ctx), owner), node.location.line, node.location.column);
	}
	// Unwrap Ref for class types — ObjectLiteral constructs the inner struct
	if (objExpected != null && objExpected.kind == TypeKind.Ref && objExpected.typeReturn != null) {
		objExpected = objExpected.typeReturn;
	}
	// Unwrap Maybe<T> for inner shape matching — `{ kind: 7 }` flowing into
	// a `Token | null` slot matches Token's fields, not Maybe<Token>'s
	// `{ value, present }` wrapper. fitNode at the call site inserts the
	// wrap after this node is shape-checked. Mirrors the Ref/Union peels above.
	if (objExpected != null && isMaybeType(objExpected) && objExpected.typeReturn != null) {
		objExpected = objExpected.typeReturn;
	}
	// Map<K,V> literal (the insertion-ordered one — matches JS object literal
	// key order): `{ "foo": 1 }` assigned to an ordered Map target is rewritten
	// in-place to `mapFromPairs<K,V>([keys], [values])` — a call to a std
	// helper that constructs a populated Map. The rewrite happens DURING
	// checking so monomorphization (which runs after checking) sees the
	// call with typed arguments and properly specializes it.
	//
	// This covers both `Map<K,V>` and `{ [key: K]: V }` — the index signature
	// is normalized to Map<K,V> during resolveAnnotation. Also supports an
	// explicit `HashMap<K,V>` target: the object literal provides keys/values
	// in declared order; HashMap simply drops the ordering guarantee. The
	// only difference is which builder we emit (mapFromPairs vs hashMapFromPairs).
	if (objExpected != null && objExpected.kind == TypeKind.GenericInstance
		&& isIndexableMapType(objExpected)
		&& objExpected.typeChildren != null && objExpected.typeChildren.length == 2) {
		const mapKeyType = objExpected.typeChildren[0];
		const mapValType = objExpected.typeChildren[1];
		refuseUnhashableKey(ctx, objExpected, node);
		// 1. Validate every value against V and emit errors on mismatch.
		let mli = 0;
		while (mli < d.properties.length) {
			checkExpr(ctx, d.properties[mli], mapValType);
			const vt = d.properties[mli].nodeType;
			if (vt != null && mapValType != null && !isAssignable(vt, mapValType)) {
				const keyName = mli < d.keys.length ? d.keys[mli] : "";
				addError(ctx, "Map value for key '" + keyName + "' has type that is not assignable to V", node.location.line, node.location.column);
			}
			mli = mli + 1;
		}
		// 2. Build keys array — StringLiterals stamped with K.
		const mtok = createToken(TokenKind.Ident, "", node.location.line);
		const keyNodes: Node[] = [];
		let ki = 0;
		while (ki < d.keys.length) {
			const kNode = createNode(NodeKind.StringLiteral, { value: d.keys[ki] }, mtok);
			kNode.nodeType = mapKeyType;
			kNode.flags = kNode.flags.incl(NodeFlag.Sem);
			keyNodes.push(kNode);
			ki = ki + 1;
		}
		const keysArr = createNode(NodeKind.ArrayLiteral, { elements: keyNodes }, mtok);
		keysArr.nodeType = createRef(createArray(mapKeyType));
		keysArr.flags = keysArr.flags.incl(NodeFlag.Sem);
		// 3. Build values array — reuse the already-checked property nodes.
		const valNodes: Node[] = [];
		let vi = 0;
		while (vi < d.properties.length) {
			const value = d.properties[vi];
			valNodes.push(value.nodeType != null && isAssignable(value.nodeType, mapValType) ? fitNode(ctx, value, mapValType, value.nodeType) : value);
			vi = vi + 1;
		}
		const valsArr = createNode(NodeKind.ArrayLiteral, { elements: valNodes }, mtok);
		valsArr.nodeType = createRef(createArray(mapValType));
		valsArr.flags = valsArr.flags.incl(NodeFlag.Sem);
		// 4. Build the builder callee (mapFromPairs for ordered Map,
		// hashMapFromPairs for HashMap) + mutate this node into the call.
		const builderName = declaringSymOf(objExpected) == stdSymbol(ctx, "HashMap") ? "hashMapFromPairs" : "mapFromPairs";
		const builder = stdSymbol(ctx, builderName);
		if (builder == null) throw new Error(`internal: the prelude declares no ${builderName}`);
		ensureShaped(builder, ctx);
		markUsedIn(ctx, builder);
		node.kind = NodeKind.CallExpr;
		node.data = boundCallOf(builder, [keysArr, valsArr], node.location).data;
		node.flags = node.flags.excl(NodeFlag.Sem);
		node.nodeType = null;
		// 5. Re-check as a call. Generic inference on mapFromPairs<K,V>
		// binds K and V from the typed array arguments, and the #29 fix
		// ensures the internal m.set(...) calls get monomorphized.
		node.nodeType = checkCallExpr(ctx, node, objExpected); return;
	}
	// Unwrap GenericInstance (e.g., Result<T, E>) to inner Struct or Union.
	// Walk through typeReturn (eagerly instantiated body) or typeExtra
	// (unsubstituted base) until we reach a Struct or Union. Handle nested
	// GenericInstance (e.g., MyResult<T, E> = Ref<MyData<T, E>> where MyData
	// is itself generic) by recursing through GI/Ref wrappers.
	const literalOwnerSym = declaringSymOf(objExpected);
	const literalClassType = objExpected;
	objExpected = peelToStructOrUnion(objExpected);
	// A generic-containing expected type (un-instantiated formal like
	// `{ v: T }` at a call site whose T is still unbound) must NOT be
	// adopted: stamping it makes the literal's type identical to the
	// formal, so unifyType's identity check derives zero bindings and
	// the generic is never instantiated (loud missing-symbol C error),
	// while the literal's fields emit as void*. Fall through to the
	// self-synthesized anonymous struct — unification against the formal
	// then binds T from the literal's own concrete field types.
	if (objExpected != null && objExpected.kind == TypeKind.Struct
		&& objExpected.typeChildren != null
		&& !hasGenericParams(objExpected)) {
		// Reference parity: stamp literal with expected type, propagate field types
		// For class types, keep Ref wrapper so codegen knows to heap-allocate.
		// Skip ownership modifiers (Sink/Lent/Var) — transparent for codegen.
		const stampType = peelTransparentInstance(literalStampType(expectedType, objExpected));
		node.nodeType = stampType;
		// Pin to consts so the inner while-loop body sees non-null typeNames/
		// typeChildren — flow narrowing on `let objExpected` doesn't reach
		// inside nested loops via the binder's current narrowing rules.
		const objE = objExpected;
		const objNames = objE.typeNames;
		const objChildren = objE.typeChildren;
		const containerName = objE.typeName != null ? objE.typeName : "";
		// Record the literal's own contextual type so the LSP can complete its
		// fields wherever it sits — argument, return, nested — instead of
		// climbing to an annotated VariableDecl that may not exist.
		sgRecordSym(ctx, node.location.line, node.location.column, node.location.column + 1,
			null, objE, SymbolKind.Interface, "", containerName, false);
		let fi = 0;
		while (fi < d.properties.length) {
			// Name-based field lookup: match literal key against struct typeNames
			let fieldExpected: Type | null = null;
			const keyName = fi < d.keys.length ? d.keys[fi] : "";
			if (keyName != "" && keyName != "..." && keyName != "__computed__"
				&& objNames != null) {
				let ni = 0;
				while (ni < objNames.length) {
					if (objNames[ni] == keyName) {
						if (ni < objChildren.length) {
							fieldExpected = objChildren[ni];
						}
						break;
					}
					ni = ni + 1;
				}
			}
			// Fallback: positional match for spread/computed keys
			if (fieldExpected == null && (keyName == "..." || keyName == "__computed__")
				&& fi < objChildren.length) {
				fieldExpected = objChildren[fi];
			}
			if (fieldExpected == null) {
				fieldExpected = engineNodeVirtualKeyType(objE, keyName);
			}
			// Engine (macro-body) view of Node.nodeType, write position: macros
			// stamp type-AST Nodes into emitted literals (`nodeType: ft`), so the
			// slot expects a Node VALUE — Ref<Node>, matching the read override in
			// checkMemberExpr — not the checker Type the class declares.
			if (fieldExpected != null && isEngineCheckMode()
					&& keyName == "nodeType" && containerName == "Node") {
				fieldExpected = (expectedType != null && typeNameOf(expectedType) == "Node")
					? expectedType
					: objE;
			}
			checkExpr(ctx, d.properties[fi], fieldExpected);
			if (fieldExpected != null) {
				d.properties[fi] = fitNode(ctx, d.properties[fi], fieldExpected, d.properties[fi].nodeType);
			}
			refuseHiddenFieldInLiteral(ctx, literalOwnerSym != null ? literalOwnerSym : objE.sym, keyName, d.properties[fi], node, d, fi);
			// Record property key as reference to struct field
			if (fi < d.keys.length && d.keyLocations != null && fi < d.keyLocations.length && fieldExpected != null) {
				const keyLoc = d.keyLocations[fi];
				if (keyName != "..." && keyName != "__computed__" && keyLoc.line > 0) {
					const fieldSym = makeSymbolState(keyName, SymbolKind.Property, fieldExpected, false, SymbolState.Shaped);
					inheritContainerInfo(fieldSym, literalOwnerSym != null ? literalOwnerSym : objE.sym);
					sgRecordSym(ctx, keyLoc.line, keyLoc.column, keyLoc.column + keyName.length, fieldSym, fieldExpected, SymbolKind.Property, keyName, containerName, false);
				}
			}
			fi = fi + 1;
		}
		judgeSpreadFields(ctx, d, objE);
		// Excess property + duplicate field check
		if (objNames != null) {
			let ki = 0;
			while (ki < d.keys.length) {
				const key = d.keys[ki];
				if (key != "..." && key != "__computed__") {
					let found = false;
					let ni = 0;
					while (ni < objNames.length) {
						if (objNames[ni] == key) { found = true; break; }
						ni = ni + 1;
					}
					if (!found && engineNodeHasVirtualKey(objE, key)) found = true;
					if (!found) {
						if (d.keyLocations != null && ki < d.keyLocations.length) {
							const kl = d.keyLocations[ki];
							addErrorRange(ctx, "'" + key + "' does not exist in type '" + (containerName != "" ? containerName : typeDisplayName(objE)) + "'", kl.line, kl.column, kl.column + key.length);
						} else {
							addError(ctx, "'" + key + "' does not exist in type '" + (containerName != "" ? containerName : typeDisplayName(objE)) + "'", node.location.line, node.location.column);
						}
					}
					// Check duplicate: same key appeared earlier
					let di = 0;
					while (di < ki) {
						if (d.keys[di] == key) {
							if (d.keyLocations != null && ki < d.keyLocations.length) {
								const kl = d.keyLocations[ki];
								addErrorRange(ctx, "field initialized twice: '" + key + "'", kl.line, kl.column, kl.column + key.length);
							} else {
								addError(ctx, "field initialized twice: '" + key + "'", node.location.line, node.location.column);
							}
							break;
						}
						di = di + 1;
					}
				}
				ki = ki + 1;
			}
		}
		if (objNames != null && !(isEngineCheckMode() && containerName == "Node")) {
			let hasDynamicKey = false;
			let fieldsUnknown = false;
			for (let ki = 0; ki < d.keys.length; ki += 1) {
				const k = d.keys[ki];
				if (k == "..." || k == "__computed__") hasDynamicKey = true;
				if (k == "__computed__" || (k == "..." && (ki >= d.properties.length || d.properties[ki].kind != NodeKind.SpreadExpr
					|| spreadFieldsOf((d.properties[ki].data as SpreadExprData).spreadArg.nodeType) == null))) fieldsUnknown = true;
			}
			if (!hasDynamicKey && d.keys.length == d.properties.length) {
				for (let oi = 0; oi < objNames.length && oi < objChildren.length; oi += 1) {
					if (d.keys.includes(objNames[oi])) continue;
					const init = literalFieldInitializer(ctx, literalClassType, objNames[oi], objChildren[oi], node.location);
					if (init == null) continue;
					d.keys.push(objNames[oi]);
					d.properties.push(init);
					if (d.keyLocations != null) d.keyLocations.push(makeLoc(0, 0));
				}
			}
			if (!fieldsUnknown) {
				let mi = 0;
				while (mi < objNames.length) {
					const wantT = mi < objChildren.length ? objChildren[mi] : null as unknown as Type;
					const want = objNames[mi];
					const hidden = hiddenPrivateField(ctx, literalOwnerSym != null ? literalOwnerSym : objE.sym, [want]) != "";
					if (wantT != null && (hidden || requiresInit(ctx, wantT))) {
						let present = false;
						for (const k of d.keys) { if (k == want) { present = true; break; } }
						if (!present && hasDynamicKey) present = givenAfter(d, -1, want);
						if (!present && hidden) {
							addError(ctx, `type '${containerName}' has a private field and can only be built by the module that declares it — obtain one from that module`, node.location.line, node.location.column);
						} else if (!present && hiddenHolder(ctx, wantT, 0) != null) {
							addError(ctx, `field '${want}' cannot be left out: ${noDefaultReason(ctx, wantT)} — obtain one from that module`, node.location.line, node.location.column);
						} else if (!present) {
							addError(ctx, `field '${want}' must be initialized: ${noDefaultReason(ctx, wantT)} — give it in the literal or an initializer in the class, or declare the field optional with '?'`, node.location.line, node.location.column);
						}
					}
					mi = mi + 1;
				}
			}
		}
		node.nodeType = node.nodeType; return;
	} else if (objExpected != null && objExpected.kind == TypeKind.Union
		&& isDiscriminatedUnion(objExpected)) {
		// Discriminated union construction validation
		const spreadDisc = spreadGivenLast(ctx, d, getDiscriminantName(objExpected));
		const constructed = checkDiscriminatedConstruction(ctx, node, d, objExpected, literalStampType(expectedType, objExpected), spreadDisc);
		node.nodeType = constructed; return;
	} else if (objExpected != null && objExpected.kind == TypeKind.Union) {
		// Non-discriminated union: resolve variant, propagate field types.
		// Reference parity: sem resolves fields then calls fitNode(field.typ, value)
		// once per field. One pass, known types.
		node.nodeType = objExpected;

		// Tier 2: string-literal discriminant narrowing.
		// When every variant is a struct with a shared field whose type is StringLiteral
		// (the TypeScript pattern: type Shape = {kind:"a",...} | {kind:"b",...}),
		// find the shared field, read the literal value from the object literal, and
		// pick the variant that way. This catches wrong-field-in-variant bugs that
		// pure name-based findUnionVariant misses.
		let varIdx = -1;
		const stringDiscName = findSharedStringDiscriminant(objExpected);
		const numberDiscName = stringDiscName == "" ? findSharedNumberDiscriminant(objExpected) : "";
		if (numberDiscName != "") varIdx = numberDiscriminatedVariant(ctx, node, d, objExpected, numberDiscName);
		const booleanDiscName = stringDiscName == "" && numberDiscName == "" ? findSharedBooleanDiscriminant(objExpected) : "";
		if (booleanDiscName != "") varIdx = booleanDiscriminatedVariant(d, objExpected, booleanDiscName);
		if (stringDiscName != "") {
			const spreadDisc = spreadGivenLast(ctx, d, stringDiscName);
			// Look for the discriminant field in the literal
			let litDiscIdx = -1;
			for (let ki = 0; ki < d.keys.length; ki += 1) {
				if (d.keys[ki] == stringDiscName) { litDiscIdx = ki; break; }
			}
			if (spreadDisc != null) {
				if (spreadDisc.kind == TypeKind.StringLiteral) varIdx = findVariantByStringDiscriminant(objExpected, stringDiscName, spreadDisc.typeName);
				if (varIdx < 0) {
					addError(ctx, `the spread gives '${stringDiscName}' as ${typeDisplayName(spreadDisc)}, which names no member of the union: give '${stringDiscName}' after the spread`,
						node.location.line, node.location.column);
				}
			} else if (litDiscIdx >= 0 && litDiscIdx < d.properties.length) {
				const discProp = d.properties[litDiscIdx];
				if (discProp.kind == NodeKind.StringLiteral) {
					const sd = discProp.data as StringLiteralData;
					varIdx = findVariantByStringDiscriminant(objExpected, stringDiscName, sd.value);
					if (varIdx < 0) {
						addError(ctx, `No variant of union has ${stringDiscName} = "${sd.value}"`,
							node.location.line, node.location.column);
					}
				}
			} else {
				addError(ctx, `Object literal missing discriminant field '${stringDiscName}' for union`,
					node.location.line, node.location.column);
			}
		}
		// Fallback: name-only matching (legacy path for non-string-discriminant unions)
		if (varIdx < 0 && stringDiscName == "") {
			const fieldNames: string[] = [];
			literalFields(ctx, d, fieldNames, null);
			varIdx = findUnionVariant(objExpected, fieldNames, []);
			// Ambiguous? (e.g. { value: X } matches both NumberLiteral and StringLiteral)
			// Check property CLONES without expectedType to get actual types — purely
			// for variant selection. Original properties stay unchecked so the
			// contextual second pass (line ~795) types them cleanly with the
			// variant's field expected type. Same `cloneNodeForCheck` pattern as
			// `cloneDefaultNode` (line ~1356): exploratory check on a clone leaves
			// the live AST untouched, avoiding double-insert of HiddenDeref /
			// coercion nodes that `checkExpr` is not idempotent against.
			if (varIdx >= 0 && isAmbiguousVariant(objExpected, varIdx, fieldNames)) {
				const probedNames: string[] = [];
				const probedTypes: Type[] = [];
				literalFields(ctx, d, probedNames, probedTypes);
				const refined = findUnionVariant(objExpected, probedNames, probedTypes);
				if (refined >= 0) varIdx = refined;
			}
			if (varIdx < 0 && numberDiscName == "") varIdx = soleMapMember(objExpected);
			if (varIdx < 0 && numberDiscName == "") {
				const built = memberBuiltFromSpread(d, objExpected, fieldNames);
				if (built >= 0) varIdx = built;
				else if (refuseLiteralNoMemberHolds(ctx, node, d, objExpected, fieldNames)) return;
			}
		}
		// Single pass: check properties WITH variant field types as expectedType
		// (reference: fitNode(field.typ, value) — proper literal coercion).
		// Under Tier 2 string-discriminant mode, also report fields missing from the
		// chosen variant as errors (caller asked for a specific variant, extra fields
		// are wrong).
		if (varIdx >= 0 && varIdx < objExpected.typeChildren.length && hasGenericParams(objExpected.typeChildren[varIdx])) varIdx = -1;
		const variant = (varIdx >= 0 && objExpected.typeChildren != null
			&& varIdx < objExpected.typeChildren.length)
			? objExpected.typeChildren[varIdx]
			: null;
		if (variant != null && (variant.kind == TypeKind.Ref || isIndexableMapType(variant))) {
			rearmLiteralForRecheck(node, variant);
			checkExpr(ctx, node, variant);
			return;
		}
		for (let fi = 0; fi < d.properties.length; fi += 1) {
			const key = fi < d.keys.length ? d.keys[fi] : "";
			const fieldExpected = (variant != null && key != "")
				? findFieldInVariant(variant, key)
				: null;
			checkExpr(ctx, d.properties[fi], fieldExpected);
			const litDiscName = stringDiscName != "" ? stringDiscName : numberDiscName;
			if (litDiscName != "" && variant != null && key != "" && key != litDiscName && fieldExpected == null) {
				// Resolved to a specific variant via a literal discriminant, but this field
				// doesn't belong to it — report.
				addError(ctx, `Field '${key}' does not exist on the ${litDiscName}-matched variant`,
					node.location.line, node.location.column);
			}
		}
		// +1 offset so 0 means "not set" (variant 0 becomes 1).
		if (varIdx >= 0) {
			node.variantSlot = varIdx + 1;
		}
		node.nodeType = objExpected; return;
	} else {
		// No expected type — synthesize anonymous struct from literal fields
		const fieldNames: string[] = [];
		const fieldTypes: Unowned<Type>[] = [];
		const optionalNames: string[] = [];
		let pi = 0;
		let spreadSeen = false;
		const inConstContext = ctx.constContext.has(node);
		const formal = objExpected != null && objExpected.kind == TypeKind.Struct && hasGenericParams(objExpected) ? objExpected : null;
		while (pi < d.properties.length) {
			const value = d.properties[pi];
			if (inConstContext && value.kind == NodeKind.ObjectLiteral) ctx.constContext.add(value);
			checkExpr(ctx, value, inConstContext ? constLiteralType(value) : formal != null && pi < d.keys.length ? genericFieldContext(formal, d.keys[pi]) : null);
			if (pi < d.keys.length) refuseGenericRoutineBinding(ctx, value, `field '${d.keys[pi]}'`);
			if (inConstContext && value.kind == NodeKind.ArrayLiteral) refuseConstArray(ctx, value);
			const readFt = d.properties[pi].nodeType;
			const rawFt = readFt != null ? storedTypeOfNullRead(d.properties[pi], readFt, readFt) : readFt;
			const ft = rawFt != null ? closureStorageType(rawFt) : rawFt;
			if (ft != rawFt) d.properties[pi] = fitNode(ctx, d.properties[pi], ft, rawFt);
			const spreadFields = pi < d.keys.length && d.keys[pi] == "..." && d.properties[pi].kind == NodeKind.SpreadExpr
				? spreadFieldsOf((d.properties[pi].data as SpreadExprData).spreadArg.nodeType) : null;
			if (spreadFields != null) {
				spreadSeen = true;
				for (let fi = 0; fi < spreadFields.typeNames.length; fi += 1) {
					const fname = spreadFields.typeNames[fi];
					if (fi >= spreadFields.typeChildren.length) continue;
					const at = fieldNames.indexOf(fname);
					const optional = spreadFields.optionalFields != null && spreadFields.optionalFields.indexOf(fname) >= 0;
					if (at >= 0 && optional) fieldTypes[at] = keptOrSpread(fieldTypes[at], spreadFields.typeChildren[fi]);
					else if (at >= 0) {
						fieldTypes[at] = spreadFields.typeChildren[fi];
						if (optionalNames.indexOf(fname) >= 0) optionalNames.splice(optionalNames.indexOf(fname), 1);
					} else {
						fieldNames.push(fname);
						fieldTypes.push(spreadFields.typeChildren[fi]);
						if (optional) optionalNames.push(fname);
					}
				}
				pi = pi + 1;
				continue;
			}
			const at = spreadSeen && pi < d.keys.length ? fieldNames.indexOf(d.keys[pi]) : -1;
			if (at >= 0 && d.keys[pi] != "..." && d.keys[pi] != "__computed__") {
				fieldTypes[at] = ft!;
				if (optionalNames.indexOf(d.keys[pi]) >= 0) optionalNames.splice(optionalNames.indexOf(d.keys[pi]), 1);
				pi = pi + 1;
				continue;
			}
			if (pi < d.keys.length) { fieldNames.push(d.keys[pi]); }
			fieldTypes.push(ft!);
			pi = pi + 1;
		}
		judgeSpreadFields(ctx, d, null);
		for (let fi = 0; fi < fieldNames.length && fi < fieldTypes.length; fi += 1) {
			refuseViewField(ctx, fieldNames[fi], "object literal", fieldTypes[fi], node.location.line, node.location.column);
		}
		const anonName = anonStructName(fieldNames, fieldTypes);
		const built = spelled(createStruct(anonName, fieldNames, fieldTypes, false));
		if (optionalNames.length > 0) built.optionalFields = optionalNames;
		node.nodeType = inConstContext ? createReadonlyView(createRef(built)) : createRef(built); return;
	}
}

// A direct `null as T` needs a T that admits null. Through `unknown` the cast only
// reinterprets a pointer, so it stays open for the kinds whose slot is one.
function nullCastAllowed(target: Type, throughUnknown: boolean): boolean {
	const refusal = unknownRefusal(target);
	const bare = skipModifier(target) ?? target;
	if (throughUnknown) {
		return (refusal != UnknownRefusal.Value && !isArrayShaped(bare) && !isStdCollection(bare)) || isFunctionKind(target);
	}
	return refusal != UnknownRefusal.Value && refusal != UnknownRefusal.Builtin && bare.kind != TypeKind.Ref;
}

// The member a written object names by its number-literal discriminant (`{ kind: 1, ... }`), as a string one names it.
function numberDiscriminatedVariant(ctx: CheckerContext, node: Node, d: ObjectLiteralData, union: Type, disc: string): int32 {
	const spreadDisc = spreadGivenLast(ctx, d, disc);
	const at = d.keys.indexOf(disc);
	const written = spreadDisc != null ? spreadDisc : at >= 0 && at < d.properties.length ? constLiteralType(d.properties[at]) : null;
	if (written == null) {
		if (at < 0) addError(ctx, `Object literal missing discriminant field '${disc}' for union`, node.location.line, node.location.column);
		return -1;
	}
	const vi = written.kind == TypeKind.NumberLiteral ? findVariantByNumberDiscriminant(union, disc, parseNumberLiteral(written.typeName)) : -1;
	if (vi < 0) addError(ctx, `No variant of union has ${disc} = ${typeDisplayName(written)}`, node.location.line, node.location.column);
	return vi;
}

// The member a literal's `true` or `false` names, as TS narrows an object literal by its discriminant; -1 leaves
// the choice to the fields it gives.
function booleanDiscriminatedVariant(d: ObjectLiteralData, union: Type, disc: string): int32 {
	const at = d.keys.indexOf(disc);
	const written = at >= 0 && at < d.properties.length ? constLiteralType(d.properties[at]) : null;
	return written != null && written.kind == TypeKind.BooleanLiteral ? findVariantByBooleanDiscriminant(union, disc, booleanLiteralValue(written)) : -1;
}

function constLiteralType(node: Node): Type | null {
	if (node.kind == NodeKind.StringLiteral) return createStringLiteral((node.data as StringLiteralData).value);
	if (node.kind == NodeKind.BooleanLiteral) return createBooleanLiteral((node.data as BooleanLiteralData).boolValue);
	if (node.kind == NodeKind.NumberLiteral) return constNumberType(node, false);
	if (node.kind != NodeKind.UnaryExpr) return null;
	const u = node.data as UnaryExprData;
	if ((u.unaryOp != "-" && u.unaryOp != "+") || u.operand.kind != NodeKind.NumberLiteral) return null;
	return constNumberType(u.operand, u.unaryOp == "-");
}

function refuseConstArray(ctx: CheckerContext, node: Node): void {
	addError(ctx, "'as const' on an array literal is not supported: it would need a readonly tuple type", node.location.line, node.location.column);
}

function constNumberType(node: Node, negated: boolean): Type | null {
	const name = numberLiteralName(node, negated);
	return name == "" ? null : numberLiteralTypeOf(name);
}

function checkConstAssertion(ctx: CheckerContext, node: Node, d: TypeAssertionData, expectedType: Type | null): void {
	const operand = d.asExpr;
	const literal = constLiteralType(operand);
	const frozen = operand.kind == NodeKind.ObjectLiteral ? frozenObjectAgainst(ctx, operand, expectedType) : null;
	if (frozen == null) {
		if (operand.kind == NodeKind.ObjectLiteral) ctx.constContext.add(operand);
		checkExpr(ctx, operand, literal);
	}
	if (operand.kind == NodeKind.ArrayLiteral) {
		refuseConstArray(ctx, operand);
	} else if (literal == null && operand.kind != NodeKind.ObjectLiteral && enumMemberLiteralOf(operand) == null) {
		addError(ctx, "a 'const' assertion can only be applied to references to enum members, or string, number, boolean or object literals", operand.location.line, operand.location.column);
	}
	const member = enumMemberLiteralOf(operand);
	node.kind = operand.kind;
	node.data = operand.data;
	node.flags = operand.flags.incl(NodeFlag.Sem);
	node.typeExpr = null as unknown as Node;
	node.resolvedSym = operand.resolvedSym;
	node.variantSlot = operand.variantSlot;
	node.typeArg = operand.typeArg;
	node.flowNode = operand.flowNode;
	node.nodeType = member != null ? member : literal != null ? literal : frozen != null ? frozen : operand.nodeType;
}

function frozenObjectAgainst(ctx: CheckerContext, operand: Node, expectedType: Type | null): Type | null {
	const target = structuralObjectContext(expectedType);
	if (target == null) return null;
	const mark = ctx.errors.length;
	checkExpr(ctx, operand, target);
	const shape = reportedErrorSince(ctx, mark) ? null : ownLiteralShape(operand, true);
	if (shape != null) {
		clearCheckerState(operand);
		checkExpr(ctx, operand, shape);
	}
	return operand.nodeType != null ? createReadonlyView(operand.nodeType) : null;
}

function structuralObjectContext(expectedType: Type | null): Type | null {
	const t = skipModifier(expectedType);
	if (t == null) return null;
	const bare = instantiatedUnionBehind(unwrapRefNullUnion(t) ?? t);
	const members = bare.kind == TypeKind.Union ? bare.typeChildren : [bare];
	for (const m of members) {
		if (objectTypeBody(m) == null) return null;
	}
	return t;
}

function objectTypeBody(t: Type | null): Type | null {
	if (t == null || t.kind != TypeKind.Ref || isAtomicRef(t) || t.typeReturn == null || classBodyOf(t) != null) return null;
	const pointee = t.typeReturn;
	const body = pointee.kind == TypeKind.GenericInstance && !isValueStructDecl(pointee.typeExtra != null ? unwrapRefBase(pointee.typeExtra) : null) ? pointee.typeReturn : pointee;
	return body != null && body.kind == TypeKind.Struct ? body : null;
}

// The node takes every field of its operand, so the operand's own node never outlives the check.
function becomeOperand(node: Node, operand: Node): void {
	node.kind = operand.kind;
	node.location = operand.location;
	node.nodeType = operand.nodeType;
	node.resolvedSym = operand.resolvedSym;
	node.flags = operand.flags;
	node.variantSlot = operand.variantSlot;
	node.typeExpr = operand.typeExpr;
	node.typeExprs = operand.typeExprs;
	node.genericDefaults = operand.genericDefaults;
	node.baseExprs = operand.baseExprs;
	node.paramLocations = operand.paramLocations;
	node.paramSyms = operand.paramSyms;
	node.typeArg = operand.typeArg;
	node.flowNode = operand.flowNode;
	node.nodeTypeAst = operand.nodeTypeAst;
	node.inlineFrame = operand.inlineFrame;
	node.data = operand.data;
}

function ownLiteralShape(node: Node, everyLiteral: boolean): Type | null {
	if (node.kind != NodeKind.ObjectLiteral) return null;
	const shape = objectTypeBody(node.nodeType);
	if (shape == null) return null;
	const d = node.data as ObjectLiteralData;
	if (hasSpreadOrComputedKey(d.keys)) return null;
	const types = shape.typeChildren.slice();
	const held: (Unowned<Type> | null)[] = [];
	const recordsHeld = !hasGenericParams(shape);
	let narrowsField = false;
	let holdsAny = false;
	let holdsNew = false;
	for (let i = 0; i < shape.typeNames.length && i < types.length; i += 1) {
		held.push(null);
		const at = d.keys.indexOf(shape.typeNames[i]);
		if (at < 0 || d.properties[at] == null) continue;
		const value = d.properties[at];
		const nested = ownLiteralShape(value, everyLiteral);
		const literal = everyLiteral ? constLiteralType(value) : null;
		const own = nested ?? literal ?? literalOfUnionContext(value, types[i]) ?? value.nodeType;
		if (own != null && !sameType(own, types[i]) && !fieldReprMismatch(own, types[i]) && (nested != null || isLiteralKind(own))) {
			types[i] = own;
			narrowsField = true;
			continue;
		}
		const member = recordsHeld ? memberFittedAs(value, types[i]) : null;
		if (member == null) continue;
		held[i] = member;
		holdsAny = true;
		const known = heldAt(shape, i as int32);
		if (known == null || !sameType(known, member)) holdsNew = true;
	}
	if (!narrowsField && !holdsNew) return null;
	const objectType = createStruct("", shape.typeNames.slice(), types, true);
	if (shape.optionalFields != null) objectType.optionalFields = shape.optionalFields;
	if (holdsAny) objectType.heldFields = held;
	return isReadonlyView(node.nodeType) ? createReadonlyView(createRef(objectType)) : createRef(objectType);
}

function destructuredElementType(value: Node, index: int32): Type | null {
	if (value.kind == NodeKind.ArrayLiteral) {
		const elements = (value.data as ArrayLiteralData).elements;
		if (index >= elements.length || elements[index].kind == NodeKind.SpreadExpr) return null;
		let given = elements[index];
		while (given.kind == NodeKind.HiddenSubConv || given.kind == NodeKind.HiddenStdConv) given = (given.data as HiddenStdConvData).convExpr;
		return given.nodeType;
	}
	const shape = value.nodeType == null ? null : unwrapRef(value.nodeType);
	if (shape == null) return null;
	if (shape.kind == TypeKind.Tuple) return index < shape.typeChildren.length ? shape.typeChildren[index] : null;
	return shape.kind == TypeKind.Array ? shape.typeReturn : null;
}

function checkIteratedTargets(ctx: CheckerContext, pattern: Node, source: Type): void {
	const yielded = destrIteratedElemType(source);
	if (yielded == null || isUnresolvedType(yielded)) {
		addError(ctx, "a destructuring assignment from an iterator needs the iterator's element type", pattern.location.line, pattern.location.column);
		return;
	}
	const targets = (pattern.data as ArrayLiteralData).elements;
	for (let i = 0; i < targets.length; i += 1) {
		const target = targets[i];
		if (target.kind == NodeKind.SpreadExpr) {
			const restTarget = (target.data as SpreadExprData).spreadArg;
			const restType = destrRestElemType(source);
			if (restTarget.nodeType == null || restType == null || !sameType(restTarget.nodeType, restType)) {
				addError(ctx, "the rest target of a destructuring assignment from an iterator must be '" + typeDisplayName(restType) + "'", target.location.line, target.location.column);
			}
			continue;
		}
		if (target.kind == NodeKind.ObjectLiteral) {
			addError(ctx, "an object pattern nested in a destructuring assignment from an iterator is not supported; destructure into a declaration", target.location.line, target.location.column);
			continue;
		}
		if (target.kind == NodeKind.ArrayLiteral) {
			checkNestedTargets(ctx, target, yielded);
			continue;
		}
		if (target.nodeType == null || !sameType(target.nodeType, yielded)) {
			addError(ctx, "Type '" + typeDisplayName(yielded) + "' is not assignable to type '" + typeDisplayName(target.nodeType) + "'", target.location.line, target.location.column);
		}
	}
}

function checkNestedTargets(ctx: CheckerContext, pattern: Node, source: Type): void {
	if (destrIterates(source)) {
		checkIteratedTargets(ctx, pattern, source);
		return;
	}
	const targets = (pattern.data as ArrayLiteralData).elements;
	for (let i = 0; i < targets.length; i += 1) {
		const target = targets[i];
		const rest = target.kind == NodeKind.SpreadExpr;
		const slot = rest ? (target.data as SpreadExprData).spreadArg : target;
		const given = rest ? destrRestElemType(source) : destrPositionalElemType(source, i as int32);
		if (given == null) {
			addError(ctx, "'" + typeDisplayName(source) + "' has no element " + i.toString() + " to assign from", target.location.line, target.location.column);
			continue;
		}
		if (slot.kind == NodeKind.ArrayLiteral && !rest) {
			checkNestedTargets(ctx, slot, given);
			continue;
		}
		if (slot.kind == NodeKind.ObjectLiteral || slot.nodeType == null || !sameType(slot.nodeType, given)) {
			addError(ctx, "Type '" + typeDisplayName(given) + "' is not assignable to type '" + typeDisplayName(slot.nodeType) + "'", target.location.line, target.location.column);
		}
	}
}

function refuseHeldDestructuring(ctx: CheckerContext, pattern: Node, value: Node): void {
	const targets = (pattern.data as ArrayLiteralData).elements;
	for (let i = 0; i < targets.length; i += 1) {
		const target = targets[i];
		if (target.kind == NodeKind.SpreadExpr) return;
		const held = heldOfPlace(target);
		if (held == null) continue;
		const given = destructuredElementType(value, i as int32);
		if (given == null) {
			addError(ctx, "a destructuring store into a field holding one member needs an array or tuple value to check it against '" + typeDisplayName(held) + "'", target.location.line, target.location.column);
		} else if (!isAssignable(given, held)) {
			addError(ctx, "Type '" + typeDisplayName(given) + "' is not assignable to type '" + typeDisplayName(held) + "'", target.location.line, target.location.column);
		}
	}
}

function memberFittedAs(fitted: Node, stored: Type): Type | null {
	const carrier = peelTransparentInstance(stored);
	if (isMaybeType(carrier)) {
		const payload = carrier.typeReturn;
		const given = maybeWrappedValue(fitted);
		if (payload == null || given == null) return null;
		const behind = instantiatedUnionBehind(payload);
		return isSlotUnion(behind) ? memberFittedAs(given, payload) : heldMember(given.nodeType, payload);
	}
	const pointerMember = carrier.kind == TypeKind.Union ? unwrapRefNullUnion(carrier) : null;
	if (pointerMember != null) return heldMember(fitted.nodeType, pointerMember);
	const behind = instantiatedUnionBehind(carrier);
	if (!isSlotUnion(behind) || fitted.kind != NodeKind.HiddenSubConv || fitted.variantSlot < 1) return null;
	const slot = fitted.variantSlot - 1;
	const operand = (fitted.data as HiddenStdConvData).convExpr;
	if (slot >= behind.typeChildren.length || operand == null || operand.nodeType == null) return null;
	return heldMember(operand.nodeType, behind.typeChildren[slot]);
}

function heldMember(valueType: Type | null, member: Type | null): Type | null {
	if (valueType == null || member == null) return null;
	const own = peelTransparentInstance(valueType);
	if (own.kind == TypeKind.Null || own.kind == TypeKind.Union || own.kind == TypeKind.Error || isUnresolvedType(own)) return null;
	if (isMaybeType(own) || hasGenericParams(member) || hasGenericParams(own)) return null;
	return member;
}

function maybeWrappedValue(fitted: Node): Node | null {
	if (fitted.kind != NodeKind.HiddenStdConv || !isMaybeType(fitted.nodeType)) return null;
	const operand = (fitted.data as HiddenStdConvData).convExpr;
	return operand != null && operand.nodeType != null && !isMaybeType(operand.nodeType) ? operand : null;
}

// `boolean` is `true | false` and an enum is the union of its members, so a literal of either
// keeps its own type there as it does under any literal context.
function literalOfUnionContext(value: Node, context: Type): Type | null {
	if (context.kind == TypeKind.Boolean && value.kind == NodeKind.BooleanLiteral) return createBooleanLiteral((value.data as BooleanLiteralData).boolValue);
	if (context.kind == TypeKind.Enum) return enumMemberLiteralOf(value);
	return null;
}

function hasSpreadOrComputedKey(keys: readonly string[]): boolean {
	return keys.includes("...") || keys.includes("__computed__");
}

function ownKeysOfStringMap(ctx: CheckerContext, written: Type, operand: Node, expectedType: Type | null): Type | null {
	const constOperand = operand.kind == NodeKind.TypeAssertion && (operand.data as TypeAssertionData).asType == "const";
	const literal = constOperand ? (operand.data as TypeAssertionData).asExpr : operand;
	if (literal.kind != NodeKind.ObjectLiteral) return null;
	const keys = (literal.data as ObjectLiteralData).keys;
	if (keys.length == 0 || hasSpreadOrComputedKey(keys)) return null;
	for (let i = 0; i < keys.length; i += 1) {
		if (keys.indexOf(keys[i]) != i) return null;
	}
	const map = unwrapRefBase(written);
	if (map == null || map.kind != TypeKind.GenericInstance || declaringSymOf(map) != stdSymbol(ctx, "Map") || map.typeChildren.length != 2 || map.typeChildren[0].kind != TypeKind.String) return null;
	const types: Unowned<Type>[] = [];
	for (const k of keys) types.push(map.typeChildren[1]);
	const own = createRef(createStruct("", keys.slice(), types, true));
	if (expectedType != null && !isAssignable(own, expectedType) && isAssignable(written, expectedType)) return null;
	return own;
}

function unwrapLiteralContext(context: Type | null): Type | null {
	let t = skipModifier(context);
	if (t == null) return null;
	const pointee = t.kind == TypeKind.Union ? unwrapRefNullUnion(t) : null;
	if (pointee != null) t = pointee;
	if (isMaybeType(t) && t.typeReturn != null) t = t.typeReturn;
	return t;
}

function literalMember(literal: Node, context: Type | null): Type | null {
	const t = unwrapLiteralContext(context);
	if (t == null) return null;
	const body = peelToStructOrUnion(t);
	if (body == null || body.kind != TypeKind.Union) return t;
	if (literal.variantSlot >= 1 && literal.variantSlot <= body.typeChildren.length) return body.typeChildren[literal.variantSlot - 1];
	return unwrapLiteralContext(literal.nodeType);
}

function elementContext(context: Type | null, index: int32): Type | null {
	let t = unwrapLiteralContext(context);
	while (t != null && t.kind == TypeKind.Ref && t.typeReturn != null) t = t.typeReturn;
	if (t == null) return null;
	if (t.kind == TypeKind.Array || t.kind == TypeKind.SizedArray) return t.typeReturn;
	return t.kind == TypeKind.Tuple && index < t.typeChildren.length ? t.typeChildren[index] : null;
}

function refuseOmittedMembers(ctx: CheckerContext, expr: Node, context: Type | null): void {
	let literal = expr;
	while (literal.kind == NodeKind.HiddenSubConv || literal.kind == NodeKind.HiddenStdConv) literal = (literal.data as HiddenStdConvData).convExpr;
	if (literal.kind == NodeKind.ConditionalExpr) {
		const branches = literal.data as ConditionalExprData;
		refuseOmittedMembers(ctx, branches.ternaryConsequent, context);
		refuseOmittedMembers(ctx, branches.ternaryAlternate, context);
		return;
	}
	if (literal.kind == NodeKind.ArrayLiteral) {
		const elements = (literal.data as ArrayLiteralData).elements;
		for (let i = 0; i < elements.length; i += 1) {
			if (elements[i].kind != NodeKind.SpreadExpr) refuseOmittedMembers(ctx, elements[i], elementContext(context, i as int32));
		}
		return;
	}
	if (literal.kind != NodeKind.ObjectLiteral) return;
	const d = literal.data as ObjectLiteralData;
	const member = hasSpreadOrComputedKey(d.keys) ? null : literalMember(literal, context);
	const shape = member == null ? null : peelToStructOrUnion(member);
	if (shape != null && shape.kind == TypeKind.Struct && shape.typeNames != null) {
		const missing = shape.typeNames.filter((name) => !d.keys.includes(name) && (shape.optionalFields == null || !shape.optionalFields.includes(name)));
		if (missing.length > 0) {
			const givenTypes: Unowned<Type>[] = [];
			for (const value of d.properties) givenTypes.push(value.nodeType ?? inferredType());
			const given = typeDisplayName(createRef(createStruct("", d.keys.slice(), givenTypes, true)));
			const required = typeDisplayName(member);
			const take = ", or annotate the literal to take the default";
			if (missing.length == 1) {
				addError(ctx, "Property '" + missing[0] + "' is missing in type '" + given + "' but required in type '" + required + "' — write it" + take, literal.location.line, literal.location.column);
			} else {
				const shown = missing.length > 5 ? missing.slice(0, 4).join(", ") + " and " + (missing.length - 4) + " more" : missing.join(", ");
				addError(ctx, "Type '" + given + "' is missing the following properties from type '" + required + "': " + shown + " — write them" + take, literal.location.line, literal.location.column);
			}
		}
	}
	if (hasSpreadOrComputedKey(d.keys)) return;
	for (let i = 0; i < d.properties.length; i += 1) {
		const at = shape != null && shape.kind == TypeKind.Struct && shape.typeNames != null ? shape.typeNames.indexOf(d.keys[i]) : -1;
		refuseOmittedMembers(ctx, d.properties[i], at >= 0 && at < shape!.typeChildren.length ? shape!.typeChildren[at] : null);
	}
}

// The relation is into Readonly<T>: satisfies makes no alias of e, so nothing writes e through T.
function checkSatisfiesExpr(ctx: CheckerContext, node: Node, expectedType: Type | null): void {
	const d = node.data as SatisfiesExprData;
	const typeLoc = node.typeExpr != null ? node.typeExpr.location : node.location;
	const written = annotatedType(d.satisfiesType, node.typeExpr, ctx, typeLoc.line, typeLoc.column);
	const target = ownKeysOfStringMap(ctx, written, d.satisfiesExpr, expectedType) ?? written;
	resolveTypeExpr(node.typeExpr, ctx);
	becomeOperand(node, d.satisfiesExpr);
	const resolved = !isUnresolvedType(target) && target.kind != TypeKind.Error;
	const operandMark = ctx.errors.length;
	checkExpr(ctx, node, resolved ? target : null);
	if (resolved && !reportedErrorSince(ctx, operandMark)) refuseOmittedMembers(ctx, node, target);
	let literalShape = resolved && !reportedErrorSince(ctx, operandMark) ? ownLiteralShape(node, false) : null;
	if (literalShape != null && expectedType != null && !isAssignable(literalShape, expectedType) && isAssignable(target, expectedType)) literalShape = null;
	if (literalShape != null) {
		clearCheckerState(node);
		checkExpr(ctx, node, literalShape);
	}
	const own = node.nodeType;
	const ownTarget = own != null && isMaybeType(target) && target.typeReturn != null && !isMaybeType(own) && own.kind != TypeKind.Null ? target.typeReturn : target;
	if (resolved && literalShape == null && !reportedErrorSince(ctx, operandMark) && own != null && !isUnresolvedType(own) && own.kind != TypeKind.Error && !isAssignable(own, createReadonlyView(ownTarget))) {
		const bothFunctions = own.kind == TypeKind.Function && target.kind == TypeKind.Function;
		addError(ctx, "Type '" + (bothFunctions ? signatureText(own) : typeDisplayName(own)) + "' does not satisfy the expected type '" + (bothFunctions ? signatureText(target) : typeDisplayName(target)) + "'" + (isReinterpretUnsafe(own, ownTarget) ? LAYOUT_DIFFERS_REASON : explainStructuralPrefix(own, createReadonlyView(ownTarget))), node.location.line, node.location.column);
	}
}

function checkTypeAssertion(ctx: CheckerContext, node: Node, expectedType: Type | null): void {
	let d = node.data as TypeAssertionData;
	// Non-null assertion `expr!` (sentinel asType "!"): strip the nullable
	// from the operand type; nullableLower rule 1c reads `.value` at codegen.
	if (d.asType == "!") {
		checkExpr(ctx, d.asExpr, null);
		const st0 = d.asExpr.nodeType;
		const seen = st0 != null ? peelTransparentInstance(st0) : null;
		if (seen != null && isMaybeType(seen) && seen.typeReturn != null) {
			node.nodeType = seen.typeReturn;
		} else if (seen != null && seen.kind == TypeKind.Union && unwrapRefNullUnion(seen) != null) {
			node.nodeType = unwrapRefNullUnion(seen);
		} else {
			node.nodeType = st0 != null ? st0 : inferredType();
		}
		if (isReadonlyView(st0) && node.nodeType != null) node.nodeType = propagateReadonlyView(node.nodeType);
		node.flags = node.flags.incl(NodeFlag.Sem);
		return;
	}
	if (d.asType == "const") { checkConstAssertion(ctx, node, d, expectedType); return; }
	const asLoc = node.typeExpr != null ? node.typeExpr.location : node.location;
			const targetType = (d.asType != "") ? annotatedType(d.asType, node.typeExpr, ctx, asLoc.line, asLoc.column) : inferredType();
	// TS parity: `expr as T` propagates T as contextual type to expr.
	// Critical for object literals: `{ a: 1 } as Foo` must construct a Foo
	// (not an anonymous struct that codegen then can't cast to Foo).
	// `as unknown` is a type-system escape hatch — don't use it as context.
	const asFnBody = distinctCallTarget(targetType);
	const convTarget = distinctNumericBase(targetType) ?? targetType;
	const innerExpected = (!isUnresolvedType(targetType)) ? (asFnBody != null ? asFnBody : (brandArrayBase(convTarget) ?? convTarget)) : null;
	const operandMark = ctx.errors.length;
	const prevConversion = ctx.conversionOperand;
	const prevConversionTarget = ctx.conversionTarget;
	ctx.conversionOperand = isNumeric(convTarget) && convTarget.kind != TypeKind.Char ? d.asExpr : null as unknown as Node;
	ctx.conversionTarget = targetType;
	checkExpr(ctx, d.asExpr, innerExpected);
	ctx.conversionOperand = prevConversion;
	ctx.conversionTarget = prevConversionTarget;
	reportConstCast(ctx, d.asExpr, convTarget, targetType);
	let srcType = d.asExpr.nodeType;
	const operandType = srcType;
	const operandNode = d.asExpr;
	let viaConverter = false;
	// Record type annotation position for LSP
	resolveTypeExpr(node.typeExpr, ctx);
	if (srcType != null && srcType.kind == TypeKind.Function && targetType.kind == TypeKind.Function) {
		const smuggled = smuggledIntoUnknown(srcType, targetType);
		if (smuggled != null) {
			addError(ctx, "cannot cast " + typeDisplayName(srcType) + " to " + typeDisplayName(targetType) + " — it would carry " + typeDisplayName(smuggled) + " through an unknown slot, and unknown holds objects", asLoc.line, asLoc.column);
		}
	}
	if (srcType != null && !isUnresolvedType(targetType)) srcType = releaseOwnedRead(d.asExpr, targetType, srcType);
	if (srcType != null && jsKeptCastRefused(ctx, srcType, targetType)) {
		addError(ctx, "cannot cast " + typeDisplayName(srcType) + " to " + typeDisplayName(targetType) + ": a JsFunction is made only by JsFunction.from(…) of a function, and handed only to a JS function", asLoc.line, asLoc.column);
		node.nodeType = targetType;
		return;
	}
	const targetHeld = targetType.kind == TypeKind.Union ? unwrapRefNullUnion(targetType) : targetType;
	if (isUnknownType(targetHeld) && srcType != null) {
		const refusal = unknownRefusal(srcType);
		if (refusal != UnknownRefusal.None) {
			const onward = expectedType != null && !isUnresolvedType(expectedType) && !isUnknownType(expectedType) ? expectedType : null;
			if (onward != null) {
				addError(ctx, "cannot reinterpret " + typeDisplayName(srcType) + " as " + typeDisplayName(onward) + " through unknown — unknown holds objects; convert with `as " + typeDisplayName(onward) + "` or build the " + typeDisplayName(onward) + " value", asLoc.line, asLoc.column);
			} else {
				addError(ctx, unknownRefusalText(srcType, refusal), asLoc.line, asLoc.column);
			}
		}
	}
	const nullableMember = targetType.kind == TypeKind.Union ? unwrapRefNullUnion(targetType) : null;
	const projectedMember = nullableMember != null ? nullableMember : targetType;
	const sliceMember = srcType != null && isSlotUnion(srcType) && !isUnresolvedType(targetType) ? unionSliceMember(srcType, projectedMember) : null;
	if (srcType != null && sliceMember != null && (targetType.kind != TypeKind.Union || isLiteralSet(targetType) || nullableMember != null)) {
		const projected = checkedProjection(d.asExpr, srcType, sliceMember);
		const viaClass = sliceMember != projectedMember;
		const slice = viaClass ? createNodeAt(NodeKind.TypeAssertion, { asExpr: d.asExpr, asType: typeDisplayName(sliceMember) } as TypeAssertionData, d.asExpr.location) : node;
		const sliceAs = (slice.data as TypeAssertionData).asType;
		if (projected.kind == NodeKind.TypeAssertion) {
			slice.data = { asExpr: (projected.data as TypeAssertionData).asExpr, asType: sliceAs };
			if (projected.flags.has(NodeFlag.ObjCheck)) slice.flags = slice.flags.incl(NodeFlag.ObjCheck);
		} else {
			slice.data = { asExpr: projected, asType: sliceAs };
		}
		slice.flags = slice.flags.incl(NodeFlag.ConvCheck);
		if (viaClass) {
			slice.nodeType = sliceMember;
			slice.flags = slice.flags.incl(NodeFlag.Sem);
			stampCheckedInstance(ctx, slice, sliceMember);
			node.data = { asExpr: slice, asType: d.asType };
		} else {
			stampCheckedInstance(ctx, node, targetType);
		}
		node.nodeType = isReadonlyView(srcType) ? propagateReadonlyView(targetType) : targetType;
		return;
	}
	if (srcType != null && !reportedErrorSince(ctx, operandMark) && convertAsBetweenUnions(ctx, node, srcType, targetType, asLoc)) return;
	if (srcType != null && !castHolds(srcType, targetType)) {
		const asCall = convertsWithoutRoutine(srcType, targetType) ? null : tryApplyConverter(ctx, d.asExpr, srcType, targetType);
		if (asCall != null) {
			viaConverter = true;
			node.data = { asExpr: asCall, asType: d.asType };
			d = node.data as TypeAssertionData;
			srcType = asCall.nodeType;
		} else if (valueOfInPlace(ctx, d.asExpr, ReadNeed.Slot, targetType)) {
			srcType = d.asExpr.nodeType;
			if (srcType != null && !reportedErrorSince(ctx, operandMark) && !castHolds(srcType, targetType)) {
				addError(ctx, "cannot convert " + typeDisplayName(operandType!) + " to " + typeDisplayName(targetType) + " — neither type overlaps the other, and its valueOf gives "
					+ typeDisplayName(srcType) + ", which does not convert to " + typeDisplayName(targetType) + " either", asLoc.line, asLoc.column);
				node.nodeType = targetType;
				return;
			}
		} else if (!reportedErrorSince(ctx, operandMark)) {
			const reason = disjointCastReason(srcType, targetType, d.asExpr);
			if (reason != "") {
				addError(ctx, "cannot convert " + typeDisplayName(srcType) + " to " + typeDisplayName(targetType) + " — " + reason, asLoc.line, asLoc.column);
				node.nodeType = targetType;
				return;
			}
		}
	} else if (srcType != null && !reportedErrorSince(ctx, operandMark)) {
		const layer = baseLayerInUnion(srcType, targetType);
		if (layer != null) {
			const base = createNodeAt(NodeKind.TypeAssertion, { asExpr: d.asExpr, asType: typeDisplayName(layer) } as TypeAssertionData, d.asExpr.location);
			base.nodeType = layer;
			base.flags = base.flags.incl(NodeFlag.Sem);
			node.data = { asExpr: base, asType: d.asType };
			d = node.data as TypeAssertionData;
			srcType = layer;
		}
	}
	if (srcType != null && !isUnresolvedType(srcType) && !isUnresolvedType(targetType)
		&& !hasGenericParams(srcType) && !hasGenericParams(targetType) && !reportedErrorSince(ctx, operandMark)) {
		const carried = assertIntoNullable(ctx, d.asExpr, srcType, targetType);
		if (carried != null as unknown as Node) {
			node.data = { asExpr: carried, asType: d.asType };
			node.nodeType = targetType;
			return;
		}
	}
	if (srcType != null && srcType.kind != TypeKind.Union) {
		const projected = narrowUnionToVariant(d.asExpr, srcType);
		if (projected != null as unknown as Node) {
			node.data = { asExpr: projected, asType: d.asType };
			d = node.data as TypeAssertionData;
		}
	}
	if (srcType != null && !reportedErrorSince(ctx, operandMark)) {
		const thunk = synthClosureThunk(d.asExpr, targetType, srcType, ctx);
		if (thunk != null) {
			node.data = { asExpr: thunk, asType: d.asType };
			d = node.data as TypeAssertionData;
			srcType = thunk.nodeType;
		}
	}
	// Nil typing: collapse `null as T` into typed NullLiteral.
	if (srcType != null && dropsReadonlyView(srcType, targetType)) reportReadonlyWrite(ctx, srcType, "cast away", asLoc.line, asLoc.column);
	if (!isUnresolvedType(targetType) && targetType.kind != TypeKind.Null
		&& d.asExpr != null && d.asExpr.kind == NodeKind.NullLiteral) {
		const throughUnknown = srcType != null && isUnknownType(srcType);
		if (!hasGenericParams(targetType) && !isAssignable(nullType(), targetType) && !nullCastAllowed(targetType, throughUnknown)) {
			const held = throughUnknown ? "unknown" : "null";
			addError(ctx, "cannot cast " + held + " to " + typeDisplayName(targetType) + " — it holds no null; write `" + typeDisplayName(targetType) + " | null`", asLoc.line, asLoc.column);
			node.nodeType = targetType;
			return;
		}
		node.kind = NodeKind.NullLiteral;
		node.data = { nullPlaceholder: true };
		node.flags = node.flags.incl(NodeFlag.Sem).incl(NodeFlag.AssertedNull);
		node.nodeType = targetType; return;
	}
			else if (srcType != null && targetType.kind == TypeKind.Borrow
				&& targetType.typeReturn != null && srcType.kind != TypeKind.Borrow
				&& isAssignable(srcType, targetType.typeReturn)) {
				node.kind = NodeKind.HiddenStdConv;
				node.data = { convExpr: d.asExpr, convType: targetType };
				node.nodeType = targetType;
				node.flags = node.flags.incl(NodeFlag.Sem);
				return;
			}
	// String↔CString needs runtime conversion at the FFI boundary, not erasure.
	else if (srcType != null
		&& ((targetType.kind == TypeKind.CString
				&& (srcType.kind == TypeKind.String || srcType.kind == TypeKind.StringLiteral))
			|| (targetType.kind == TypeKind.String && srcType.kind == TypeKind.CString))) {
		node.kind = NodeKind.HiddenStdConv;
		node.data = { convExpr: d.asExpr, convType: targetType };
		node.nodeType = targetType;
		node.flags = node.flags.incl(NodeFlag.Sem);
		node.nodeType = targetType; return;
	}
	// Reference parity: when narrowing a Union, resolve to the actual variant type.
	else if (srcType != null && srcType.kind == TypeKind.Union
		&& targetType.kind == TypeKind.Struct && targetType.typeNames != null) {
		const varIdx = findUnionVariant(srcType, targetType.typeNames, targetType.typeChildren);
		if (varIdx >= 0 && varIdx < srcType.typeChildren.length) {
			node.nodeType = srcType.typeChildren[varIdx];
			if (isSlotUnion(srcType)) node.data = { asExpr: projectTagUnionMember(d.asExpr, srcType, srcType.typeChildren[varIdx]), asType: d.asType };
		} else {
			node.nodeType = targetType;
		}
	} else if (srcType != null && srcType.kind == TypeKind.Union && targetType.kind == TypeKind.Ref
		&& targetType.typeReturn != null) {
		const refTarget = targetType.typeReturn;
		const refIdx = refTarget.typeNames != null ? findUnionVariant(srcType, refTarget.typeNames, refTarget.typeChildren) : -1;
		node.nodeType = refIdx >= 0 ? srcType.typeChildren[refIdx] : targetType;
		if (refIdx >= 0 && isSlotUnion(srcType)) node.data = { asExpr: projectTagUnionMember(d.asExpr, srcType, srcType.typeChildren[refIdx]), asType: d.asType };
	} else {
		node.nodeType = targetType;
	}
	let unheldMember = false;
	if (srcType != null && (srcType.kind != TypeKind.Union || isLiteralSet(srcType)) && (targetType.kind == TypeKind.Union || instantiatedUnionBehind(targetType) != targetType)) {
		const widened = widenVariantToUnion(d.asExpr, targetType, srcType, ctx);
		if (widened != null as unknown as Node) node.data = { asExpr: widened, asType: d.asType };
		unheldMember = widened == null as unknown as Node;
	}
	const castSrcUnknown =(srcType != null && srcType.kind == TypeKind.Union) ? unwrapRefNullUnion(srcType) : srcType;
	if (castSrcUnknown != null && isUnknownType(castSrcUnknown) && !isUnresolvedType(targetType)
		&& !reportedErrorSince(ctx, operandMark)) {
		const targetBare = skipModifier(targetType) ?? targetType;
		if (unknownRefusal(targetType) == UnknownRefusal.Value) {
			addError(ctx, "cannot cast unknown to the value type " + typeDisplayName(targetType) + " — unknown holds objects", asLoc.line, asLoc.column);
		} else if (targetBare.kind == TypeKind.CString) {
			addError(ctx, "cannot cast unknown to cstring — unknown holds objects, never a C string; keep a C string as cstring or Ptr<void>", asLoc.line, asLoc.column);
		}
	}
	if (operandType != null && !viaConverter && !reportedErrorSince(ctx, operandMark)) {
		const adopted = tryAdoptAnonStruct(ctx, operandNode, targetType, operandType);
		if (adopted != null as unknown as Node) {
			node.data = { asExpr: adopted, asType: d.asType };
			node.nodeType = targetType;
			return;
		}
		if (reportedErrorSince(ctx, operandMark)) return;
		if (srcType != null && refuseUncheckedObjectDownConversion(ctx, d.asExpr, srcType, targetType, asLoc.line, asLoc.column)) return;
		if (refuseUnrelatedStructAs(ctx, operandNode, operandType, targetType, asLoc.line, asLoc.column)) return;
				if (refuseUnionReinterpretAs(ctx, (node.data as TypeAssertionData).asExpr, operandNode, operandType, targetType, asLoc.line, asLoc.column)) return;
		if (refuseContainerReinterpret(ctx, operandNode, operandType, targetType, asLoc.line, asLoc.column)) return;
		const viewed = srcType != null ? objectViewOf(ctx, d.asExpr, srcType, targetType, asLoc.line, asLoc.column) : null;
		if (reportedErrorSince(ctx, operandMark)) return;
		if (viewed != null) node.nodeType = viewed;
		if (srcType != null && refuseOtherClassInstanceAs(ctx, srcType, targetType, asLoc.line, asLoc.column)) return;
		if (unheldMember && srcType != null && refuseUnheldMemberAs(ctx, operandNode, srcType, targetType, asLoc.line, asLoc.column)) return;
	}
	if (srcType != null && !reportedErrorSince(ctx, operandMark) && distinctClassFromValue(srcType, targetType)) {
		addError(ctx, "cannot convert " + typeDisplayName(srcType) + " to " + typeDisplayName(targetType) + ": it is not an object, and only an object of the class " + typeDisplayName(peelDistinct(targetType)!) + " converts to it", asLoc.line, asLoc.column);
		return;
	}
	const distinctBase = srcType != null && !reportedErrorSince(ctx, operandMark) ? checkedDistinctBase(srcType, targetType) : null;
	if (distinctBase != null) {
		const checked = createNodeAt(NodeKind.TypeAssertion, { asExpr: d.asExpr, asType: typeDisplayName(distinctBase) } as TypeAssertionData, d.asExpr.location);
		checked.nodeType = distinctBase;
		checked.flags = checked.flags.incl(NodeFlag.Sem).incl(isLiteralSet(distinctBase) ? NodeFlag.ConvCheck : NodeFlag.ObjCheck);
		stampCheckedInstance(ctx, checked, distinctBase);
		node.data = { asExpr: checked, asType: d.asType };
		d = node.data as TypeAssertionData;
		srcType = distinctBase;
	}
	const objConv = reportedErrorSince(ctx, operandMark) ? ObjConv.None : objectConversion(srcType, targetType);
	if (objConv == ObjConv.BadTarget) {
		addError(ctx, "cannot check a conversion from unknown to " + typeDisplayName(targetType) + " — only a class has a runtime identity; convert to a class, or keep the value in a discriminated union", asLoc.line, asLoc.column);
	} else if (objConv == ObjConv.Checked && !sameType(srcType, targetType)) {
		node.flags = node.flags.incl(NodeFlag.ObjCheck);
		stampCheckedInstance(ctx, node, targetType);
	}
	if (srcType != null && !isUnresolvedType(targetType) && !reportedErrorSince(ctx, operandMark)
		&& assertionNarrows(srcType, targetType)) {
		node.flags = node.flags.incl(NodeFlag.ConvCheck);
		stampCheckedInstance(ctx, node, targetType);
	}
	if (node.kind == NodeKind.TypeAssertion && srcType != null && srcType.kind != TypeKind.Error
		&& !isUnresolvedType(srcType) && !isUnresolvedType(targetType)
		&& targetType.kind != TypeKind.Error && !isUnknownType(targetType)
		&& !reportedErrorSince(ctx, operandMark)
		&& isPayloadCarrier(srcType) && isScalarPrimitive(targetType)
		&& !narrowsToMember(srcType, targetType)) {
		addError(ctx, "cannot convert " + typeDisplayName(srcType) + " to " + typeDisplayName(targetType)
			+ " — a struct or union payload has no conversion to a primitive; read a field (e.g. .ok, .value) instead",
			asLoc.line, asLoc.column);
	}
	if (node.kind == NodeKind.TypeAssertion && srcType != null && !viaConverter
		&& !isUnresolvedType(srcType) && !isUnresolvedType(targetType)
		&& !reportedErrorSince(ctx, operandMark)) {
		const constantAddress = skipModifier(targetType)!.kind == TypeKind.Ptr && isUntypedIntegerConstant(d.asExpr, 0);
		const refusal = scalarConversionRefusal(constantAddress ? createPrimitive(TypeKind.Int64) : srcType, targetType);
		if (refusal != "") addError(ctx, refusal, asLoc.line, asLoc.column);
	}
	if (srcType != null && isReadonlyView(srcType) && node.nodeType != null) node.nodeType = propagateReadonlyView(node.nodeType);
	if (!reportedErrorSince(ctx, operandMark)) checkPointerAddress(ctx, node, d.asExpr, targetType);
	return;
}

function heldObjectRef(t: Type): Type | null {
	const bare = skipModifier(t);
	if (bare == null) return null;
	const held = bare.kind == TypeKind.Union ? unwrapRefNullUnion(bare) : bare;
	return held != null && held.kind == TypeKind.Ref && viewedObjectBody(held) != null ? held : null;
}

function refuseUncheckedObjectDownConversion(ctx: CheckerContext, operand: Node, srcType: Type, targetType: Type, line: int32, column: int32): boolean {
	if (operand.kind == NodeKind.ObjectLiteral || hasGenericParams(srcType) || hasGenericParams(targetType)) return false;
	const source = heldObjectRef(srcType);
	const target = heldObjectRef(targetType);
	if (source == null || target == null || runtimeClassSym(source.typeReturn) != null || runtimeClassSym(target.typeReturn) != null) return false;
	if (sameType(source, target) || isAssignable(source, target) || !isAssignable(target, source)) return false;
	const named = target.typeReturn != null && (target.typeReturn.sym != null || target.typeReturn.kind == TypeKind.GenericInstance);
	const shown = named ? typeDisplayName(target) : "an object type";
	addError(ctx, "cannot convert " + typeDisplayName(srcType) + " to " + typeDisplayName(targetType)
		+ ": " + (named ? shown + " is an interface" : "it is an object type") + " with no run-time identity, so `as` cannot check that the value is one"
		+ " — keep the values in a discriminated union (a `kind` field) and narrow it, or " + (named ? "make " + shown + " a class" : "use a class") + " and test `instanceof`",
		line, column);
	return true;
}

function refuseUnheldMemberAs(ctx: CheckerContext, operand: Node, srcType: Type, targetType: Type, line: int32, column: int32): boolean {
	if (operand.kind == NodeKind.ObjectLiteral || operand.kind == NodeKind.ArrayLiteral) return false;
	if (hasGenericParams(srcType) || hasGenericParams(targetType)) return false;
	const target = instantiatedUnionBehind(targetType);
	if (target.kind != TypeKind.Union || unwrapRefNullUnion(target) != null || instantiatedUnionBehind(srcType) != srcType) return false;
	const bare = unwrapRef(skipModifier(srcType) ?? srcType);
	const unnamedObject = bare.kind == TypeKind.Struct && isUnnamedShape(bare);
	if (!unnamedObject) {
		for (const member of target.typeChildren) {
			if (overlapsMember(srcType, member)) return false;
		}
	}
	const literal = memberLiteralFrom(operandPath(operand), srcType, target);
	addError(ctx, "cannot convert " + typeDisplayName(srcType) + " to " + typeDisplayName(targetType)
		+ " — it is no member of the union and converts to none of its members; build the member you mean from its fields"
		+ (literal != "" ? ", e.g. `" + literal + "`" : ""), line, column);
	return true;
}

function operandPath(n: Node): string {
	if (n.kind == NodeKind.HiddenDeref) return operandPath((n.data as HiddenDerefData).expr);
	if (n.kind == NodeKind.Identifier) return (n.data as IdentifierData).name;
	if (n.kind != NodeKind.MemberExpr) return "";
	const d = n.data as MemberExprData;
	const object = operandPath(d.object);
	return object == "" ? "" : object + "." + d.property;
}

function memberLiteralFrom(path: string, source: Type, union: Type): string {
	if (path == "") return "";
	for (const member of union.typeChildren) {
		const literal = objectLiteralFrom(path, source, member, 0);
		if (literal != "") return literal;
	}
	return "";
}

function objectLiteralFrom(path: string, source: Type, target: Type, depth: int32): string {
	const from = viewedObjectBody(source);
	const to = viewedObjectBody(target);
	if (from == null || to == null || depth > PEEL_MAX_DEPTH) return "";
	const parts: string[] = [];
	for (let i = 0; i < to.typeNames.length; i += 1) {
		const name = to.typeNames[i];
		const want = to.typeChildren[i];
		const at = from.typeNames.indexOf(name);
		const have = at >= 0 ? from.typeChildren[at] : null;
		if (isLiteralKind(want)) {
			if (have != null && isLiteralKind(have) && !sameType(have, want)) return "";
			parts.push(name + ": " + typeDisplayName(want));
			continue;
		}
		if (have == null) return "";
		if (isAssignable(have, want)) {
			parts.push(name + ": " + path + "." + name);
			continue;
		}
		const inner = objectLiteralFrom(path + "." + name, have, want, depth + 1);
		if (inner == "") return "";
		parts.push(name + ": " + inner);
	}
	return "{ " + parts.join(", ") + " }";
}

function overlapsMember(source: Type, member: Type): boolean {
	if (!castHolds(source, member)) return false;
	const from = viewedObjectBody(source);
	const to = viewedObjectBody(member);
	return from == null || to == null || isAssignable(source, member) || isAssignable(member, source)
		|| viewFieldNotHeld(from, to) == "" || viewFieldNotHeld(to, from) == "";
}

function consumeHandles(ctx: CheckerContext, elements: Node[]): void {
	for (const el of elements) {
		if (el.kind != NodeKind.Identifier || el.resolvedSym == null || el.nodeType == null || !isAffineAwaitable(el.nodeType)) continue;
		markConsumedName(ctx.affineTracker, symbolConsumeKey(el.resolvedSym));
		markConsumed(el.resolvedSym);
	}
}

function checkArrayLiteral(ctx: CheckerContext, node: Node, expectedType: Type | null): void {
	const d = node.data as ArrayLiteralData;
	// Reference parity: semArrayConstr does expectedType.skipTypes(abstractRange)
	// which strips Sink/Lent/Var wrappers before checking Array kind
	const arrExpectedRaw = skipModifier(expectedType);
	let arrExpected = arrExpectedRaw != null ? peelTransparentInstance(arrExpectedRaw) : null;
	// `T[] | null` (TS nullable array): the literal checks against the array
	// member and the surrounding fit wraps it — the union counterpart of the
	// Ref<Array> peel below, so it runs first and hands that peel its member.
	// Without it an empty [] keeps an inferred element type all the way into
	// the emission gate.
	if (arrExpected != null && arrExpected.kind == TypeKind.Union
			&& arrExpected.typeChildren != null && arrExpected.typeChildren.length == 2) {
		const ua = arrExpected.typeChildren[0];
		const ub = arrExpected.typeChildren[1];
		const uNonNull = (ua != null && ub != null && ub.kind == TypeKind.Null) ? ua
			: ((ua != null && ub != null && ua.kind == TypeKind.Null) ? ub : null);
		if (uNonNull != null
				&& (uNonNull.kind == TypeKind.Array || uNonNull.kind == TypeKind.SizedArray
					|| (uNonNull.kind == TypeKind.Ref && uNonNull.typeReturn != null
						&& uNonNull.typeReturn.kind == TypeKind.Array))) {
			arrExpected = uNonNull;
		}
	}
	if (arrExpected != null && isMaybeType(arrExpected) && arrExpected.typeReturn != null) {
		arrExpected = peelTransparentInstance(arrExpected.typeReturn);
	}
	if (arrExpected != null && arrExpected.kind == TypeKind.Union) {
		const soleArr = soleUnionMember(arrExpected, isArrayShaped);
		if (soleArr != null) arrExpected = soleArr;
	}
	// reference array: an expected Ref<Array<T>> checks the literal against the
	// inner value array, but tags the result Ref so nativeLower boxes it onto the heap.
	let refArrayWrap: Type | null = null;
	if (arrExpected != null && arrExpected.kind == TypeKind.Ref && arrExpected.typeReturn != null
			&& arrExpected.typeReturn.kind == TypeKind.Array) {
		refArrayWrap = arrExpected;
		arrExpected = arrExpected.typeReturn;
	}
	// Tuple context: a bracket literal in tuple position is a tuple, not an array.
	// Type each element against its positional type and tag the node Tuple — else it
	// defaults to Ref<Array> and mismatches the expected tuple (e.g. `return [a, b]`
	// for a `[T, U]` return type errors "expected Tuple, got Array"). Sibling of the
	// Array / SizedArray / Ref<Array> contextual cases below.
	if (arrExpected != null && arrExpected.kind == TypeKind.Tuple && arrExpected.typeChildren != null
			&& hasGenericParams(arrExpected)) {
		const elementTypes: Unowned<Type>[] = [];
		for (let ti = 0; ti < d.elements.length; ti += 1) {
			if (d.elements[ti].kind == NodeKind.SpreadExpr) {
				addError(ctx, "a spread element cannot fill the slots of a generic tuple parameter '" + typeDisplayName(arrExpected) + "': write the elements out", d.elements[ti].location.line, d.elements[ti].location.column);
				node.nodeType = errorType();
				return;
			}
			const te = ti < arrExpected.typeChildren.length ? arrExpected.typeChildren[ti] : null;
			checkExpr(ctx, d.elements[ti], te != null && !hasGenericParams(te) ? te : null);
			if (te != null && !hasGenericParams(te)) d.elements[ti] = fitNode(ctx, d.elements[ti], te, d.elements[ti].nodeType);
			elementTypes.push(d.elements[ti].nodeType!);
		}
		const slots = arrExpected.typeChildren;
		if (d.elements.length > slots.length || d.elements.length < getMinArity(arrExpected)) {
			fitTupleLength(ctx, node, d.elements, arrExpected);
			node.nodeType = errorType();
			return;
		}
		for (let si = d.elements.length; si < slots.length; si += 1) {
			if (!hasGenericParams(slots[si])) continue;
			addError(ctx, "optional slot " + String(si) + " of '" + typeDisplayName(arrExpected) + "' has no element to infer its type parameter from: write the element or pass the type arguments",
				node.location.line, node.location.column);
			node.nodeType = errorType();
			return;
		}
		fitTupleLength(ctx, node, d.elements, arrExpected);
		for (let pi = elementTypes.length; pi < d.elements.length; pi += 1) elementTypes.push(d.elements[pi].nodeType!);
		node.nodeType = createTuple(elementTypes);
		return;
	}
	if (arrExpected != null && arrExpected.kind == TypeKind.Tuple && arrExpected.typeChildren != null) {
		const slots: Unowned<Type>[] = [];
		let takesElementTypes = false;
		for (let ti = 0; ti < d.elements.length; ti += 1) {
			const te = ti < arrExpected.typeChildren.length ? arrExpected.typeChildren[ti] : null;
			checkExpr(ctx, d.elements[ti], te);
			if (te != null && te.kind == TypeKind.Inferred) {
				takesElementTypes = true;
				slots.push(literalBase(d.elements[ti].nodeType!));
				continue;
			}
			if (te != null) d.elements[ti] = fitNode(ctx, d.elements[ti], te, d.elements[ti].nodeType);
			slots.push(te != null ? te : d.elements[ti].nodeType!);
		}
		consumeHandles(ctx, d.elements);
		fitTupleLength(ctx, node, d.elements, arrExpected);
		while (slots.length < arrExpected.typeChildren.length) slots.push(arrExpected.typeChildren[slots.length]);
		node.nodeType = takesElementTypes ? createTuple(slots) : arrExpected;
		return;
	}
	const elemExpected = (arrExpected != null
		&& (arrExpected.kind == TypeKind.Array || arrExpected.kind == TypeKind.SizedArray
			|| arrExpected.kind == TypeKind.Span)
		&& arrExpected.typeReturn != null)
		? arrExpected.typeReturn
		: null;
	if (d.elements.length == 0) {
		refuseUnfilledSlots(ctx, node, arrExpected, 0);
		if (arrExpected != null && (arrExpected.kind == TypeKind.SizedArray || arrExpected.kind == TypeKind.Array)) {
			node.nodeType = refArrayWrap != null ? refArrayWrap : arrExpected; return;
		} else if (elemExpected != null) {
			node.nodeType = createRef(createArray(elemExpected)); return;
		} else {
			node.nodeType = createRef(createArray(inferredType())); return;
		}
	} else {
		for (let i = 0; i < d.elements.length; i += 1) {
			checkExpr(ctx, d.elements[i], elemExpected);
			iterateSpreadSource(ctx, d.elements[i]);
			if (elemExpected != null) {
				if (!holdsInferred(elemExpected)) d.elements[i] = fitNode(ctx, d.elements[i], elemExpected, d.elements[i].nodeType);
			} else if (d.elements[i].nodeType != null) {
				refuseGenericRoutineBinding(ctx, d.elements[i], "the array's elements");
				storedTypeOfNullRead(d.elements[i], d.elements[i].nodeType, d.elements[i].nodeType);
			}
		}
		let elemType = d.elements[0].nodeType;
		// PARALOCK: an array literal with affine-Promise identifier elements
		// consumes those handles — the array is the new owner (typically
		// passed to Promise.all or similar homogeneous consumer). The individual
		// handles cannot be awaited again because the array itself will be.
		// This covers the `await Promise.all([h1, h2])` pattern.
		consumeHandles(ctx, d.elements);
		// PARALOCK §5.4 — mixed awaitable elements: if the first element is an
		// affine Promise (from spawn) but any other element is a plain Promise
		// (from async function, actor CALL, etc.), unify the element type to the
		// plain Promise — strip affine flags via implicit upcast. Without this,
		// downstream lowering treats the array as affine-homogeneous and
		// misinterprets the plain-Promise element (runtime misaligned-address
		// crash observed in `[spawn(f), fetchData()]`). Only applies when no
		// contextual element type is forcing a specific shape.
		if (elemExpected == null && elemType != null && isAwaitable(elemType)) {
			const inner0 = awaitedType(elemType);
			let hasAffine = isAffineAwaitable(elemType);
			let hasPlain = isAwaitable(elemType) && !hasAffine;
			let ej = 1;
			while (ej < d.elements.length) {
				const ejType = d.elements[ej].nodeType;
				if (ejType != null && isAwaitable(ejType)) {
					if (isAffineAwaitable(ejType)) hasAffine = true;
					else hasPlain = true;
				}
				ej = ej + 1;
			}
			if (hasAffine && hasPlain && inner0 != null) {
				elemType = createPromise(inner0);
				addWarning(ctx,
					"affine Promise flags stripped in mixed array — affine tracking dropped (PARALOCK §5.4)",
					node.location.line, node.location.column);
			}
		}
		if (elemExpected == null && d.elements.length > 1 && elemType != null && isAwaitable(elemType)) {
			let survivor: Type | null = null;
			let plainPromises = true;
			for (const el of d.elements) {
				const elType = el.nodeType;
				if (elType == null || !isAwaitable(elType) || isAffineAwaitable(elType)) { plainPromises = false; break; }
				const awaited = awaitedType(elType);
				if (survivor == null && awaited != null && awaited.kind != TypeKind.Never) survivor = elType;
			}
			if (plainPromises && survivor != null && awaitedType(elemType)!.kind == TypeKind.Never) {
				let pi = 0;
				while (pi < d.elements.length) {
					const pt = d.elements[pi].nodeType;
					if (pt != null && awaitedType(pt)!.kind == TypeKind.Never) d.elements[pi] = fitJoinedBranch(ctx, d.elements[pi], survivor);
					pi = pi + 1;
				}
				elemType = survivor;
			}
		}
		if (elemExpected == null && d.elements.length > 1 && elemType != null && isAwaitable(elemType)) {
			for (const el of d.elements) {
				if (el.nodeType == null || isAssignable(el.nodeType, elemType)) continue;
				addError(ctx, `this array holds promises of '${typeDisplayName(awaitedType(elemType))}' and of '${typeDisplayName(awaitedType(el.nodeType))}', and an array of promises resolves every element as its first element's type; await these promises one by one, or make them resolve to one type`, el.location.line, el.location.column);
				node.nodeType = createRef(createArray(elemType));
				return;
			}
		}
		if (elemExpected == null && d.elements.length > 1
			&& !(elemType != null && isAwaitable(elemType))) {
			adoptLiteralArms(ctx, d.elements);
			const elemJoinTypes: Type[] = [];
			for (const el of d.elements) {
				const elType = literalElemType(el);
				elemJoinTypes.push(elType!);
			}
			const joinedElem = joinBranchTypes(elemJoinTypes);
			if (!isUnresolvedType(joinedElem)) {
				let fi = 0;
				while (fi < d.elements.length) {
					d.elements[fi] = fitJoinedBranch(ctx, d.elements[fi], joinedElem);
					fi = fi + 1;
				}
				elemType = joinedElem;
			}
		}
		if (elemExpected == null && isUnresolvedType(elemType)) {
			const spreadTypes: Type[] = [];
			for (const el of d.elements) {
				const st = literalElemType(el);
				if (st != null) spreadTypes.push(st);
			}
			const fromSpreads = joinBranchTypes(spreadTypes);
			if (!isUnresolvedType(fromSpreads)) elemType = fromSpreads;
		}
		// A spread first element carries no type of its own; under a Span or other
		// element slot every element was checked against that slot.
		if (elemExpected != null && isUnresolvedType(elemType) && !isUnresolvedType(elemExpected)) elemType = elemExpected;
		if (elemExpected == null && elemType != null && closureStorageType(elemType) != elemType) {
			const storedElem = closureStorageType(elemType);
			let si = 0;
			while (si < d.elements.length) {
				d.elements[si] = fitJoinedBranch(ctx, d.elements[si], storedElem);
				si = si + 1;
			}
			elemType = storedElem;
		}
		for (const el of d.elements) {
			if (el.kind == NodeKind.SpreadExpr) refuseSpreadElements(ctx, el, elemExpected != null ? elemExpected : elemType);
		}
		// Reference parity (semArrayConstr): error only on too-many elements.
		// Too-few is allowed at literal level; type compatibility catches mismatches.
		if (arrExpected != null && arrExpected.kind == TypeKind.SizedArray) {
			const expectedLen = arrExpected.typeValue;
			if (d.elements.length > expectedLen) {
				addError(ctx, `Fixed-size array expects at most ${expectedLen} element(s), got ${d.elements.length}`, node.location.line, node.location.column);
			}
			refuseUnfilledSlots(ctx, node, arrExpected, d.elements.length);
			node.nodeType = refArrayWrap != null ? refArrayWrap : arrExpected; return;
		} else if (arrExpected != null && arrExpected.kind == TypeKind.Array && !hasGenericParams(arrExpected) && !holdsInferred(arrExpected)) {
			node.nodeType = refArrayWrap != null ? refArrayWrap : arrExpected; return;
		} else if (arrExpected != null && arrExpected.kind == TypeKind.Span && elemExpected != null && !hasGenericParams(elemExpected) && !holdsInferred(elemExpected)) {
			node.nodeType = createRef(createArray(elemExpected)); return;
		} else {
			// No array context: a bare `[...]` literal is a reference array (T[] = Ref<Array>),
			// so nativeLower boxes it and it matches T[] params/returns post-flip.
			node.nodeType = refArrayWrap != null && !holdsInferred(refArrayWrap) ? refArrayWrap : createRef(createArray(elemType)); return;
		}
	}
}

function sliceOf(slice: Node, element: Type): Type {
	const span = createSpan(element);
	return writeRefusal(slice, WriteSite.View) != null ? createReadonlyView(span) : span;
}

function checkArrayAccess(ctx: CheckerContext, node: Node, expectedType: Type | null): void {
	const d = node.data as ArrayAccessData;
	// Defensive: malformed ArrayAccess may have null d.array (e.g. macro
	// VM round-trip lost the field). Convert null deref into diagnostic.
	if (d.array == null) {
		addError(ctx, "internal: ArrayAccess with null array sub-expression", node.location.line, node.location.column);
		node.nodeType = errorType(); return;
	}
	checkInTypeSlot(ctx, d.array);
	const arrayIsFunction = isFunctionShaped(d.array.nodeType) && !valueOfInPlace(ctx, d.array);
	let arrType = d.array.nodeType;
	// The index is a READ even when the ArrayAccess is on an assignment
	// LHS (`a[i] = v`). leftPartOfAsgn suppresses flow narrowing for the
	// assignment target, but the index sub-expression must still narrow
	// (else a value-Maybe index keeps its carrier type → codegen mixes
	// struct and payload). Reset around the index check only.
	if (d.index != null) {
		const savedLpa = ctx.initTracker.leftPartOfAsgn;
		ctx.initTracker.leftPartOfAsgn = 0;
		checkExpr(ctx, d.index, null);
		d.index = widenNumberLiteral(d.index);
		ctx.initTracker.leftPartOfAsgn = savedLpa;
		const keyed = keyedProxyAccess(ctx, node);
		if (keyed == "member") { checkExpr(ctx, node, expectedType); return; }
		if (keyed == "index") { readIndexThroughProxy(ctx, node, expectedType); return; }
		if (keyed == "refused") return;
	}
	if (arrayIsFunction) {
		addError(ctx, "a function value cannot be indexed — call it first", node.location.line, node.location.column);
		node.nodeType = errorType(); return;
	}
	// Array sub-expr may have null nodeType when a macro expansion
	// returns an Identifier whose lookup hasn't repopulated the
	// symbol's type yet. Diagnostic instead of null deref.
	if (arrType == null) {
		addError(ctx, "internal: array type unresolved in ArrayAccess (child kind=" + d.array.kind + ")", node.location.line, node.location.column);
		node.nodeType = errorType(); return;
	}
	arrType = peelTransparentInstance(brandArrayBase(arrType) ?? arrType);
	// Enum reverse index E[v]: TS numeric-enum reverse mapping, value → member-name string.
	// Base must be the enum TYPE symbol itself (not a value of enum type).
	if (d.array.kind == NodeKind.Identifier && d.array.resolvedSym != null
			&& d.array.resolvedSym.symbolKind == SymbolKind.Enum) {
		const revIdxType = d.index != null ? d.index.nodeType : null;
		if (revIdxType == null || !(isNumeric(revIdxType) || revIdxType.kind == TypeKind.Enum)) {
			addError(ctx, "enum reverse index '" + typeDisplayName(arrType) + "[...]' expects a numeric or enum operand", node.location.line, node.location.column);
			node.nodeType = errorType(); return;
		}
		node.nodeType = stringType(); return;
	}
	// HashMap<K,V> subscript: mutate `m[k]` into the method-call form `m.get(k)`
	// so the existing extension resolution (checkMemberExpr → checkCallExpr)
	// sets up NodeFlag.ExtCall + resolvedSym, and extensionMethodLower later
	// rewrites it to the flat UFCS form. This makes `{ [key: K]: V }` and
	// HashMap<K,V> subscripts work transparently at runtime.
	//
	// Only handles READ here. Write case (`m[k] = v`) is handled in the
	// BinaryExpr assignment check — see below — because we need to know if
	// the ArrayAccess is on the LHS of an assignment to emit `.set` instead
	// of `.get`. The leftPartOfAsgn counter tells us that.
	let mapObjType = arrType;
	if (mapObjType != null && mapObjType.kind == TypeKind.Ref && mapObjType.typeReturn != null) {
		mapObjType = mapObjType.typeReturn;
	}
	const mapSubscript = mapObjType != null && mapObjType.kind == TypeKind.GenericInstance
		&& isIndexableMapType(mapObjType) && !isRangeIndex(d.index);
	if (mapSubscript && ctx.initTracker.leftPartOfAsgn == 0) {
		const loc = node.location;
		const memberTok = createToken(TokenKind.Ident, "", loc.line);
		const memberData: NodeData = { object: d.array, property: "get", isOptional: false };
		const memberNode = createNode(NodeKind.MemberExpr, memberData, memberTok);
		const callArgs: Node[] = [];
		callArgs.push(d.index);
		// Mutate in place — same node identity, different kind.
		// Assign literal directly to node.data: NodeData (union) — typed
		// intermediate confuses codegen variant handling.
		node.kind = NodeKind.CallExpr;
		node.data = {
			callee: memberNode,
			arguments: callArgs,
			isDirectCall: true,
			resolvedOverloadIdx: -1,
		};
		node.flags = node.flags.excl(NodeFlag.Sem);
		node.nodeType = null;
		node.nodeType = checkCallExpr(ctx, node, null); return;
	}
	const subscriptRecv = subscriptOperandOf(arrType);
	if (subscriptRecv != null && (declaresSubscript(ctx, arrType, "[]") || declaresSubscript(ctx, arrType, "[]="))) {
		if (ctx.initTracker.leftPartOfAsgn > 0) {
			addError(ctx, "'[]' of '" + typeDisplayName(subscriptRecv) + "' returns a value, so this subscript cannot be assigned to — only 'x[i] = v' writes, through a declared '[]='", node.location.line, node.location.column);
			node.nodeType = errorType(); return;
		}
		if (!declaresSubscript(ctx, arrType, "[]")) {
			addError(ctx, "type '" + typeDisplayName(subscriptRecv) + "' has no '[]' operator" + collectHint(ctx, subscriptRecv, "[]"), node.location.line, node.location.column);
			node.nodeType = errorType(); return;
		}
		const sargs: Node[] = [];
		sargs.push(d.index);
		node.nodeType = rewriteAsMethodCall(ctx, node, d.array, "[]", sargs); return;
	}
	if (subscriptRecv != null && subscriptRecv.kind == TypeKind.Struct && accessByKey(ctx, node, d, subscriptRecv, expectedType)) return;
	if (isArrayType(arrType) && accessByKey(ctx, node, d, arrType, expectedType)) return;
	if (subscriptRecv != null && !hasGenericParams(subscriptRecv)
			&& (subscriptRecv.kind == TypeKind.Struct || subscriptRecv.kind == TypeKind.Boolean || isNumeric(subscriptRecv))) {
		addError(ctx, "type '" + typeDisplayName(subscriptRecv) + "' has no '[]' operator" + collectHint(ctx, subscriptRecv, "[]"), node.location.line, node.location.column);
		node.nodeType = errorType(); return;
	}
	// reference array: deref Ref<Array> so element-type + nativeLower/codegen see the value array
	if (arrType.kind == TypeKind.Ref && arrType.typeReturn != null && arrType.typeReturn.kind == TypeKind.Array) {
		const drefTok = createToken(TokenKind.Ident, "", node.location.line);
		const drefNode = createNode(NodeKind.HiddenDeref, { expr: d.array }, drefTok);
		drefNode.nodeType = arrType.typeReturn;
		d.array = drefNode;
		arrType = arrType.typeReturn;
	}
	if (arrayIndexFails(arrType, d.index)) {
		const lpaAtIndex = ctx.initTracker.leftPartOfAsgn;
		ctx.initTracker.leftPartOfAsgn = 0;
		const indexRead = valueOfInPlace(ctx, d.index);
		ctx.initTracker.leftPartOfAsgn = lpaAtIndex;
		if (!indexRead || arrayIndexFails(arrType, d.index)) {
			addError(ctx, "an array index must be a number, got '" + typeDisplayName(d.index.nodeType!) + "'",
				node.location.line, node.location.column);
			node.nodeType = errorType(); return;
		}
	}
	reportConstIndexBound(ctx, arrType, d.index, node);
	const idxType = d.index.nodeType;
	// Implicit number → int64 cast for array index (C requires integer subscript)
	if (idxType != null && idxType.kind == TypeKind.Number && !isRangeIndex(d.index)) {
		d.index = wrapInConv(d.index, createPrimitive(TypeKind.Int64));
	}
	const rangeIndex = isRangeIndex(d.index);
	if (arrType.kind == TypeKind.Tuple && arrType.typeChildren != null && !rangeIndex) {
		node.nodeType = tupleIndexType(ctx, arrType, d, node); return;
	}
	// Range access: arr[start..end] returns Span<elemType>
	let accessType: Type = inferredType();
	if (d.index.kind == NodeKind.BinaryExpr) {
		const bd = d.index.data as BinaryExprData;
		if (bd.operator == ".." || bd.operator == "...") {
			if (bd.left.nodeType != null && bd.left.nodeType.kind == TypeKind.Number) bd.left = wrapInConv(bd.left, createPrimitive(TypeKind.Int64));
			if (bd.right.nodeType != null && bd.right.nodeType.kind == TypeKind.Number) bd.right = wrapInConv(bd.right, createPrimitive(TypeKind.Int64));
			const pointer = skipModifier(arrType);
			if (pointer != null && pointer.kind == TypeKind.Ptr && pointer.typeReturn != null && pointer.typeReturn.kind != TypeKind.Void) {
				const view = createSpan(pointer.typeReturn);
				node.nodeType = isReadonlyView(pointer) ? createReadonlyView(view) : view;
				return;
			}
			if (!isSliceSource(arrType)) {
				addError(ctx, "cannot slice '" + typeDisplayName(arrType) + "' with '" + bd.operator + "': only an array, a Span, a string or a typed pointer can be sliced", node.location.line, node.location.column);
				node.nodeType = errorType(); return;
			}
			accessType = arrType.kind == TypeKind.String ? createReadonlyView(createSpan(charType()))
				: sliceOf(node, getElementType(arrType));
		} else if (arrType.kind == TypeKind.String) {
			accessType = stringType();
		} else {
			accessType = getElementType(arrType);
		}
	} else if (arrType.kind == TypeKind.String) {
		accessType = stringType();
	} else {
		accessType = getElementType(arrType);
	}
	if (isUnresolvedType(accessType) && !isSliceSource(arrType) && arrType.kind != TypeKind.Ptr && !mapSubscript) {
		addError(ctx, "type '" + typeDisplayName(arrType) + "' has no '[]' operator" + collectHint(ctx, arrType, "[]"), node.location.line, node.location.column);
		node.nodeType = errorType(); return;
	}
	node.nodeType = accessType;
}

function isRangeIndex(index: Node): boolean {
	return index.kind == NodeKind.BinaryExpr
		&& ((index.data as BinaryExprData).operator == ".." || (index.data as BinaryExprData).operator == "...");
}

function isSliceSource(t: Type): boolean {
	const held = skipModifier(t) ?? t;
	const base = held.kind == TypeKind.Ref && held.typeReturn != null ? held.typeReturn : held;
	const k = base.kind;
	return k == TypeKind.Array || k == TypeKind.SizedArray || k == TypeKind.Span || k == TypeKind.String
		|| k == TypeKind.GenericParam || k == TypeKind.Error || isUnresolvedType(base) || hasGenericParams(base);
}

export function readIsDeferred(ctx: CheckerContext, declScope: Cursor<Scope>): boolean {
	const invoked = scratchOf(ctx).invokedScopes;
	let scope = ctx.table.current;
	while (scope != null && scope != declScope && scope.scopeKind != ScopeKind.Module) {
		if (scope.scopeKind == ScopeKind.Function && invoked.indexOf(scope) < 0) return true;
		if (scope.scopeKind == ScopeKind.Class && scope != ctx.staticInitBoundary) return true;
		scope = scope.parent;
	}
	return false;
}

export function usedBeforeDeclaration(name: string): string {
	return `Block-scoped variable '${name}' used before its declaration`;
}

export function enterOwnInitializer(ctx: CheckerContext, sym: Symbol, held: Node[], annotated: boolean): void {
	scratchOf(ctx).ownInitializers.push({ sym, scope: ctx.table.current, held, annotated });
}

export function exitOwnInitializer(ctx: CheckerContext): void {
	scratchOf(ctx).ownInitializers.pop();
}

function heldByOwnInitializer(ctx: CheckerContext, fnNode: Node): boolean {
	for (const o of scratchOf(ctx).ownInitializers) {
		for (const h of o.held) {
			if (h == fnNode || (h.location.line > 0 && h.location.line == fnNode.location.line && h.location.column == fnNode.location.column)) return true;
		}
	}
	return false;
}

function refuseOwnInitializerRead(ctx: CheckerContext, sym: Symbol, read: Node): boolean {
	const scratch = scratchOf(ctx);
	for (const o of scratch.ownInitializers) {
		if (o.sym != sym) continue;
		const name = sym.name;
		if (!o.annotated) {
			addError(ctx, `cannot infer the type of '${name}': its own initializer reads it; annotate the type of '${name}'`, read.location.line, read.location.column);
			return true;
		}
		let scope = ctx.table.current;
		while (scope != null && scope != o.scope) {
			if (scratch.heldScopes.indexOf(scope) >= 0) return false;
			scope = scope.parent;
		}
		if (!readIsDeferred(ctx, o.scope)) {
			addError(ctx, usedBeforeDeclaration(name), read.location.line, read.location.column);
		} else {
			addError(ctx, `'${name}' is read by a function that can run while '${name}' is still being initialized: only a function stored in an object or array literal of the initializer runs after it; give '${name}' its value first, or assign the function after`, read.location.line, read.location.column);
		}
		return true;
	}
	return false;
}

function refuseModuleReadBeforeDeclaration(ctx: CheckerContext, sym: Symbol, read: Node): void {
	const decl = sym.declNode;
	if (decl == null || decl.kind != NodeKind.VariableDecl || sym.modulePath != ctx.modulePath || hasFlag(sym, SymbolFlag.StaticLocal)) return;
	if ((decl.data as VariableDeclData).declKind == DeclKind.Var || read.location.line <= 0
		|| read.flags.has(NodeFlag.FromTemplate) || read.flags.has(NodeFlag.BoundSym)) return;
	const before = read.location.line < decl.location.line
		|| (read.location.line == decl.location.line && read.location.column < decl.location.column);
	if (!before && sym.state != SymbolState.Checking) return;
	if (ctx.inTestBlock || readIsDeferred(ctx, null as unknown as Cursor<Scope>)) return;
	addError(ctx, usedBeforeDeclaration(sym.name), read.location.line, read.location.column);
}

function checkIdentifier(ctx: CheckerContext, node: Node, expectedType: Type | null): void {
	const d = node.data as IdentifierData;
	// Phase 5: `super` resolves to parent class via enclosing `this`'s
	// classType.typeExtra chain. Special-cased BEFORE lookupSymbol because
	// `super` is never a regular declared symbol.
	if (d.name == "super") {
		node.nodeType = resolveSuper(ctx, node); return;
	}
	// Enum member access is rewritten to a mangled Identifier ("E_M")
	// whose name is deliberately never bound in scope — its resolution
	// lives only on the inline resolvedSym. A re-check of injected
	// comptime/macro decls (resolvedSym preserved by cloneNodeForCheck)
	// must trust it rather than look the mangled name up and fail. A
	// normal identifier never arrives pre-tagged EnumMember.
	if (node.resolvedSym != null && node.resolvedSym.symbolKind == SymbolKind.EnumMember) {
		const member = node.resolvedSym.symbolType;
		const wantsLiteral = isEnumLiteral(member) && expectedType != null && expectedType.kind == TypeKind.EnumLiteral
			&& expectedType.typeNames[0] == member.typeNames[0] && sameNominal(expectedType.typeReturn!, member.typeReturn!);
		node.nodeType = isEnumLiteral(member) && !wantsLiteral ? member.typeReturn : member; return;
	}
	// bindSym: the macro pre-bound this identifier in its own module's
	// scope — the user's scope must not re-resolve (or hijack) it.
	const sym = resolveCalleeIdent(ctx, node);
	if (sym == null && ctx.jsxMacroArgDepth > 0) {
		const builtin = builtinTypeNamed(ctx, d.name);
		if (builtin != null) { node.nodeType = builtin; return; }
	}
	if (sym == null) {
			addError(ctx, callUndefinedVariableMessage(ctx, d.name), node.location.line, node.location.column);
		node.nodeType = errorType(); return;
	}
	if (node.flags.has(NodeFlag.BoundSym) && isFrameValue(sym) && !isVisibleSymbol(ctx.table, sym)) {
		addError(ctx, `'${d.name}' is a local of another function: a macro placed it where that function's frame does not exist`, node.location.line, node.location.column);
		node.nodeType = errorType(); return;
	}
			const positional = ctx.boundIdents.get(node);
			if (positional != null && positional != sym) {
				addFatalError(ctx, `internal: '${d.name}' is bound to one declaration by position and resolves to another here`, node.location.line, node.location.column);
			}
	// Demand-driven: ensure the symbol's signature is resolved before using its type
	ensureShaped(sym, ctx);
	node.resolvedSym = sym;
	markUsedIn(ctx, sym);
	if (scratchOf(ctx).ownInitializers.length > 0 && refuseOwnInitializerRead(ctx, sym, node)) { node.nodeType = errorType(); return; }
	if (sym.symbolKind == SymbolKind.Function || (sym.symbolKind == SymbolKind.Variable && sym.symbolType != null
			&& sym.symbolType.kind == TypeKind.Function && isUnresolvedType(sym.symbolType.typeReturn))) callDemandReturn(ctx, sym, node);
	if (sym.symbolKind == SymbolKind.Variable && hasFlag(sym, SymbolFlag.Global)) refuseModuleReadBeforeDeclaration(ctx, sym, node);
	if (sym.symbolKind == SymbolKind.Variable && hasFlag(sym, SymbolFlag.Global) && (sym.state != SymbolState.Checked || recordsConsumed())) callDemandBinding(ctx, sym, node);
	if (refusesTypeAsValue(ctx, node, sym, d.name)) { node.nodeType = errorType(); return; }
	if (d.name == "this" && (sym.symbolKind == SymbolKind.Class || sym.symbolKind == SymbolKind.Actor)) node.data = { name: sym.name };
	if (sym.symbolKind == SymbolKind.Function && isDeclaredCompileTime(sym) && node != ctx.calleeExpr
			&& !isEngineCheckMode() && ctx.compileTimeBodyDepth == 0) {
		addError(ctx, `'${d.name}' is @comptime, so it runs only while compiling: call it with compile-time arguments; it has no run-time code to reference as a value`, node.location.line, node.location.column);
		node.nodeType = errorType(); return;
	}
	if (hasFlag(sym, SymbolFlag.ComptimeNodeAlias)) {
		addError(ctx, `'${d.name}' binds a compile-time JSX/Node and can only be consumed by a macro (e.g. element(${d.name})), not used as a runtime value`, node.location.line, node.location.column);
		node.nodeType = errorType(); return;
	}
	if (ctx.staticInitBoundary != null && isFrameValue(sym) && isCapturedAcross(ctx.table, d.name, sym, ctx.staticInitBoundary)) {
		const what = sym.symbolKind == SymbolKind.Parameter ? "parameter" : "enclosing local";
		addError(ctx, "a static initializer cannot read the " + what + " '" + d.name + "' — a class declared in a function body initializes its statics once, before any call runs", node.location.line, node.location.column);
		node.nodeType = errorType(); return;
	}
	if (ctx.hookBodyBoundary != null && isFrameValue(sym) && isCapturedAcross(ctx.table, d.name, sym, ctx.hookBodyBoundary)) {
		const what = sym.symbolKind == SymbolKind.Parameter ? "parameter" : "enclosing local";
		addError(ctx, "a lifecycle hook cannot read the " + what + " '" + d.name + "' — it runs wherever a value of its type is destroyed, copied or moved, outside the call that declares it", node.location.line, node.location.column);
		node.nodeType = errorType(); return;
	}
	const crossed = isFrameValue(sym) ? crossesFunction(ctx, d.name, sym) : null;
	if (crossed != null && crossed) recordCapture(ctx, sym);
	if (crossed != null && capturesView(ctx, sym, crossed)) {
		const useAt = node.location;
		addError(ctx, viewCaptureRefusal(ctx, d.name, sym), useAt.line, useAt.column);
	}
	// PARALOCK Phase 1 R2/E3: affine-Promise bindings are single-use.
	// Reuse check is keyed by symbolConsumeKey (name + declaration site) so
	// shadowed bindings don't false-positive. First-await is OK because the
	// AwaitExpr handler marks the key AFTER its inner checkExpr returns.
	if (sym.symbolType != null && isAffineAwaitable(sym.symbolType)
		&& isConsumedName(ctx.affineTracker, symbolConsumeKey(sym))) {
		if (ctx.initTracker.leftPartOfAsgn > 0) reviveConsumedName(ctx.affineTracker, symbolConsumeKey(sym));
		else addError(ctx,
			"affine Promise '" + d.name + "' has already been awaited and cannot be reused (PARALOCK R2/E3)",
			node.location.line, node.location.column);
	}
	if (isConsumedName(ctx.affineTracker, MOVED_PREFIX + symbolConsumeKey(sym))) {
		if (node == ctx.initTracker.assignTarget) reviveConsumedName(ctx.affineTracker, MOVED_PREFIX + symbolConsumeKey(sym));
		else addError(ctx, "'" + d.name + "' was moved into a spawn thunk or an actor call and cannot be used afterwards — `move` transferred it (PARALOCK E24)", node.location.line, node.location.column);
	}
	// Ref parity: useVar — only check vars declared in current scope (getDeclBlock != null).
	// Imports/globals never varDecl'd → naturally skipped. Matches reference's owner-based scoping.
	if ((sym.symbolKind == SymbolKind.Variable || (sym.symbolKind == SymbolKind.Parameter && isOutParam(sym.symbolType))) && getDeclBlock(ctx.initTracker, d.name) != null
		&& node != ctx.initTracker.assignTarget && ctx.currentFunction != null
		&& !isInitialized(ctx.initTracker, d.name) && isLocalToFunction(ctx, d.name, sym)
		&& !admitsNull(sym.symbolType)) {
		if (ctx.initTracker.argIdents.includes(node)) { if (!ctx.initTracker.pendingReads.includes(node)) ctx.initTracker.pendingReads.push(node); }
		else refuseUnassignedRead(ctx, node, d.name, sym.symbolType);
	}
	sgRecordSym(ctx, node.location.line, node.location.column, node.location.column + d.name.length, sym, sym.symbolType, sym.symbolKind, d.name, "", false);
	// Assignment LHS: return the declared type, not the flow-narrowed
	// one. Inside `if (x === null) { x = {...} }` the RHS otherwise
	// gets `null` as contextualType and falls through to anon-struct
	// synthesis instead of widening to x's declared type.
	const boundary = ctx.readonlyBoundary;
	const capturedView = boundary != null && isCapturableValue(sym) && isCapturedAcross(ctx.table, d.name, sym, boundary);
	const bound = sym.symbolKind == SymbolKind.Function && hasOverloads(sym) && node != ctx.calleeExpr && node != ctx.typeExprSlot ? overloadAsValue(ctx, node, sym, expectedType) : sym;
	if (bound == null) { node.nodeType = errorType(); return; }
	node.resolvedSym = bound;
	let readType = bound.symbolType;
	if (readType != null && (readType.kind == TypeKind.Var || readType.kind == TypeKind.Borrow) && readType.typeReturn != null) {
		readType = readType.typeReturn;
	}
	if (node == ctx.initTracker.definiteTarget) {
		node.nodeType = capturedView ? propagateReadonlyView(readType) : readType; return;
	}
	const flowType = isCapturableValue(sym) || d.name == "this" ? getFlowTypeOfReference(flowMemosOf(ctx), node, readType) : readType;
	const read = flowType != null && isEnumLiteral(flowType) && isEnumLiteral(readType) && !(expectedType != null && expectsEnumMember(expectedType, flowType.typeReturn!, flowType.typeNames[0])) ? flowType.typeReturn : flowType;
	node.nodeType = capturedView ? propagateReadonlyView(read) : read;
	return;
}

function overloadAsValue(ctx: CheckerContext, node: Node, set: Symbol, expectedType: Type | null): Symbol | null {
	const cands: Symbol[] = [set];
	for (const o of set.overloads) cands.push(o);
	return pickOverloadAsValue(ctx, node, set.name, cands, expectedType);
}

function checkUnaryExpr(ctx: CheckerContext, node: Node, expectedType: Type | null): void {
	const d = node.data as UnaryExprData;
	// Propagate expectedType through unary +/- for literal coercion (e.g., -128 → int8)
	const unaryExpected = (d.unaryOp == "-" || d.unaryOp == "+") ? expectedType : null;
	const negatedLiteral = d.unaryOp == "-" && isNodeIntLit(d.operand);
	const wraps = negatedLiteral && unaryExpected != null && wrapsIntoUnsignedTarget(ctx, node) && !literalFitsInType(d.operand, unaryExpected, true);
	if (negatedLiteral && !wraps && unaryExpected != null && isIntegerType(unaryExpected)) {
		checkNegatedIntLiteral(ctx, d.operand, unaryExpected, convertedTo(ctx, node, unaryExpected));
		node.nodeType = unaryExpected;
		return;
	}
	if (negatedLiteral && (unaryExpected == null || wraps)) {
		reportLiteralRange(ctx, d.operand);
		d.operand.nodeType = untypedIntegerLiteralType(ctx, d.operand, true);
		node.nodeType = d.operand.nodeType;
		return;
	}
	if (d.unaryOp == "-" && d.operand.kind == NodeKind.NumberLiteral && unaryExpected != null) {
		const member = numberLiteralMember(unaryExpected, d.operand, true);
		const name = numberLiteralName(d.operand, true);
		if (member != null) {
			d.operand.nodeType = numberLiteralBase(member);
			node.nodeType = member; return;
		}
		if (name != "" && expectsNumberLiteral(unaryExpected)) {
			const base = isNodeIntLit(d.operand) ? untypedIntegerLiteralType(ctx, d.operand, true) : float64Type();
			d.operand.nodeType = base;
			node.nodeType = createNumberLiteral(name, base); return;
		}
	}
	checkExpr(ctx, d.operand, unaryExpected);
	if (d.unaryOp != "typeof") d.operand = widenNumberLiteral(d.operand);
	if (d.unaryOp == "typeof") {
		const storageType = declaredTagUnionOf(d.operand);
		if (storageType != null) d.operand.nodeType = storageType;
	}
	if (rejectCharUnary(ctx, d.unaryOp, d.operand.nodeType, node)) { node.nodeType = errorType(); return; }
	if (d.unaryOp == "!") {
		refuseFunctionTruthiness(ctx, d.operand);
	} else if ((d.unaryOp == "-" || d.unaryOp == "+") && unaryArithFails(ctx, d.unaryOp, d.operand.nodeType)
		&& !valueOfInPlace(ctx, d.operand)) {
		addError(ctx, "unary '" + d.unaryOp + "' needs a numeric operand, got '" + typeDisplayName(d.operand.nodeType!) + "'",
			node.location.line, node.location.column);
		node.nodeType = errorType(); return;
	} else if (d.unaryOp == "~" && d.operand.nodeType != null && d.operand.nodeType.kind != TypeKind.Number
		&& !isBitwiseAllowed(d.operand.nodeType)) {
		valueOfInPlace(ctx, d.operand);
	}
	const operandType = d.operand.nodeType;
	if (d.unaryOp == "!" && operandType != null && operandType.kind == TypeKind.Void) {
		addError(ctx, "an expression of type 'void' cannot be tested for truthiness",
			node.location.line, node.location.column);
		node.nodeType = errorType(); return;
	}
	if (d.unaryOp == "+" && operandType != null && operandType.kind == TypeKind.BigInt) {
		addError(ctx, "unary '+' is not allowed on bigint — use Number(b) to convert", node.location.line, node.location.column);
		node.nodeType = errorType(); return;
	}
	// Bitwise NOT: integer/enum = ok, number = warn, other = error
	if (d.unaryOp == "~") {
		if (operandType != null && operandType.kind == TypeKind.Set) {
			addError(ctx, "bitwise NOT '~' has no meaning on a set — use '.difference(other)' to remove members", node.location.line, node.location.column);
			node.nodeType = errorType(); return;
		}
		if (operandType != null && operandType.kind == TypeKind.Number) {
			addWarning(ctx, "bitwise NOT '~' on 'number' implicitly casts to int32; prefer explicit integer type", node.location.line, node.location.column);
			d.operand = wrapInConv(d.operand, createPrimitive(TypeKind.Int32));
		} else if (!isBitwiseAllowed(operandType)) {
			const name = operandType != null ? typeDisplayName(operandType) : "unknown";
			addError(ctx, "bitwise NOT '~' requires integer type, got '" + name + "'", node.location.line, node.location.column);
		}
	}
	if ((d.unaryOp == "-" || d.unaryOp == "+" || d.unaryOp == "!" || d.unaryOp == "~")
		&& operandType != null && !isStringLike(operandType)
		&& !(d.unaryOp == "-" && d.operand.kind == NodeKind.NumberLiteral)
		&& ctx.extensionRegistry != null) {
		const userUnary = bindDeclaredOperator(ctx, node, d.unaryOp, [operandType]);
		if (userUnary != null) {
			node.nodeType = userUnary; return;
		}
	}
	if (d.unaryOp == "typeof" && operandType != null && operandType.kind == TypeKind.Union) {
		const stored = declaredTagUnionOf(d.operand);
		if (stored != null && stored != operandType) d.operand.nodeType = stored;
	}
	node.nodeType = inferUnaryOp(d.unaryOp, operandType!); return;
}

function checkMacroInvocation(ctx: CheckerContext, node: Node, expectedType: Type | null): void {
	// Implementation parity: pragma/macro args are type-checked
	const md = node.data as MacroInvocationData;
	// reference parity: @emit backtick interpolation (reference emit processing)
	if (md.macroName == "emit" && isDirectiveInvocation(node)) {
		processEmitInterpolation(ctx, node);
	}
	// @import args are pure syntax (not evaluated) — skip type-checking
	foldComptimeNodeAliasArgs(ctx, md.macroArgs);
	if (md.macroName != "import") { checkMacroArgs(ctx, node, md.macroArgs, invokedMacroSym(ctx, node)); }
	// SERIALIZE Bug 8: deferred user macros expand eagerly when re-checked
	// with concrete types. After mono clones a generic body, replaceTypeVars
	// substitutes T→concrete in arg.nodeType. The re-check then hits this
	// MacroInvocation with concrete args and must expand — otherwise the
	// surrounding ReturnStmt/VariableDecl gets voidType, breaking the
	// declared-return-type assignability check.
	//
	// Mirrors the CallExpr eager path. Only fires for
	// names that resolve to a macro; builtin directives (emit, include, ...)
	// keep the voidType behavior. If args still contain GenericParam
	// (defer convention), return inferredType — let the next mono level
	// or post-mono expand pass handle it.
	const macroSym = invokedMacroSym(ctx, node);
	if (macroSym != null) {
		node.resolvedSym = macroSym;
		if (macroDepthExceeded(ctx, md.macroName, node)) return;
		if (anyArgIsParametric(md.macroArgs)) { node.nodeType = inferredType(); return; }
		ctx.macroExpansionDepth = ctx.macroExpansionDepth + 1;
		const expanded = callExpandMacroInvocation(node, ctx, 0);
		// When a user macro emits a sentinel error (or VM fails),
		// expandMacroInvocation returns the SAME MacroInvocation node and
		// has already called addError. Re-checking would route back into
		// this same branch and re-fire the macro, multiplying the error
		// up to the depth limit and finally emitting a misleading
		// "possible recursive macro" warning. Detect by kind preservation.
		if (expanded.kind == NodeKind.MacroInvocation) {
			ctx.macroExpansionDepth = ctx.macroExpansionDepth - 1;
			node.nodeType = errorType(); return;
		}
		const friends = expansionOf(ctx, node, macroSym.modulePath);
		const friendScope = befriend(ctx, friends);
		let expandedValue = expanded;
		const hoists = isHoistingSplice(ctx, node, expanded);
		if (hoists) {
			expandedValue = unwrapSpliceManyAtExpr(ctx, node, expanded);
			if (expandedValue == null) {
				unfriend(friendScope, friends);
				ctx.macroExpansionDepth = ctx.macroExpansionDepth - 1;
				node.nodeType = errorType(); return;
			}
		}
		adoptExpansionResult(node, expandedValue);
		keepFoldedType(node, expandedValue);
		if (node.kind == NodeKind.SpliceMany) markExpansion(ctx, node, friends);
		checkExpr(ctx, node, expectedType);
		unfriend(friendScope, friends);
		if (hoists) bindRefsToHoistedPrefix(node, expanded);
		ctx.macroExpansionDepth = ctx.macroExpansionDepth - 1;
		node.nodeType = node.nodeType; return;
	}
	node.nodeType = voidType(); return;
}


// Phase 5: resolve `super` identifier to the parent class symbol.
// `super` is only valid inside an instance method (where "this" is in scope).
// Walks: this → enclosing class type → typeExtra → parent class.
function isStringArm(arm: Node): boolean {
	return arm.nodeType != null && (arm.nodeType.kind == TypeKind.String || arm.nodeType.kind == TypeKind.StringLiteral);
}

function fitConditionalArms(ctx: CheckerContext, d: ConditionalExprData, expectedType: Type | null, converting: boolean): Type | null {
	const stringIntoCString = expectedType != null && expectedType.kind == TypeKind.CString && isStringArm(d.ternaryConsequent) && isStringArm(d.ternaryAlternate);
	if (expectedType != null && !stringIntoCString && !hasGenericParams(expectedType) && ((converting && isNumeric(d.ternaryConsequent.nodeType) && isNumeric(d.ternaryAlternate.nodeType))
		|| (branchFitsSlot(ctx, d.ternaryConsequent.nodeType, expectedType)
		&& branchFitsSlot(ctx, d.ternaryAlternate.nodeType, expectedType)))) {
		d.ternaryConsequent = fitArm(ctx, d.ternaryConsequent, expectedType, converting);
		d.ternaryAlternate = fitArm(ctx, d.ternaryAlternate, expectedType, converting);
		const fitted = d.ternaryConsequent.nodeType;
		return fitted != null && sameType(fitted, d.ternaryAlternate.nodeType) ? fitted : expectedType;
	}
	if (openGenericRoutine(d.ternaryConsequent) != null || openGenericRoutine(d.ternaryAlternate) != null) return d.ternaryConsequent.nodeType;
	for (const arm of [d.ternaryConsequent, d.ternaryAlternate]) {
		if (arm.nodeType != null) storedTypeOfNullRead(arm, arm.nodeType, arm.nodeType);
	}
	retypeEmptyArrayBranch(d.ternaryConsequent, d.ternaryAlternate.nodeType);
	retypeEmptyArrayBranch(d.ternaryAlternate, d.ternaryConsequent.nodeType);
	adoptLiteralArms(ctx, [d.ternaryConsequent, d.ternaryAlternate]);
	if (literalArmJoinsInto(d.ternaryAlternate, d.ternaryConsequent.nodeType)) {
		fitLiteralArmInto(ctx, d.ternaryAlternate, d.ternaryConsequent.nodeType!);
		return d.ternaryConsequent.nodeType;
	}
	if (literalArmJoinsInto(d.ternaryConsequent, d.ternaryAlternate.nodeType)) {
		fitLiteralArmInto(ctx, d.ternaryConsequent, d.ternaryAlternate.nodeType!);
		return d.ternaryAlternate.nodeType;
	}
	const branchTypes: Type[] = [];
	if (d.ternaryConsequent.nodeType != null) { branchTypes.push(d.ternaryConsequent.nodeType); }
	if (d.ternaryAlternate.nodeType != null) { branchTypes.push(d.ternaryAlternate.nodeType); }
	const joined = joinBranchTypes(branchTypes);
	if (isUnresolvedType(joined)) return d.ternaryConsequent.nodeType;
	d.ternaryConsequent = fitJoinedBranch(ctx, d.ternaryConsequent, joined);
	d.ternaryAlternate = fitJoinedBranch(ctx, d.ternaryAlternate, joined);
	return joined;
}

function fitArm(ctx: CheckerContext, arm: Node, expectedType: Type, converting: boolean): Node {
	const armType = arm.nodeType;
	if (converting && armType != null && isNumeric(armType) && numericConvRefuses(armType, expectedType)
		&& !isFittingNumericConstant(arm, expectedType)) {
		return wrapInConv(arm, expectedType);
	}
	return fitNode(ctx, arm, expectedType, armType);
}

function nullishArmExpected(expectedType: Type | null): Type | null {
	return expectedType != null && isMaybeType(expectedType) ? expectedType.typeReturn : expectedType;
}

function nullishRightExpected(expectedType: Type | null, leftType: Type | null, right: Node): Type | null {
	const outer = nullishArmExpected(expectedType);
	if (outer != null || !takesShapeFromContext(right)) return outer;
	return nullishPayloadType(leftType);
}

function takesShapeFromContext(node: Node): boolean {
	return node.kind == NodeKind.ArrayLiteral || node.kind == NodeKind.ObjectLiteral || node.kind == NodeKind.ArrowFunction || node.kind == NodeKind.FunctionExpr;
}

function fitNullishArms(ctx: CheckerContext, d: BinaryExprData, leftType: Type | null, rightType: Type | null, expectedType: Type | null, converting: boolean): Type | null {
	if (rightType == null || rightType.kind == TypeKind.Null || isMaybeType(rightType) || nullishPayloadType(rightType) != null) return null;
	const payload = nullishPayloadType(leftType);
	if (payload == null) {
		// A left side already known non-null makes the right arm dead, yet it is
		// still a value of the left's type: an empty array takes that type.
		if (leftType != null) retypeEmptyArrayBranch(d.right, leftType);
		return null;
	}
	const target = nullishArmExpected(expectedType);
	if (converting && target != null && isNumeric(payload) && isNumeric(target) && numericConvRefuses(payload, target)) {
		d.right = fitJoinedBranch(ctx, d.right, payload);
		return payload;
	}
	const payloadArm = createNodeAt(NodeKind.TypeAssertion, { asExpr: d.left, asType: "!" } as TypeAssertionData, d.left.location);
	payloadArm.nodeType = payload;
	payloadArm.flags = payloadArm.flags.incl(NodeFlag.Sem);
	const arms = { ternaryCondition: d.left, ternaryConsequent: payloadArm, ternaryAlternate: d.right } as ConditionalExprData;
	const reduced = isFunctionKind(payload) && isAssignable(rightType, payload) ? payload : null;
	const joined = fitConditionalArms(ctx, arms, nullishArmExpected(expectedType) ?? reduced, converting);
	d.right = arms.ternaryAlternate;
	return joined;
}

function shortCircuitType(ctx: CheckerContext, d: BinaryExprData, leftType: Type | null): Type | null {
	if (leftType == null || d.right.nodeType == null || !shortCircuitRightRuns(d.operator, leftType)) return null;
	const share = shortCircuitLeftShare(d.operator, leftType);
	if (share == null) return d.right.nodeType;
	if (literalArmJoinsInto(d.right, share)) {
		fitLiteralArmInto(ctx, d.right, share);
		return share;
	}
	retypeEmptyArrayBranch(d.right, share);
	if (isNumeric(share)) adoptLiteralTo(ctx, d.right, share);
	const joined = joinBranchTypes([share, d.right.nodeType]);
	return isUnresolvedType(joined) ? null : joined;
}

// Sets node.resolvedSym to the parent class symbol so codegen can emit the
// correct `ParentClassName_new` call. Returns parent class type.
// Errors if used outside a method, in a static method, or if the enclosing
// class has no `extends` clause.
function resolveSuper(ctx: CheckerContext, node: Node): Type {
	const thisSym = lookupSymbol(ctx.table, "this");
	if (thisSym == null || thisSym.symbolType == null) {
		if (insideObjectLiteralFunction(ctx)) {
			addError(ctx, "'super' in a function inside an object literal is not supported: write an arrow function or a class", node.location.line, node.location.column);
			return errorType();
		}
		addError(ctx, "'super' is only valid inside an instance method or constructor", node.location.line, node.location.column);
		return errorType();
	}
	const parent = classParentOf(thisSym.symbolType);
	if (parent == null) {
		addError(ctx, "'super' requires the enclosing class to have an 'extends' clause", node.location.line, node.location.column);
		return errorType();
	}
	const parentType = parent.kind == TypeKind.Ref && parent.typeReturn != null ? parent.typeReturn : parent;
	if (parentType.kind == TypeKind.GenericInstance) {
		const instanceOf = runtimeClassSym(parentType);
		if (instanceOf != null) {
			ensureShaped(instanceOf, ctx);
			node.resolvedSym = instanceOf;
			return parent;
		}
	}
	const parentName = parentType.typeName;
	if (parentName == "") {
		addError(ctx, "'super' parent class has no resolvable name", node.location.line, node.location.column);
		return errorType();
	}
	const parentSym = parentType.sym != null && parentType.sym.symbolKind == SymbolKind.Class ? parentType.sym : lookupSymbol(ctx.table, parentName);
	if (parentSym == null) {
		addError(ctx, "'super' parent class '" + parentName + "' not found", node.location.line, node.location.column);
		return errorType();
	}
	ensureShaped(parentSym, ctx);
	node.resolvedSym = parentSym;
	return parentSym.symbolType;
}
// ===== rewriteAsMethodCall — In-place rewrite to method call =====
// Mutates `node` to a CallExpr that invokes `receiver.methodName(args)`. Used
// by commit-style desugaring sites that have already verified the rewrite
// should happen (e.g., `m[k]=v` → `m.set(k, v)` and `obj.foo=x` →
// `obj.setDynamicField("foo", x)`). After mutation, checkCallExpr resolves
// the extension method and validates argument types. Returns the call's
// inferred type.
// `obj[key]` with a key of string literal type is the property it names (TypeScript's
// element access with a literal key), so `t[key]` in an instance with `K = "title"` is
// `t.title`. A generic key gives the deferred `T[K]`, settled per instance.
function accessByKey(ctx: CheckerContext, node: Node, d: ArrayAccessData, recv: Type, expectedType: Type | null): boolean {
	const keyType = d.index != null ? skipModifier(d.index.nodeType) : null;
	if (keyType == null) return false;
	if (keyType.kind == TypeKind.GenericParam && isKeyConstraint(keyType.typeExtra)) {
		node.nodeType = indexedAccessOf(recv, keyType);
		return true;
	}
	const key = keyType.kind == TypeKind.StringLiteral ? keyType.typeName
		: d.index.kind == NodeKind.StringLiteral ? (d.index.data as StringLiteralData).value : null;
	if (key == null) return false;
	if (findFieldInVariant(recv, key) == null && !(key == "length" && isArrayType(recv))) {
		addError(ctx, `'"${key}"' is not a key of '${typeDisplayName(recv)}'`, node.location.line, node.location.column);
		node.nodeType = errorType();
		return true;
	}
	node.kind = NodeKind.MemberExpr;
	node.data = { object: d.array, property: key, isOptional: false } as MemberExprData;
	checkExpr(ctx, node, expectedType);
	return true;
}

function subscriptOperandOf(receiver: Type | null): Type | null {
	const peeled = skipModifier(receiver);
	if (peeled == null) return null;
	const t = unwrapRefBase(peeled);
	if (isStringLike(t) || isIndexableMapType(t)) return null;
	if (t.kind == TypeKind.Array || t.kind == TypeKind.SizedArray || t.kind == TypeKind.Span || t.kind == TypeKind.Ptr
			|| t.kind == TypeKind.Tuple || t.kind == TypeKind.CString) return null;
	return t;
}

function declaresSubscript(ctx: CheckerContext, receiver: Type | null, op: string): boolean {
	if (receiver == null || subscriptOperandOf(receiver) == null || ctx.extensionRegistry == null) return false;
	return filterExtsByReceiverType(findAllExtensionsByName(ctx.extensionRegistry, op), receiver).length > 0;
}

function readsOnlyNames(n: Node): boolean {
	if (n.kind == NodeKind.Identifier) return true;
	if (n.kind == NodeKind.HiddenDeref) return readsOnlyNames((n.data as HiddenDerefData).expr);
	return n.kind == NodeKind.MemberExpr && readsOnlyNames((n.data as MemberExprData).object);
}

function callSetter(ctx: CheckerContext, node: Node, d: BinaryExprData, md: MemberExprData): Type {
	if (d.operator == "=") return rewriteAsMethodCall(ctx, node, md.object, "set_" + md.property, [d.right]);
	if (!readsOnlyNames(md.object)) {
		addError(ctx, `compound assignment '${d.operator}' to accessor '${md.property}' needs a receiver that is a name or a field path: store the receiver in a local first`, node.location.line, node.location.column);
		return errorType();
	}
	const read = createNodeAt(NodeKind.MemberExpr, { object: cloneNodeKeepSem(md.object), property: md.property, isOptional: false }, d.left.location);
	const combined = createNodeAt(NodeKind.BinaryExpr, { operator: d.operator.slice(0, d.operator.length - 1), left: read, right: d.right }, node.location);
	return rewriteAsMethodCall(ctx, node, md.object, "set_" + md.property, [combined]);
}

function rewriteAsMethodCall(ctx: CheckerContext, node: Node, receiver: Node, methodName: string, args: Node[]): Type {
	const tok = createToken(TokenKind.Ident, "", node.location.line);
	const member: NodeData = { object: receiver, property: methodName, isOptional: false };
	const memberNode = createNode(NodeKind.MemberExpr, member, tok);
	node.kind = NodeKind.CallExpr;
	node.data = {
		callee: memberNode,
		arguments: args,
		isDirectCall: true,
		resolvedOverloadIdx: -1,
	};
	node.flags = node.flags.excl(NodeFlag.Sem);
	node.nodeType = null;
	return checkCallExpr(ctx, node, null);
}


// ===== Callee Name Extraction =====


// ===== Default Parameter Filling =====





// ===== NewExpr =====



// ===== TryExpr =====



// ===== Call Expression + Overload Resolution =====




















// ===== Inheritance Depth (inline — avoids importing symbol.ms in compat.ms) =====



// ===== Member Expression + Extension Method Resolution =====








// ===== Match Expression =====





// ===== Generators =====

function yieldsInferred(sym: Symbol | null): boolean {
	return sym != null && isGeneratorRoutine(routineFlags(sym.declNode));
}

export function returnsFromAsyncBody(ctx: CheckerContext): boolean {
	const fn = ctx.currentFunction;
	return fn != null && hasFlag(fn, SymbolFlag.Async) && !routineFlagSet(routineFlags(fn.declNode)).has(RoutineFlag.Generator);
}

function declaredReturnOf(sym: Symbol): Type | null {
	return sym.symbolType.kind == TypeKind.Function ? sym.symbolType.typeReturn : sym.symbolType;
}

function checkDelegateElement(ctx: CheckerContext, arg: Node, declared: Type | null): void {
	if (declared == null || isUnresolvedType(declared) || !isGeneratorResult(declared) || arg.nodeType == null) return;
	const sent = sendingIteratorSent(declared);
	const operandSent = sendingIteratorSent(arg.nodeType);
	if (operandSent != null && (sent == null || !sameType(operandSent, sent))) {
		addError(ctx, "'yield*' hands each value the outer next() sends to a delegate that takes '" + typeDisplayName(operandSent) + "', and this generator's next() sends " + (sent == null ? "none: declare its return type Generator<T, void, " + typeDisplayName(operandSent) + ">" : "'" + typeDisplayName(sent) + "'"), arg.location.line, arg.location.column);
		return;
	}
	const slot = generatorYieldType(declared);
	const elem = operandSent != null ? generatorYieldType(arg.nodeType) : peelTransparentInstance(arg.nodeType).kind == TypeKind.String ? stringType() : iterableElemType(arg.nodeType);
	if (slot == null || elem == null || isUnresolvedType(slot) || isUnresolvedType(elem) || !slotRefuses(elem, slot)) return;
	addError(ctx, "Type '" + typeDisplayName(elem) + "' is not assignable to type '" + typeDisplayName(slot) + "'", arg.location.line, arg.location.column);
}

// What a yield used as a value is: what the resuming next(value) sent. A plain Iterator's next() takes
// no argument, so there the value is always null.
function yieldedValueType(ctx: CheckerContext, node: Node): Type {
	const fn = ctx.currentFunction;
	const d = node.data as YieldExprData;
	if (d.isDelegate) {
		const delegate = d.yieldArg != null ? d.yieldArg.nodeType : null;
		const returned = delegate == null ? null : hasFlag(fn!, SymbolFlag.Async) ? asyncGeneratorReturnType(delegate) : generatorReturnType(delegate);
		if (returned != null) return returned;
		addError(ctx, "the value of 'yield*' cannot be read: a delegate's 'return' carries none; write 'yield*' as a statement on its own", node.location.line, node.location.column);
		return errorType();
	}
	if (!yieldsInferred(fn)) return errorType();
	const declared = declaredReturnOf(fn!);
	if (declared == null || isUnresolvedType(declared) || isSteppedIterator(declared)) return nullType();
	const sent = sendingIteratorSent(declared) ?? sendingAsyncIteratorSent(declared);
	if (sent != null) return sent;
	addError(ctx, "the value of 'yield' cannot be read in a function that returns '" + typeDisplayName(declared) + "': its next() sends no value in", node.location.line, node.location.column);
	return errorType();
}

function checkYield(ctx: CheckerContext, node: Node): void {
	const d = node.data as YieldExprData;
	if (d.yieldArg == null) return;
	const fn = ctx.currentFunction;
	if (d.isDelegate) {
		checkExpr(ctx, d.yieldArg, null);
		if (yieldsInferred(fn)) checkDelegateElement(ctx, d.yieldArg, declaredReturnOf(fn!));
		return;
	}
	if (!yieldsInferred(fn)) {
		checkExpr(ctx, d.yieldArg, null);
		return;
	}
	const declared = declaredReturnOf(fn!);
	if (declared != null && !isUnresolvedType(declared)) {
		const elem = generatorYieldType(declared);
		const slot = elem != null && !isUnresolvedType(elem) ? elem : null;
		checkExpr(ctx, d.yieldArg, slot);
		if (hasFlag(fn!, SymbolFlag.Async)) d.yieldArg = awaitOperand(d.yieldArg, slot);
		if (slot != null && d.yieldArg.nodeType != null) d.yieldArg = fitNode(ctx, d.yieldArg, slot, d.yieldArg.nodeType);
		return;
	}
	checkExpr(ctx, d.yieldArg, null);
	if (hasFlag(fn!, SymbolFlag.Async)) d.yieldArg = awaitOperand(d.yieldArg, null);
	const t = d.yieldArg.nodeType;
	if (t == null) return;
	if (ctx.inferredReturn.kind == TypeKind.Inferred) ctx.inferredReturn = t;
	else if (ctx.inferredReturn != t) {
		const joined = joinBranchTypes([ctx.inferredReturn, t]);
		if (!isUnresolvedType(joined)) ctx.inferredReturn = joined;
	}
	ctx.inferredReturnStmts.push(node);
}

// A generator's `return v` is the value of the result that finishes it: checked against R of its declared type, or
// kept for its unannotated return type to join. An async generator awaits a returned promise first, and one whose type
// carries no R returns a value of its element type.
export function checkGeneratorReturn(ctx: CheckerContext, node: Node): boolean {
	const fn = ctx.currentFunction;
	if (!yieldsInferred(fn)) return false;
	const isAsync = hasFlag(fn!, SymbolFlag.Async);
	const d = node.data as ReturnStmtData;
	const declared = declaredReturnOf(fn!);
	if (declared == null || isUnresolvedType(declared)) {
		if (d.argument != null) {
			checkExpr(ctx, d.argument, null);
			if (isAsync) d.argument = awaitOperand(d.argument, null);
		}
		ctx.inferredReturnStmts.push(node);
		return true;
	}
	const returned = isAsync ? asyncGeneratorReturnType(declared) : generatorReturnType(declared);
	if (d.argument == null) {
		if (returned != null) fitBareReturn(ctx, node, fn!.name, returned);
		return true;
	}
	const slot = returned ?? (isAsync ? asyncIteratorYield(declared) : null);
	checkExpr(ctx, d.argument, slot);
	if (isAsync) d.argument = awaitOperand(d.argument, slot);
	const t = d.argument.nodeType;
	if (t == null || isUnresolvedType(t) || (slot != null && isUnresolvedType(slot))) return true;
	if (slot == null) {
		addError(ctx, "Type '" + typeDisplayName(t) + "' is not assignable to type 'void'", d.argument.location.line, d.argument.location.column);
		return true;
	}
	d.argument = fitNode(ctx, d.argument, slot, t);
	return true;
}

export function checkBareReturn(ctx: CheckerContext, node: Node): void {
	const fn = ctx.currentFunction;
	if (fn == null || ctx.inferredReturn == null) return;
	if (fn.declNode != null && fn.declNode.kind == NodeKind.ConstructorDecl) return;
	if (isGeneratorFlags(routineFlags(fn.declNode))) return;
	const declared = declaredReturnOf(fn);
	if (declared == null || isUnresolvedType(declared)) {
		if (ctx.inferredReturn.kind == TypeKind.Inferred) ctx.inferredReturn = voidType();
		ctx.inferredReturnStmts.push(node);
		giveBareReturnsNull(ctx);
		return;
	}
	const ret = hasFlag(fn, SymbolFlag.Async) ? awaitedType(declared) : declared;
	if (ret == null || isIterator(ret)) return;
	fitBareReturn(ctx, node, fn.name, ret);
}

function fitBareReturn(ctx: CheckerContext, node: Node, name: string, ret: Type): void {
	if (ret.kind == TypeKind.Void || isUnknownType(ret) || isUnresolvedType(ret)) return;
	if (ret.kind == TypeKind.Union) {
		for (const m of ret.typeChildren) {
			if (m != null && m.kind == TypeKind.Void) return;
		}
	}
	if (!isAssignable(nullType(), ret)) {
		const shown = typeDisplayName(ret);
		addError(ctx, "'" + name + "' returns '" + shown + "', and a bare 'return;' gives no value: return a value, or write the return type as '" + shown + " | null'", node.location.line, node.location.column);
		return;
	}
	const d = node.data as ReturnStmtData;
	d.argument = fitNode(ctx, typedNull(node.location), ret, nullType());
}

export function giveBareReturnsNull(ctx: CheckerContext): void {
	const t = ctx.inferredReturn;
	if (!branchContributesToJoin(t)) return;
	let gave = false;
	for (const rs of ctx.inferredReturnStmts) {
		const rsd = rs.data as ReturnStmtData;
		if (rs.kind != NodeKind.ReturnStmt || rsd.argument != null) continue;
		rsd.argument = typedNull(rs.location);
		gave = true;
	}
	if (!gave || t.kind == TypeKind.Null) return;
	const joined = joinBranchTypes([t, nullType()]);
	if (!isUnresolvedType(joined)) ctx.inferredReturn = joined;
}

export function awaitOperand(arg: Node, expected: Type | null): Node {
	const t = arg.nodeType;
	if (t == null) return arg;
	if (!isAwaitable(t) || isAffineAwaitable(t)) return arg;
	const inner = awaitedType(t);
	if (inner == null) return arg;
	if (expected != null && !isUnresolvedType(expected) && !isAssignable(inner, expected)) return arg;
	const awaited = createNodeAt(NodeKind.AwaitExpr, { awaitArg: arg }, arg.location);
	awaited.nodeType = inner;
	awaited.flags = awaited.flags.incl(NodeFlag.Sem);
	return awaited;
}

export function awaitReturnedPromise(ctx: CheckerContext, arg: Node, expected: Type | null): Node {
	const awaited = awaitOperand(arg, expected);
	if (awaited != arg && ctx.tryGuardedFunction != null && ctx.tryGuardedFunction == ctx.currentFunction) {
		addError(ctx, "a returned promise is not awaited inside try — write `return await …` so catch and finally see its result", arg.location.line, arg.location.column);
	}
	return awaited;
}


// ===== Anonymous Functions =====

export function formatTypeBrief(t: Type | null): string {
	if (t == null) return "unknown";
	// Generic-alias instance: show its resolved leaf body (U<Box<string>> → "string"),
	// not the opaque alias name. Struct/Union-backed generics keep their own display.
	if (t.kind == TypeKind.GenericInstance && t.typeReturn != null
		&& t.typeReturn.kind != TypeKind.Struct && t.typeReturn.kind != TypeKind.Union && t.typeReturn.kind != TypeKind.Distinct) {
		return formatTypeBrief(t.typeReturn);
	}
	if (isResult(t)) {
		const ok = getResultOkType(t);
		const err = getResultErrType(t);
		const okName = ok != null ? typeDisplayName(ok) : "?";
		const errName = err != null ? typeDisplayName(err) : "?";
		return "Result<" + okName + ", " + errName + ">";
	}
	return typeDisplayName(t);
}

export function refuseBareAsyncReturn(ctx: CheckerContext, routine: BitSet<RoutineFlag>, declared: Type | null, written: boolean, name: string, spelling: string, at: SourceLocation): void {
	if (!routine.has(RoutineFlag.Async) || routine.has(RoutineFlag.Generator)) return;
	if (!written || declared == null || isUnresolvedType(declared) || isAwaitable(declared)) return;
	const got = formatTypeBrief(declared);
	addError(ctx,
		"async function '" + name + "' must declare return type as Promise<" + got
			+ ">, not bare '" + got + "'. Change the signature to: " + spelling + "(...): Promise<" + got + ">",
		at.line, at.column);
}

export function refuseFallingOffEnd(ctx: CheckerContext, name: string, body: Node, declared: Type | null, isAsync: boolean, isGenerator: boolean, at: SourceLocation): void {
	if (declared == null || body.kind != NodeKind.BlockStmt || isUnresolvedType(declared) || isIterator(declared)) return;
	let ret: Type | null = isGenerator ? (isAsync ? asyncGeneratorReturnType(declared) : generatorReturnType(declared)) : declared;
	if (isAsync && !isGenerator) ret = awaitedType(declared);
	if (ret == null || ret.kind == TypeKind.Void || isUnknownType(ret) || isUnresolvedType(ret)) return;
	if (ret.kind == TypeKind.Union) {
		for (const m of ret.typeChildren) {
			if (m != null && m.kind == TypeKind.Void) return;
		}
	}
	if (breaksBlock(body) == BreakState.BsNoReturn || !isEndOfBodyReachable(body)) return;
	if (ret.kind == TypeKind.Never) {
		addError(ctx, "'" + name + "' returns 'never' but can reach the end of its body", at.line, at.column);
		return;
	}
	addError(ctx, "'" + name + "' lacks an ending return statement: its return type '" + typeDisplayName(ret) + "' needs a value on every path", at.line, at.column);
}

function writtenAt(typeExpr: Node | null, fallback: SourceLocation): SourceLocation {
	return typeExpr != null && typeExpr.location.line > 0 ? typeExpr.location : fallback;
}

export function checkAnonymousFunction(ctx: CheckerContext, name: string, params: string[], paramTypes: string[], body: Node, paramLocs: SourceLocation[], returnTypeAnnotation: string, expectedType: Type | null, fnFlags: string, fnNode: Node, defaults: Node[] | null = null): Type {
	const routine = routineFlagSet(fnFlags);
	const isAsync = routine.has(RoutineFlag.Async);
	const isGenerator = routine.has(RoutineFlag.Generator);
	if (params.length > 0 && params[0] == "this") {
		const thisLoc = paramLocs != null && paramLocs.length > 0 && paramLocs[0] != null ? paramLocs[0] : fnNode.location;
		addError(ctx, "a 'this' parameter is only valid as the receiver of a class method", thisLoc.line, thisLoc.column);
	}
	const savedReturn = ctx.inferredReturn;
	ctx.inferredReturn = inferredType();
	const savedReturnStmts = ctx.inferredReturnStmts;
	ctx.inferredReturnStmts = [];
	const savedReturnTries = ctx.inferredReturnTries;
	ctx.inferredReturnTries = [];

	// Contextual param types from expectedType (e.g. callback signature at the call site).
	// Used when the user wrote untyped params: `arr.forEach(n => f(n))` — `n` typed by callee.
	// IMPORTANT: only param types are contextually inferred. Return type is still inferred
	// from body, because contextual return types may be generic (`() => T`) and would shadow
	// the concrete inference from the body that downstream passes (lambda lifting) rely on.
	let ctxParamTypes: readonly Unowned<Type>[] = [];
	const fnExpected = functionSlotOf(expectedType);
	if (fnExpected != null) ctxParamTypes = fnExpected.typeChildren;

	// Body's expected return type. Sources, in priority order:
	//   1. Explicit annotation on the arrow (`(): T => ...`)
	//   2. Bug G — contextual fallback from caller's expectedType when concrete
	//   3. None (null) — body inference drives the result
	// Var stays named `explicitReturnType` for historical reasons; treat it as
	// "body-expected return" past this point (drives ReturnStmt check via
	// ctx.currentFunction.symType.typeReturn at line ~4297 below).
	let explicitReturnType: Type = null as unknown as Type;
	const predicate = predicateReturnOf(returnTypeAnnotation, ctx, fnNode.location.line, fnNode.location.column, fnNode.typeExpr);
	// Source 1: semProcAux parity — annotation takes precedence.
	if (predicate != null) {
		explicitReturnType = predicate.returnType;
	} else if (returnTypeAnnotation != "" && returnTypeAnnotation != "void") {
		const at = writtenAt(fnNode.typeExpr, fnNode.location);
		explicitReturnType = resolveReturnAnnotation(returnTypeAnnotation, ctx, at.line, at.column, fnNode.typeExpr);
	}
	// Source 2: Bug G — contextual return-type fallback. When the user writes
	// neither an explicit annotation nor `: void`, and the call site
	// (expectedType) gives us a CONCRETE function type with a fully-resolved
	// return type (no GenericParam children), use that as the body's expected
	// type so calls like `Result.ok(42)` in a field of type
	// `() => Result<int32, string>` get BOTH generic args bound from context.
	// Without this, only T gets bound from the argument (`42` → int32) while
	// E is left as GenericParam("E"), producing a half-resolved
	// `Result<int32, E>` that the lifter copies into the lifted FunctionDecl.
	// Codegen then bails at `hasGenericParams(fnType)` in declarations.ms and
	// the body is silently dropped, surfacing as a link error against
	// `dollarfn_<scope>_N_`.
	//
	// Guard: only when expectedType.typeReturn is itself concrete. If the
	// caller is generic and passing `() => T`, body inference must still
	// produce the concrete T from the body — propagating GenericParam back
	// in would defeat that.
	//
	// Divergence note: TS-parity, not reference parity. The reference
	// uses the lambda's OWN return type for body check
	// and relies on overload resolution at the call site to bind generic
	// args. MS uses contextual typing here for symmetry with how param
	// types are inferred from expectedType just above.
	if (explicitReturnType == null && returnTypeAnnotation == ""
		&& fnExpected != null
		&& fnExpected.kind == TypeKind.Function
		&& fnExpected.typeReturn != null
		&& !isUnresolvedType(fnExpected.typeReturn)
		&& !holdsInferred(fnExpected.typeReturn)
		&& !hasGenericParams(fnExpected.typeReturn)) {
		explicitReturnType = isAsync && !isGenerator && promisesContext(fnExpected.typeReturn)
			? createPromise(fnExpected.typeReturn)
			: fnExpected.typeReturn;
	}

	const savedFunction = ctx.currentFunction;
	// Set explicit return type on function symbol BEFORE checking body, so return
	// statements can use it as expectedType (semProcAux parity: annotation propagates)
	const fnSymType = explicitReturnType != null ? createFunction([], [], explicitReturnType) : inferredType();
	const sym = makeSymbol(name, SymbolKind.Function, fnSymType, false);
	sym.declNode = fnNode;
	if (isAsync) setFlag(sym, SymbolFlag.Async);
	ctx.currentFunction = sym;
	const restAt = restParamIndex(params);
	const boundNames = bindContainerNames(ctx, restAt >= 0 ? withoutRestMark(params) : params, body);
	const savedCtorExits = ctx.ctorExits;
	ctx.ctorExits = null;
	const invoked = ctx.calleeExpr == fnNode;
	const scratch = scratchOf(ctx);
	const held = !invoked && scratch.ownInitializers.length > 0 && heldByOwnInitializer(ctx, fnNode);
	openScope(ctx.table, ScopeKind.Function);
	if (invoked) scratch.invokedScopes.push(ctx.table.current);
	if (held) scratch.heldScopes.push(ctx.table.current);
	const savedBoundary = ctx.readonlyBoundary;
	if (ctx.pendingSpawnThunk || isSendableFunction(fnExpected)) {
		ctx.pendingSpawnThunk = false;
		ctx.readonlyBoundary = ctx.table.current;
	}
	const suspends = isAsync || isGenerator;
	const paramSyms: Symbol[] = [];
	const paramValueTypes: Type[] = [];
	let pi = 0;
	for (const p of params) {
		let pType = inferredType();
		if (pi < paramTypes.length && paramTypes[pi] != "") {
			const operand = operandAt(fnNode.typeExprs, pi);
			const at = writtenAt(operand, paramLocs != null && pi < paramLocs.length && paramLocs[pi] != null ? paramLocs[pi] : fnNode.location);
			pType = annotatedType(paramTypes[pi], operand, ctx, at.line, at.column);
		} else if (ctxParamTypes != null && pi < ctxParamTypes.length && ctxParamTypes[pi] != null) {
			// Contextual fallback: untyped param inherits expected param type
			pType = ctxParamTypes[pi];
		}
		if (defaults != null && pi < defaults.length && defaults[pi] != null) pType = checkAnonymousDefault(ctx, defaults, pi, p, pType);
		paramValueTypes.push(pType);
		const paramName = pi == restAt ? p.slice(3, p.length) : p;
		const paramSym = paramSymbol(ctx, body, pi, paramName, SymbolKind.Parameter, pType);
		if (paramLocs != null && pi < paramLocs.length && paramLocs[pi] != null) {
			paramSym.location = paramLocs[pi];
		}
		paramSyms.push(paramSym);
		defineSymbol(ctx.table, paramSym);
		if (paramLocs != null && pi < paramLocs.length && paramLocs[pi] != null) {
			sgRecordSym(ctx, paramLocs[pi].line, paramLocs[pi].column,
				paramLocs[pi].column + p.length,
				paramSym, pType, SymbolKind.Parameter, p, "", true);
		}
		pi += 1;
	}
	fnNode.paramSyms = paramSyms;
	const modeTypes: Type[] = [];
	for (const vt of paramValueTypes) modeTypes.push(vt);
	wrapModifierTypes(fnFlags, modeTypes);
	for (let si = 0; si < paramSyms.length; si += 1) {
		if (modeTypes[si].kind == TypeKind.Sink && paramValueTypes[si].kind != TypeKind.Sink) setFlag(paramSyms[si], SymbolFlag.Sink);
		if (modeTypes[si].kind == TypeKind.Var && paramValueTypes[si].kind != TypeKind.Var) paramSyms[si].symbolType = modeTypes[si];
	}
	if (body.kind == NodeKind.BlockStmt) {
		callCheckStmt(ctx, body);
		if (explicitReturnType != null) {
			refuseFallingOffEnd(ctx, name, body, explicitReturnType, isAsync, isGenerator, fnNode.location);
		}
	} else {
		let bodyExpected = explicitReturnType;
		if (isAsync && bodyExpected != null) bodyExpected = asyncBodyType(bodyExpected);
		const hoistMark = ctx.pendingHoisted.length;
		const prevStmtPos = ctx.stmtPosExpr;
		if (returnTypeAnnotation == "void" && body.kind == NodeKind.ConditionalExpr) ctx.stmtPosExpr = body;
		checkExpr(ctx, body, bodyExpected);
		ctx.stmtPosExpr = prevStmtPos;
		if (bodyExpected == null) refuseUninstantiatedGenericValue(ctx, body);
		const bodySlot = functionSlotOf(bodyExpected);
		if (bodySlot == null || hasGenericParams(bodySlot)) refuseGenericRoutineBinding(ctx, body, "the arrow's return type");
		let result = body;
		if (fnNode.kind == NodeKind.ArrowFunction && returnsFromAsyncBody(ctx)) {
			result = awaitReturnedThenable(ctx, awaitReturnedPromise(ctx, body, bodyExpected));
			(fnNode.data as ArrowFunctionData).arrowBody = result;
		}
		const exprType = result.nodeType;
		if (ctx.inferredReturn.kind == TypeKind.Inferred && exprType != null) {
			ctx.inferredReturn = exprType;
		}
		const temps = takeDefaultArgTemps(ctx, hoistMark);
		if (temps.length > 0) bodyIntoBlock(result, temps);
	}
	if (suspends) refuseUsedSuspendingViewParams(ctx, paramSyms, paramValueTypes, paramLocs, fnNode.location);
	if (held) scratch.heldScopes.pop();
	if (invoked) scratch.invokedScopes.pop();
	closeScope(ctx.table);
	releaseNames(ctx, boundNames);
	ctx.readonlyBoundary = savedBoundary;
	ctx.ctorExits = savedCtorExits;
	ctx.currentFunction = savedFunction;

	const inferredRet = explicitReturnType == null && returnTypeAnnotation == "" && isGenerator
		? settleYields(ctx, name, fnNode.location, fnFlags)
		: closureStorageType(ctx.inferredReturn);
	if (body.kind == NodeKind.BlockStmt && explicitReturnType == null && returnTypeAnnotation == "" && !isUnresolvedType(inferredRet)) {
		refuseFallingOffEnd(ctx, name, body, inferredRet, false, isGenerator, fnNode.location);
	}
	for (const rs of ctx.inferredReturnStmts) {
		const rsd = rs.data as ReturnStmtData;
		if (rsd.argument != null) rsd.argument = fitJoinedBranch(ctx, rsd.argument, inferredRet);
	}
	for (const t of ctx.inferredReturnTries) checkPropagatedErrorAgainst(ctx, t, ctx.inferredReturn.kind == TypeKind.Inferred ? voidType() : inferredRet, name);
	attachAsyncGeneratorDriver(ctx, body, explicitReturnType ?? inferredRet, fnFlags, fnNode.location);
	ctx.inferredReturn = savedReturn;
	ctx.inferredReturnStmts = savedReturnStmts;
	ctx.inferredReturnTries = savedReturnTries;

	const types: Type[] = paramValueTypes.slice(0, paramValueTypes.length);
	wrapModifierTypes(fnFlags, types);
	// Explicit return type annotation takes precedence over inferred (semProcAux parity).
	// This ensures Result<Node, string> gets concrete types, not GenericParam("T") from
	// inference of Result.err() which can't determine T without context.
	//
	// Use `createClosureType` (callConv = CcClosure) — Arrow/FunctionExpr in
	// expression position are *value-form* function literals: the runtime
	// representation is a closure pair {fn, env} (msClosure), not a raw
	// function pointer. Without the CcClosure flag, a downstream
	// `const cb = () => ...; cb()` call site reads the variable's Function
	// type with callConv=CcDefault, the checker's "is this a closure call?"
	// check (line ~1971) bails out, codegen emits a direct call against the
	// msClosure struct, and C rejects it with "called object type 'msClosure'
	// is not a function or function pointer". `fitNode`'s named-fn → closure
	// auto-wrap only fires for Identifier callees with SymbolKind.Function,
	// so it doesn't catch this case for inline expression-form functions.
	const asyncSpelling = name == "<arrow>" ? "async " : "async function";
	if (returnTypeAnnotation == "void") refuseBareAsyncReturn(ctx, routine, voidType(), true, name, asyncSpelling, body.location);
	if (explicitReturnType != null) {
		if (returnTypeAnnotation != "") refuseBareAsyncReturn(ctx, routine, explicitReturnType, true, name, asyncSpelling, body.location);
		const closure = createClosureType(types, params, explicitReturnType);
		if (predicate != null) closure.typeExtra = predicate.sentinel;
		return closure;
	}
	if (returnTypeAnnotation == "void") {
		return createClosureType(types, params, isAsync ? createPromise(voidType()) : voidType());
	}
	if (!isUnresolvedType(inferredRet)) {
		if (isAsync && !isGenerator && isAwaitable(inferredRet)) refuseReturnedPromise(ctx, name == "<arrow>" ? "an async arrow function" : "an async function expression", inferredRet, body.location);
		const retT = isAsync && !isGenerator && !isAwaitable(inferredRet) ? createPromise(inferredRet) : inferredRet;
		return createClosureType(types, params, retT);
	}
	return createClosureType(types, params, isAsync ? createPromise(voidType()) : voidType());
}

function promisesContext(contextReturn: Type): boolean {
	return contextReturn.kind != TypeKind.Void && !isUnknownType(contextReturn) && !isAwaitable(contextReturn);
}

export function refuseReturnedPromise(ctx: CheckerContext, what: string, returned: Type, at: SourceLocation): void {
	addError(ctx, `${what} returns '${typeDisplayName(returned)}' from its body, which makes a promise of a promise and is refused: write 'return await ...' so it returns the value`, at.line, at.column);
}

// TS-parity arity subsumption for LITERAL lambdas: a written arrow may declare
// FEWER params than the fn-typed slot it flows into (`fire(() => {...})` where
// fire: (h: (e: Ev) => void) => void). The reference rejects this (NIM-REF
// CK-38) — DIVERGE-INTENTIONAL for TS semantics,
// literals only. Without padding the literal keeps its own short type, no
// conversion is ever materialized, and the C call site casts fn to the
// DECLARED slot signature (fnSlotReprMismatch invariant) → ABI mismatch,
// garbage frame, double-free in by-value struct destructors (bug118).
// Pad the literal's OWN param list with synthetic names left un-annotated so
// the ctxParamTypes fallback in checkAnonymousFunction types them from the
// formal — scope, lifter and codegen then all see the slot's full signature.
// Fn VALUES keep the strict isFunctionAssignable relation — loud mismatch.
// Only concrete tails pad: a generic/unresolved extra formal leaves the
// literal untouched (ec38c20 family — never bake half-resolved types).
function padLiteralParams(params: string[], paramTypes: string[], node: Node, expectedType: Type | null): void {
	const fnExpected = functionSlotOf(expectedType);
	if (fnExpected == null || params.length >= fnExpected.typeChildren.length) return;
	let i = params.length;
	while (i < fnExpected.typeChildren.length) {
		const pt = fnExpected.typeChildren[i];
		if (pt == null || hasGenericParams(pt) || holdsInferred(pt)) return;
		i += 1;
	}
	while (paramTypes.length < params.length) {
		paramTypes.push("");
	}
	i = params.length;
	while (i < fnExpected.typeChildren.length) {
		params.push("__msPad" + String(i));
		paramTypes.push("");
		if (node.paramLocations != null) {
			node.paramLocations.push(node.location);
		}
		i += 1;
	}
}

export function checkDefaultInParamScope(ctx: CheckerContext, defaults: Node[], at: int32, param: string, paramType: Type): Type {
	const def = defaults[at];
	if (paramType == null || hasGenericParams(paramType) || ctx.inGenericContext > 0) return paramType;
	const typedByDefault = paramType.kind == TypeKind.Inferred;
	const hoistMark = ctx.pendingHoisted.length;
	const source = cloneNodeForCheck(def);
	checkExpr(ctx, def, typedByDefault ? null : paramType);
	let slot = paramType;
	let checked = def;
	if (!typedByDefault) {
		if (def.nodeType != null) checked = fitNode(ctx, def, paramType, def.nodeType);
	} else if (refuseGenericRoutineBinding(ctx, def, `parameter '${param}'`)) {
		slot = errorType();
	} else if (def.nodeType != null && !isUnresolvedType(def.nodeType)) {
		const stored = storedTypeOfNullRead(def, def.nodeType, def.nodeType);
		slot = closureStorageType(stored);
		if (holdsInferred(slot)) {
			addError(ctx, `cannot infer the type of parameter '${param}' from its default — annotate the parameter`, def.location.line, def.location.column);
			slot = errorType();
		} else if (slot != stored) {
			checked = fitNode(ctx, def, slot, stored);
		}
	}
	const declared = defaultsOf(ctx);
	noteDefaultSource(declared, checked, source);
	ctx.pendingHoisted.shrink(hoistMark);
	noteDefaultCheckedAtDeclaration(declared, def);
	noteDefaultCheckedAtDeclaration(declared, checked);
	defaults[at] = checked;
	return slot;
}

// `x?: T` parses to a null default, so it counts as defaulted here.
function firstOfDefaultTail(defaults: Node[] | null, count: int32): int32 {
	if (defaults == null) return count;
	let first = defaults.length < count ? defaults.length : count;
	if (first < count) return count;
	while (first > 0 && defaults[first - 1] != null) first -= 1;
	return first;
}

export function carryDefaults(ctx: CheckerContext, fnType: Type, name: string, defaults: Node[] | null): void {
	if (fnType.kind != TypeKind.Function) return;
	const optionalFrom = firstOfDefaultTail(defaults, fnType.typeChildren.length);
	if (optionalFrom >= fnType.typeChildren.length) return;
	setMinArity(fnType, optionalFrom);
	const routine = makeSymbol(name, SymbolKind.Function, fnType, false);
	setFlag(routine, SymbolFlag.Anon);
	routine.modulePath = ctx.modulePath;
	routine.defaultParams = backEdges(defaults!);
	fnType.defaultsFrom = routine;
}

function checkAnonymousDefault(ctx: CheckerContext, defaults: Node[], at: int32, param: string, paramType: Type): Type {
	let slot = paramType;
	if (isUnresolvedType(paramType) && ctx.inGenericContext > 0) {
		const hoistMark = ctx.pendingHoisted.length;
		checkExpr(ctx, defaults[at], null);
		ctx.pendingHoisted.shrink(hoistMark);
	} else {
		slot = checkDefaultInParamScope(ctx, defaults, at, param, paramType);
	}
	refuseCapturedDefaultRead(ctx, defaults[at], param, ctx.table.current);
	return slot;
}

// A default is filled at each call in the module scope of the function that declares it, so a
// default that reads a local of an enclosing function or block would find no such local there.
function refuseCapturedDefaultRead(ctx: CheckerContext, def: Node, param: string, fnScope: Scope): void {
	const sym = def.resolvedSym;
	if (sym != null && def.kind != NodeKind.MemberExpr) {
		const holder = scopeHolding(ctx.table, sym);
		if (holder != null && holder != fnScope && holder.scopeKind != ScopeKind.Module && holder.scopeKind != ScopeKind.Global) {
			const what = def.kind == NodeKind.Identifier ? `'${(def.data as IdentifierData).name}'` : "'this'";
			addError(ctx, `the default of parameter '${param}' reads ${what}, a local of an enclosing scope: an arrow or function expression fills its defaults at each call, where that local is not in scope; pass it as an argument, or declare it at module level`, def.location.line, def.location.column);
			return;
		}
	}
	forEachChild(def, (child: Node): void => { refuseCapturedDefaultRead(ctx, child, param, fnScope); });
}

function restParamIndex(params: string[]): int32 {
	const last = params.length - 1;
	return last >= 0 && params[last].length > 3 && params[last].slice(0, 3) == "..." ? last : -1;
}

function withoutRestMark(params: string[]): string[] {
	const names = params.slice(0, params.length);
	names[names.length - 1] = names[names.length - 1].slice(3, names[names.length - 1].length);
	return names;
}

function checkArrowExpr(ctx: CheckerContext, node: Node, expectedType: Type | null): Type {
	const d = node.data as ArrowFunctionData;
	resolveTypeExpr(node.typeExpr, ctx);
	resolveTypeExprs(node.typeExprs, ctx);
	padLiteralParams(d.arrowParams, d.arrowParamTypes, node, expectedType);
	const fnType = checkAnonymousFunction(ctx, "<arrow>", d.arrowParams, d.arrowParamTypes, d.arrowBody, node.paramLocations!, d.arrowReturnType, expectedType, d.arrowFlags, node, d.arrowDefaults);
	carryDefaults(ctx, fnType, "<arrow>", d.arrowDefaults);
	// The implicit return of an expression body is a fit position like any
	// ReturnStmt (checkReturnStmt:1229) — reseat the body through fitNode so
	// no coercion (Maybe wrap, closure wrap) is forgotten.
	if (d.arrowBody != null && d.arrowBody.kind != NodeKind.BlockStmt
		&& fnType.typeReturn != null && !isUnresolvedType(fnType.typeReturn)) {
		let returnExpected = fnType.typeReturn;
		if (routineFlagSet(d.arrowFlags).has(RoutineFlag.Async)) returnExpected = asyncBodyType(returnExpected);
		if (returnExpected.kind != TypeKind.Void) d.arrowBody = fitNode(ctx, d.arrowBody, returnExpected, d.arrowBody.nodeType);
	}
	return fnType;
}

export function insideObjectLiteralFunction(ctx: CheckerContext): boolean {
	return scratchOf(ctx).literalFunctionsOpen > 0;
}

function checkFuncExpr(ctx: CheckerContext, node: Node, expectedType: Type | null): Type {
	const d = node.data as FunctionExprData;
	resolveTypeExpr(node.typeExpr, ctx);
	resolveTypeExprs(node.typeExprs, ctx);
	padLiteralParams(d.funcExprParams, d.funcExprParamTypes, node, expectedType);
	const scratch = scratchOf(ctx);
	const inLiteral = scratch.objectLiteralsOpen > 0;
	if (inLiteral) scratch.literalFunctionsOpen += 1;
	const fnType = checkAnonymousFunction(ctx, "(anon)", d.funcExprParams, d.funcExprParamTypes, d.funcExprBody, node.paramLocations!, d.funcExprReturnType, expectedType, d.funcExprFlags, node, d.funcExprDefaults);
	if (inLiteral) scratch.literalFunctionsOpen -= 1;
	carryDefaults(ctx, fnType, "(anon)", d.funcExprDefaults);
	return fnType;
}

// ===== @emit Backtick Interpolation (reference emit processing parity) =====
// Scans a single string arg for `identifier` patterns, splits into multiple args:
// string literals for raw text, Identifier nodes for resolved symbols.


function processEmitInterpolation(ctx: CheckerContext, node: Node): void {
	const md = node.data as MacroInvocationData;
	if (md.macroArgs.length != 1) return;
	const arg = md.macroArgs[0];

	// Template literal form: @emit(`foo ${bar} baz`) — desugared to BinaryExpr(+) chain
	if (arg.kind == NodeKind.BinaryExpr) {
		const parts = collectConcatParts(arg);
		// Filter empty string literals (from template coercion prefix "" + ...)
		const newArgs: Node[] = [];
		for (const p of parts) {
			if (p.kind == NodeKind.StringLiteral && (p.data as StringLiteralData).value == "") continue;
			newArgs.push(p);
		}
		if (newArgs.length > 0) { md.macroArgs = newArgs; }
		return;
	}

	if (arg.kind != NodeKind.StringLiteral) return;
	const sd = arg.data as StringLiteralData;
	const str = sd.value;

	// Quick check: any backticks?
	if (findChar(str, "`") < 0) return;

	// Parse backtick-delimited identifiers (reference pattern: `identifier`)
	const newArgs: Node[] = [];
	const line = node.location.line;
	let a = 0;
	while (a < str.byteLength) {
		let b = a;
		// Find next backtick
		while (b < str.byteLength && str.charAt(b) != "`") {
			b = b + 1;
		}
		// Emit raw text before backtick
		if (b > a) {
			const sub = str.slice(a, b);
			const strNode = createNode(NodeKind.StringLiteral, { value: sub },
				createToken(TokenKind.String, sub, line));
			strNode.nodeType = stringType();
			newArgs.push(strNode);
		}
		if (b >= str.byteLength) break;
		// Find closing backtick
		let c = b + 1;
		while (c < str.byteLength && str.charAt(c) != "`") {
			c = c + 1;
		}
		if (c >= str.byteLength) {
			// Unterminated backtick — emit identifier text without the backtick (reference: substr(str, b+1))
			const rest = str.slice(b + 1, str.byteLength);
			if (rest.byteLength > 0) {
				const restNode = createNode(NodeKind.StringLiteral, { value: rest },
					createToken(TokenKind.String, rest, line));
				restNode.nodeType = stringType();
				newArgs.push(restNode);
			}
			break;
		}
		// Extract identifier between backticks
		const ident = str.slice(b + 1, c);
		if (ident.length > 0) {
			const sym = lookupSymbol(ctx.table, ident);
			if (sym != null) {
				const idNode = createNode(NodeKind.Identifier, { name: ident },
					createToken(TokenKind.Ident, ident, line));
				idNode.resolvedSym = sym;
				idNode.nodeType = sym.symbolType;
				newArgs.push(idNode);
			} else {
				// Unknown symbol — keep as string literal (reference behavior)
				const strNode = createNode(NodeKind.StringLiteral, { value: ident },
					createToken(TokenKind.String, ident, line));
				strNode.nodeType = stringType();
				newArgs.push(strNode);
			}
		} else {
			// Empty backticks `` — emit single backtick (reference parity: $marker)
			const btNode = createNode(NodeKind.StringLiteral, { value: "`" },
				createToken(TokenKind.String, "`", line));
			btNode.nodeType = stringType();
			newArgs.push(btNode);
		}
		a = c + 1;
	}
	// Replace macroArgs with the interpolated args
	md.macroArgs = newArgs;
}

// ===== Actor Isolation Helpers =====


// ===== Actor Sendable Checker =====
// Enforces safe data transfer at actor method boundaries.
// Reuses: isPrimitiveKind, isStructType, SymbolFlag.Mutable, NodeKind.MoveExpr.




// ===== Spawn Borrow Checker =====
// Detects mutable variable captures in spawn closures — borrowed captures may dangle.



// ===== Actor Spawn Thunk Rules (PARALOCK Phase 6: S1/E61, S3/E62) =====
// Inside an actor method, a spawn thunk may borrow `this.f` read-only.
// Bare `this` / `this.<method>` re-enter a suspended actor (S1); writes
// rooted at `this` mutate frozen state (S3, deep — Pony box semantics).
// Descends into nested closures (same `this`); skips nested spawn thunks
// (each spawn call runs its own checkSpawnCaptures).









// ===== JSON Typed Specialization (reference-aligned: generate + check during sem) =====

import { clearCheckerState, instantiateClassConstructor, literalFieldInitializer, instantiateParentClass, declaresUserHook, lookupInstanceHook } from "./instantiate";
import { collectHint, readSignatureReturn, iterateSpreadSource, adoptExpansionResult, anyArgIsParametric, invokedMacroSym, isDirectiveInvocation, macroDeclOf, checkCallExpr, checkDiscriminatedConstruction, rearmLiteralForRecheck, checkJsxConsumed, checkMacroArgs, checkMatchExpr, checkMemberExpr, checkNewExpr, checkTryExpr, engineNodeHasVirtualKey, engineNodeVirtualKeyType, foldComptimeNodeAliasArgs, macroDepthExceeded, resolveCalleeIdent, inheritContainerInfo, retypeEmptyArrayBranch, unwrapSpliceManyAtExpr, isHoistingSplice, bindRefsToHoistedPrefix, checkPropagatedErrorAgainst, markNamesUsed, keepFoldedType, keepComptimeNominalType, isNominalLiteralType, takeDefaultArgTemps, adoptAwaitedThenable, adoptAwaitedValue, awaitReturnedThenable, refuseUnhashableKey, declaresField } from "./callResolve";

function bodyIntoBlock(body: Node, temps: Node[]): void {
	const value = createNodeAt(NodeKind.Identifier, { name: "" }, body.location);
	value.kind = body.kind;
	value.data = body.data;
	value.nodeType = body.nodeType;
	value.resolvedSym = body.resolvedSym;
	value.flags = body.flags;
	value.variantSlot = body.variantSlot;
	value.typeArg = body.typeArg;
	value.typeExprs = body.typeExprs;
	value.typeExpr = body.typeExpr;
	value.flowNode = body.flowNode;
	const valueless = body.nodeType == null || body.nodeType.kind == TypeKind.Void || body.nodeType.kind == TypeKind.Never;
	const last = valueless
		? createNodeAt(NodeKind.ExprStmt, { expr: value }, body.location)
		: createNodeAt(NodeKind.ReturnStmt, { argument: value }, body.location);
	const stmts: Node[] = [];
	for (const t of temps) stmts.push(t);
	stmts.push(last);
	body.kind = NodeKind.BlockStmt;
	body.data = { statements: stmts } as BlockStmtData;
	body.nodeType = null;
	body.resolvedSym = null;
	body.typeArg = "";
	body.typeExprs = null;
	body.typeExpr = null;
	body.flowNode = null;
}




function checkedDistinctBase(srcType: Type, targetType: Type): Type | null {
	const held = skipModifier(targetType) ?? targetType;
	if (distinctBody(held) == null) return null;
	const base = peelDistinct(held);
	return base != null && (objectConversion(srcType, base) == ObjConv.Checked || (isLiteralSet(base) && assertionNarrows(srcType, base))) ? base : null;
}

function unionSliceMember(srcType: Type, member: Type): Type | null {
	if (tagUnionMemberSlot(srcType, member) >= 0 || objectPathHolders(srcType, member).length > 0) return member;
	const base = distinctClassBase(member);
	return base != null && (tagUnionMemberSlot(srcType, base) >= 0 || objectPathHolders(srcType, base).length > 0) ? base : null;
}

function distinctClassBase(t: Type): Type | null {
	const held = skipModifier(t) ?? t;
	const base = distinctBody(held) != null ? peelDistinct(held) : null;
	return base != null && base.kind == TypeKind.Ref && runtimeClassSym(base.typeReturn) != null ? base : null;
}

function distinctClassFromValue(srcType: Type, targetType: Type): boolean {
	if (distinctClassBase(targetType) == null) return false;
	const bare = skipModifier(srcType) ?? srcType;
	const body = bare.kind == TypeKind.Ref && bare.typeReturn != null ? bare.typeReturn : bare;
	return isNumeric(body) || isNotAnObject(body.kind);
}

function isNotAnObject(kind: TypeKind): boolean {
	return match (kind) {
		TypeKind.String | TypeKind.Boolean | TypeKind.Char | TypeKind.Array | TypeKind.SizedArray
			| TypeKind.Span | TypeKind.Function | TypeKind.Tuple | TypeKind.CString | TypeKind.Enum | TypeKind.StringLiteral | TypeKind.EnumLiteral
			| TypeKind.BooleanLiteral | TypeKind.NumberLiteral | TypeKind.BigInt | TypeKind.Set => true,
		_ => false,
	};
}

// `x as U` takes the base conversion whenever the two types overlap in either direction once
// every distinct layer is peeled (TS comparability; a numeric, text, boolean, function or pointer
// pair also converts), and only otherwise reads a converter or valueOf.
function holdsJsKept(t: Type): boolean {
	const bare = withoutNullMember(skipModifier(t) ?? t);
	return isJsKeptFunction(bare) || (bare.kind == TypeKind.GenericInstance && bare.typeExtra != null && bare.typeExtra.sym != null && bare.typeExtra.sym.builtinKind == BuiltinKind.JsFunction);
}

function jsKeptCastRefused(ctx: CheckerContext, src: Type, target: Type): boolean {
	if (!holdsJsKept(src) && !holdsJsKept(target)) return false;
	const fn = ctx.currentFunction != null ? (ctx.currentFunction.instantiatedFrom ?? ctx.currentFunction) : null;
	const owner = fn != null ? fn.staticOwner : null;
	return owner == null || owner.builtinKind != BuiltinKind.JsFunction || owner.modulePath == "" || fn == null || fn.modulePath != owner.modulePath;
}

function castHolds(src: Type, target: Type): boolean {
	if (hasGenericParams(src) || hasGenericParams(target) || isUnresolvedType(src) || isUnresolvedType(target)
		|| isUnknownType(src) || isUnknownType(target)) return true;
	if (slotTakesValue(src, target)) return true;
	const from: Type[] = [];
	const to: Type[] = [];
	castLeaves(src, from, 0);
	castLeaves(target, to, 0);
	const functionTarget = (skipModifier(target) ?? target).kind == TypeKind.Function;
	for (const a of from) {
		for (const b of to) {
			if (leavesOverlap(a, b, functionTarget)) return true;
		}
	}
	return false;
}

function castLeaves(t: Type | null, out: Type[], depth: int32): void {
	if (t == null) return;
	const bare = withoutReadonlyView(skipModifier(t) ?? t);
	if (depth > PEEL_MAX_DEPTH) { out.push(bare); return; }
	if (isMaybeType(bare) && bare.typeReturn != null) {
		castLeaves(bare.typeReturn, out, depth + 1);
		out.push(nullType());
		return;
	}
	if (bare.kind == TypeKind.Union && bare.typeChildren != null) {
		for (const member of bare.typeChildren) castLeaves(member, out, depth + 1);
		return;
	}
	const body = distinctBody(bare);
	if (body != null) { castLeaves(body, out, depth + 1); return; }
	out.push(peelTransparentInstance(bare));
}

enum CastClass { Other, Number, Text, Truth, Function, Pointer, List }

function castClass(t: Type): CastClass {
	const k = t.kind;
	if (isNumeric(widenNumberLiteralType(t)) || k == TypeKind.Enum || k == TypeKind.EnumLiteral || k == TypeKind.Char || k == TypeKind.BigInt) return CastClass.Number;
	if (isStringLike(t) || k == TypeKind.CString) return CastClass.Text;
	if (k == TypeKind.Boolean || k == TypeKind.BooleanLiteral) return CastClass.Truth;
	if (isFunctionKind(t)) return CastClass.Function;
	if (k == TypeKind.Ptr) return CastClass.Pointer;
	if (isArrayShaped(t) || k == TypeKind.Span) return CastClass.List;
	return CastClass.Other;
}

function leavesOverlap(a: Type, b: Type, functionTarget: boolean): boolean {
	if (a.kind == TypeKind.Null || b.kind == TypeKind.Null) return a.kind == b.kind;
	if (isAssignable(a, b) || isAssignable(b, a) || viewsAsInterface(a, b) || viewsAsInterface(b, a)) return true;
	const ca = castClass(a);
	return ca != CastClass.Other && ca == castClass(b) && (ca != CastClass.Function || functionTarget);
}

function interfaceOf(t: Type): Type | null {
	const bare = skipModifier(t) ?? t;
	const body = viewedObject(bare);
	return bare.kind == TypeKind.Ref && body != null && runtimeClassSym(body) == null ? body : null;
}

function viewsAsInterface(source: Type, target: Type): boolean {
	return interfaceOf(target) != null && viewedObjectBody(source) != null;
}

// The kinds whose overlap is certain: a cast between two of them that share none is refused
// as TS refuses it, and any other kind leaves the decision to the conversions below.
enum PlainKind { Unknown, Number, Text, Truth, List, Routine, Null, Instance }

function plainKind(t: Type): PlainKind {
	const k = t.kind;
	if (k == TypeKind.Null) return PlainKind.Null;
	if (isNumeric(widenNumberLiteralType(t))) return PlainKind.Number;
	if (k == TypeKind.String || k == TypeKind.StringLiteral) return PlainKind.Text;
	if (k == TypeKind.Boolean || k == TypeKind.BooleanLiteral) return PlainKind.Truth;
	if (isArrayShaped(t)) return PlainKind.List;
	if (isFunctionKind(t)) return PlainKind.Routine;
	if (k == TypeKind.Ref && runtimeClassSym(t.typeReturn) != null) return PlainKind.Instance;
	return PlainKind.Unknown;
}

function disjointCastReason(src: Type, target: Type, operand: Node): string {
	if (distinctClassBase(target) != null) return "";
	const from: Type[] = [];
	const to: Type[] = [];
	castLeaves(src, from, 0);
	castLeaves(target, to, 0);
	let fromValue: Type | null = null;
	let toValue: Type | null = null;
	for (const a of from) {
		const ka = plainKind(a);
		if (ka == PlainKind.Unknown) return "";
		if (fromValue == null && ka != PlainKind.Null) fromValue = a;
		for (const b of to) {
			const kb = plainKind(b);
			if (kb == PlainKind.Unknown || ka == kb) return "";
			if ((ka == PlainKind.Instance && kb == PlainKind.Null) || (ka == PlainKind.Null && kb == PlainKind.Instance)) return "";
		}
	}
	for (const b of to) {
		if (toValue == null && plainKind(b) != PlainKind.Null) toValue = b;
	}
	if (fromValue == null || toValue == null) return "";
	const scalar = scalarConversionReason(fromValue, toValue);
	if (scalar != "") return scalar;
	if (plainKind(fromValue) == PlainKind.Routine) {
		const name = lvalueText(operand);
		return name == "…" ? "a function is not a " + typeDisplayName(toValue) + "; call it to use its result"
			: "'" + name + "' is a function, not a " + typeDisplayName(toValue) + "; call it (" + name + "()) to use its result";
	}
	if (plainKind(toValue) == PlainKind.Routine) return "only a function converts to a function type";
	if (plainKind(fromValue) == PlainKind.List) return "an array is not a " + typeDisplayName(toValue) + "; read an element or its length";
	if (plainKind(toValue) == PlainKind.List) return "only an array converts to an array; build one ([x])";
	if (plainKind(toValue) == PlainKind.Instance) return "only an instance of " + typeDisplayName(toValue) + " or of a class it extends converts to it; build one (new " + typeDisplayName(toValue) + "(...))";
	return "neither type overlaps the other";
}

// A distinct meets a union as its base does unless the union names one of its layers, so the
// union receives the base value exactly as the plain cast of the base would.
function baseLayerInUnion(src: Type, target: Type): Type | null {
	if (target.kind != TypeKind.Union && !isMaybeType(target)) return null;
	let cur = skipModifier(src) ?? src;
	let body = distinctBody(cur);
	if (body == null || unionNamesLayer(target, cur)) return null;
	let depth = 0;
	while (body != null && depth < PEEL_MAX_DEPTH) {
		cur = skipModifier(body) ?? body;
		body = distinctBody(cur);
		if (body != null && unionNamesLayer(target, cur)) return cur;
		depth += 1;
	}
	return cur;
}

function unionNamesLayer(target: Type, layer: Type): boolean {
	const members = isMaybeType(target) && target.typeReturn != null ? [target.typeReturn] : target.typeChildren;
	if (members == null) return false;
	for (const member of members) {
		if (sameType(member, layer)) return true;
	}
	return false;
}

function peelDistinct(t: Type | null): Type | null {
	let s = skipModifier(t) ?? t;
	let depth = 0;
	let body = distinctBody(s);
	while (s != null && body != null && depth < 16) {
		s = body;
		body = distinctBody(s);
		depth += 1;
	}
	return s;
}

function structBehindConversion(t: Type | null): Type | null {
	const s = peelDistinct(t);
	if (s != null && s.kind == TypeKind.GenericInstance && s.typeExtra != null && isValueStructDecl(unwrapRefBase(s.typeExtra))) return s;
	return s != null && s.kind == TypeKind.Struct ? s : null;
}

function isStructInstance(t: Type): boolean {
	return t.kind == TypeKind.GenericInstance;
}

function relatedStructInstances(source: Type, target: Type): boolean {
	if (sameType(source, target)) return true;
	if (isStructInstance(source) && isStructInstance(target)) {
		return source.typeExtra != null && target.typeExtra != null
			&& (hasGenericParams(source) || hasGenericParams(target))
			&& sameNominal(unwrapRefBase(source.typeExtra), unwrapRefBase(target.typeExtra));
	}
	const sourceBody = isStructInstance(source) ? source.typeReturn : source;
	const targetBody = isStructInstance(target) ? target.typeReturn : target;
	if (sourceBody == null || targetBody == null) return false;
	return (!isStructInstance(target) && valueStructBaseDepth(sourceBody, target) > 0)
		|| (!isStructInstance(source) && valueStructBaseDepth(targetBody, source) > 0);
}

function deferredSource(t: Type): boolean {
	return match (t.kind) {
		TypeKind.Error | TypeKind.Inferred | TypeKind.Pending | TypeKind.GenericParam | TypeKind.Unknown | TypeKind.Never => true,
		_ => hasGenericParams(t),
	};
}

function relatedStruct(source: Type, target: Type): boolean {
	if (isStructInstance(source) || isStructInstance(target)) return relatedStructInstances(source, target);
	return !isValueStructDecl(target) || sameNominal(source, target) || valueStructBaseDepth(source, target) > 0 || valueStructBaseDepth(target, source) > 0;
}

function conversionOperandBody(t: Type): Type {
	return (t.kind == TypeKind.Ref || isMaybeType(t)) && t.typeReturn != null ? t.typeReturn : t;
}

function refuseUnrelatedStructAs(ctx: CheckerContext, operand: Node, srcType: Type, targetType: Type, line: int32, column: int32): boolean {
	if (operand.kind == NodeKind.ObjectLiteral) return false;
	const target = structBehindConversion(conversionOperandBody(targetType));
	if (target == null) return false;
	const body = conversionOperandBody(srcType);
	if (body.kind == TypeKind.Null) return false;
	const members = body.kind == TypeKind.Union ? body.typeChildren : [body];
	for (const member of members) {
		const bare = conversionOperandBody(peelDistinct(member) ?? member);
		if (bare.kind == TypeKind.Null) continue;
		if (deferredSource(bare)) return false;
		const source = structBehindConversion(bare);
		if (source != null && relatedStruct(source, target)) return false;
	}
	const sole = structBehindConversion(body);
	if (!(isStructInstance(target) || isValueStructDecl(target))) return false;
	const reason = sole != null
		? ": a struct converts only to itself, a distinct of it, or a struct it extends"
		: ": only a struct, a distinct of it, or a struct it extends converts to a struct";
	addError(ctx, "cannot convert " + typeDisplayName(srcType) + " to " + typeDisplayName(targetType) + reason
		+ structConversionHelp(ctx, sole ?? body, target), line, column);
	return true;
}

function structConversionHelp(ctx: CheckerContext, source: Type, target: Type): string {
	const decl = isStructInstance(target) && target.typeExtra != null ? unwrapRefBase(target.typeExtra) : target;
	if (decl.sym != null && hiddenPrivateField(ctx, decl.sym, decl.typeNames) != "") {
		return " — " + decl.sym.name + " has private fields, so only the module that declares it builds one";
	}
	return " — build a " + typeDisplayName(target) + " from its fields, or declare a converter from " + typeDisplayName(source) + " to " + typeDisplayName(target);
}

// The conversions above are between related objects; any other conversion of a container
// holds only between equal types up to distinct (NIM-REF CK-121), because the container
// is read in place as the target.
function bareConversionType(t: Type): Type {
	let s: Type = withoutReadonlyView(skipModifier(t) ?? t);
	let depth = 0;
	while ((s.kind == TypeKind.Distinct || (s.kind == TypeKind.Ref && s.typeReturn != null && containerFamily(s.typeReturn) != 0))
		&& s.typeReturn != null && depth < 16) {
		s = withoutReadonlyView(s.typeReturn);
		depth += 1;
	}
	return s;
}

function containerFamily(t: Type): int32 {
	if (isResult(t)) return 5;
	if (nullablePayload(t) != null) return 6;
	if (instantiatesUnion(t)) return 7;
	return match (t.kind) {
		TypeKind.Array => 1,
		TypeKind.SizedArray => 2,
		TypeKind.Span => 3,
		TypeKind.Tuple => 4,
		_ => 0,
	};
}

function instantiatesUnion(t: Type): boolean {
	const declared = t.kind == TypeKind.GenericInstance ? peelToStructOrUnion(t.typeExtra) : null;
	return declared != null && declared.kind == TypeKind.Union;
}

function nullablePayload(t: Type): Type | null {
	if (isMaybeType(t)) return t.typeReturn;
	return t.kind == TypeKind.Union ? unwrapRefNullUnion(t) : null;
}

function containerParts(t: Type): readonly Unowned<Type>[] {
	if (isResult(t)) return [getResultOkType(t) ?? voidType(), getResultErrType(t) ?? voidType()];
	if (instantiatesUnion(t)) return t.typeChildren;
	const payload = nullablePayload(t);
	if (payload != null) return [payload];
	if (t.kind == TypeKind.Tuple) return t.typeChildren;
	return t.typeReturn != null ? [t.typeReturn] : [];
}

export function sameUpToDistinct(a: Type, b: Type): boolean {
	return firstUnequalPart(a, b).length == 0;
}

function firstUnequalPart(source: Type, target: Type): Type[] {
	const a = bareConversionType(source);
	const b = bareConversionType(target);
	const family = containerFamily(a);
	if (family == 0 || family != containerFamily(b)) return sameType(a, b) ? [] : [source, target];
	if ((family == 2 && a.typeValue != b.typeValue) || (family == 7 && !sameGenericBase(a, b))) return [source, target];
	const left = containerParts(a);
	const right = containerParts(b);
	if (left.length != right.length) return [source, target];
	if (family == 6 && (membersWithin(left[0], right[0]) || membersWithin(right[0], left[0]))) return [];
	for (let i = 0; i < left.length; i += 1) {
		const unequal = firstUnequalPart(left[i], right[i]);
		if (unequal.length > 0) return unequal;
	}
	return [];
}

// A nullable `as` between unions whose members one holds of the other narrows or widens the
// union by member, which builds the carrier and tests membership; it reads nothing in place.
function unionMembers(t: Type): readonly Unowned<Type>[] {
	return t.kind == TypeKind.Union ? t.typeChildren : [t];
}

function membersWithin(inner: Type, outer: Type): boolean {
	if (inner.kind != TypeKind.Union && outer.kind != TypeKind.Union) return false;
	const candidates = unionMembers(outer);
	for (const member of unionMembers(inner)) {
		let found = false;
		for (const candidate of candidates) {
			if (sameType(member, candidate) || sameType(literalBase(member), candidate)) { found = true; break; }
		}
		if (!found) return false;
	}
	return true;
}

function conversionAdvice(family: int32, to: string): string {
	return match (family) {
		4 => "build the other tuple from the elements, converting each",
		5 => "match on the Result and build the other one from its value or error",
		7 => "narrow it to its member and build the other one from that member's fields",
		6 => "test for null and convert the value: `x == null ? null : x as " + to + "`",
		_ => "convert each element instead: `.map((e) => e as " + to + ")`",
	};
}

function refuseContainerReinterpret(ctx: CheckerContext, operand: Node, srcType: Type, targetType: Type, line: int32, column: int32): boolean {
	if (operand.kind == NodeKind.ArrayLiteral || operand.kind == NodeKind.ObjectLiteral) return false;
	if (hasGenericParams(srcType) || hasGenericParams(targetType)) return false;
	const source = bareConversionType(srcType);
	const target = bareConversionType(targetType);
	const family = containerFamily(source);
	if (family == 0 || family == 3 || family != containerFamily(target) || (family == 7 && !sameGenericBase(source, target))) return false;
	if (family == 6 && (objectConversion(srcType, targetType) != ObjConv.None || objectConversion(targetType, srcType) != ObjConv.None)) return false;
	const unequal = firstUnequalPart(source, target);
	if (unequal.length == 0) return false;
	const from = typeDisplayName(unequal[0]);
	const to = typeDisplayName(unequal[1]);
	const whole = unequal[0] == source;
	addError(ctx, "cannot convert " + typeDisplayName(srcType) + " to " + typeDisplayName(targetType)
		+ (whole ? ": they differ in shape, and" : ": it holds " + from + " where " + typeDisplayName(targetType) + " holds " + to + ", and")
		+ " as reads the container in place as the other type — "
		+ conversionAdvice(family, to),
		line, column);
	return true;
}

function carriesUnionTag(t: Type): boolean {
	const bare = isMaybeType(t) && t.typeReturn != null ? t.typeReturn : t;
	return isTagCarriedUnion(bare) && unwrapRefNullUnion(bare) == null;
}

function refuseUnionReinterpretAs(ctx: CheckerContext, converted: Node, operand: Node, srcType: Type, targetType: Type, line: int32, column: int32): boolean {
	if (converted != operand || sameType(srcType, targetType) || !carriesUnionTag(targetType)) return false;
	if (!carriesUnionTag(srcType) && unwrapRefNullUnion(srcType) == null) return false;
	addError(ctx, "cannot convert " + typeDisplayName(srcType) + " to " + typeDisplayName(targetType) + ": no conversion exists between these unions — narrow to the member first", line, column);
	return true;
}

// The type a field holds after a spread of a field written `name?`: the value before it, or
// the spread's value when it is there (reference: getSpreadType, `leftType | rightType`
// without undefined).
function keptOrSpread(before: Type, spread: Type): Type {
	const given = withoutNullMember(spread);
	if (given.kind == TypeKind.Never || sameType(before, given) || isAssignable(given, before)) return before;
	if (isAssignable(before, given)) return given;
	const members: Type[] = [before, given];
	return isNullableShape(members) ? nullableUnionOf(members) : createUnion(members);
}

function spreadFieldsOf(t: Type | null): Type | null {
	if (t == null) return null;
	const base = unwrapRef(t);
	const peeled = base == null ? null : peelThrough(base, PEEL_ALL);
	const view = peeled == null ? base : peeled;
	if (view != null && view.kind == TypeKind.GenericInstance && !hasGenericParams(view) && view.typeReturn == null) instantiateGenericBody(view, genericParamsOf(view));
	const body = view != null && view.kind == TypeKind.GenericInstance && view.typeReturn != null ? unwrapRef(view.typeReturn) : view;
	if (body == null || body.kind != TypeKind.Struct || body.typeNames == null || body.typeChildren == null) return null;
	if (body.sym != null && hasFlag(body.sym, SymbolFlag.ImportC)) return null;
	if (!isReadonlyView(t) && !isReadonlyView(base) && !isReadonlyView(view)) return body;
	const viewed = copyTypeShallow(body);
	viewed.typeChildren = body.typeChildren.map((f) => propagateReadonlyView(f));
	return viewed;
}

function viewedObject(t: Type | null): Type | null {
	const bare = skipModifier(t);
	if (bare == null || bare.kind == TypeKind.Union || isAtomicRef(bare)) return null;
	const body = bare.kind == TypeKind.Ref && bare.typeReturn != null ? bare.typeReturn : bare;
	return body.kind == TypeKind.Struct && body.typeNames != null ? body : null;
}

function viewedObjectBody(t: Type | null): Type | null {
	const bare = skipModifier(t);
	const instance = bare != null && bare.kind == TypeKind.Ref ? bare.typeReturn : bare;
	if (instance == null || instance.kind != TypeKind.GenericInstance || hasGenericParams(instance)) return viewedObject(t);
	if (instance.typeReturn == null) instantiateGenericBody(instance, genericParamsOf(instance));
	const body = instance.typeReturn;
	return body != null && body.kind == TypeKind.Struct && body.typeNames != null ? body : null;
}

function heldInstance(t: Type | null): Type | null {
	const bare = skipModifier(t);
	const instance = bare != null && bare.kind == TypeKind.Ref ? bare.typeReturn : bare;
	return instance != null && instance.kind == TypeKind.GenericInstance && !hasGenericParams(instance) ? instance : null;
}

function sameObjectUpToDistinct(srcType: Type, targetType: Type, source: Type, target: Type): boolean {
	const from = heldInstance(srcType);
	const to = heldInstance(targetType);
	if (from == null || to == null || from.typeExtra == null || to.typeExtra == null) return sameNominal(source, target);
	if (!sameNominal(unwrapRefBase(from.typeExtra), unwrapRefBase(to.typeExtra)) || from.typeChildren.length != to.typeChildren.length) return false;
	for (let i = 0; i < from.typeChildren.length; i += 1) {
		if (!sameUpToDistinct(from.typeChildren[i], to.typeChildren[i])) return false;
	}
	return true;
}

function openTypeArgument(t: Type): boolean {
	return hasGenericParams(t) || isUnresolvedType(t) || isUnknownType(t);
}

function refuseOtherClassInstanceAs(ctx: CheckerContext, srcType: Type, targetType: Type, line: int32, column: int32): boolean {
	const from = heldInstance(srcType);
	const to = heldInstance(targetType);
	if (from == null || to == null || runtimeClassSym(to) == null || from.typeExtra == null || to.typeExtra == null
		|| !sameNominal(unwrapRefBase(from.typeExtra), unwrapRefBase(to.typeExtra)) || from.typeChildren.length != to.typeChildren.length) return false;
	for (let i = 0; i < from.typeChildren.length; i += 1) {
		if (openTypeArgument(from.typeChildren[i]) || openTypeArgument(to.typeChildren[i]) || sameUpToDistinct(from.typeChildren[i], to.typeChildren[i])) continue;
		const shown = typeDisplayName(targetType);
		addError(ctx, "cannot convert " + typeDisplayName(srcType) + " to " + shown + ": it holds " + typeDisplayName(from.typeChildren[i]) + " where " + shown
			+ " holds " + typeDisplayName(to.typeChildren[i]) + ", so no " + typeDisplayName(srcType) + " is a " + shown + " — build a " + shown + " from its value", line, column);
		return true;
	}
	return false;
}

function extendsObjectType(t: Type, ancestor: Type): boolean {
	const decl = t.sym != null ? t.sym.declNode : null;
	if (decl == null || decl.baseExprs == null) return false;
	for (const base of decl.baseExprs) {
		const body = viewedObjectBody(base.nodeType);
		if (body != null && (sameNominal(body, ancestor) || extendsObjectType(body, ancestor))) return true;
	}
	return false;
}

function objectViewOf(ctx: CheckerContext, operand: Node, srcType: Type, targetType: Type, line: int32, column: int32): Type | null {
	if (operand.kind == NodeKind.ObjectLiteral || hasGenericParams(srcType) || hasGenericParams(targetType)) return null;
	const own = viewedObjectBody(srcType);
	const layout = own != null ? srcType : peelDistinct(srcType);
	const source = own ?? viewedObjectBody(layout);
	const target = viewedObjectBody(targetType);
	const targetBare = skipModifier(targetType);
	if (source == null || target == null || targetBare == null || targetBare.kind != TypeKind.Ref || runtimeClassSym(targetBare.typeReturn) != null) return null;
	if (sameObjectUpToDistinct(layout ?? srcType, targetType, source, target) || isAssignable(srcType, targetType) || extendsObjectType(target, source)) return null;
	const field = viewFieldNotHeld(source, target);
	if (field == "") return layout;
	const at = source.typeNames.indexOf(field);
	if (at < 0 && isNodeGraphType(srcType)) return null;
	const cls = runtimeClassSym(source);
	const held = at >= 0 && at < source.typeChildren.length ? "its field '" + field + "' is " + typeDisplayName(source.typeChildren[at])
		: cls != null && dispatchMethodOf(ctx.dispatchRegistry, cls, field) != null ? "its '" + field + "' is a method, not a field" : "it has no field '" + field + "'";
	addError(ctx, "cannot convert " + typeDisplayName(srcType) + " to " + typeDisplayName(targetType) + ": " + held + ", and an object type cast reads the object's own fields", line, column);
	return null;
}

function refuseUnfilledSlots(ctx: CheckerContext, node: Node, arrType: Type | null, given: int32): void {
	if (arrType == null || arrType.kind != TypeKind.SizedArray || given >= arrType.typeValue || !requiresInit(ctx, arrType.typeReturn)) return;
	addError(ctx, `${arrType.typeValue - given} of ${arrType.typeValue} slots are left without a value: ${noDefaultReason(ctx, arrType.typeReturn)} — give every slot a value`, node.location.line, node.location.column);
}

function refuseHiddenFieldInLiteral(ctx: CheckerContext, ownerSym: Symbol | null, key: string, value: Node, literal: Node, d: ObjectLiteralData, index: int32): void {
	let line = literal.location.line;
	let column = literal.location.column;
	if (d.keyLocations != null && index < d.keyLocations.length && d.keyLocations[index].line > 0) {
		line = d.keyLocations[index].line;
		column = d.keyLocations[index].column;
	}
	if (key == "...") {
		const spreadSource = value.kind == NodeKind.SpreadExpr ? (value.data as SpreadExprData).spreadArg : value;
		const srcOwner = declaringSymOf(spreadSource.nodeType);
		const src = peelToStructOrUnion(spreadSource.nodeType);
		if (src == null || src.kind != TypeKind.Struct || src.typeNames == null) return;
		const hidden = hiddenPrivateField(ctx, srcOwner, src.typeNames);
		if (hidden != "") refusePrivateField(ctx, srcOwner, hidden, value.location.line, value.location.column);
		return;
	}
	if (key == "" || key == "__computed__") return;
	refusePrivateField(ctx, ownerSym, key, line, column);
}

function insideGenericTemplate(ctx: CheckerContext): boolean {
	if (ctx.inGenericContext > 0) return true;
	const current = ctx.currentFunction;
	if (current == null || current.instantiatedFrom != null) return false;
	return hasGenericParams(current.symbolType) || isGenericFn(routineFlags(current.declNode));
}

// Kept out of checkExprInner: every local of that routine is paid by each nested expression's frame.
function convertAsBetweenUnions(ctx: CheckerContext, node: Node, srcType: Type, targetType: Type, asLoc: SourceLocation): boolean {
	const d = node.data as TypeAssertionData;
	const nullableTarget = isSlotUnion(srcType) && isMaybeType(targetType) && targetType.typeReturn != null ? targetType.typeReturn : null;
	const pair = nullableUnionPayloads(srcType, targetType);
	const conversionTarget = nullableTarget != null ? nullableTarget : pair != null ? pair[1] : targetType;
	const conversionSource = pair != null ? pair[0] : srcType;
	if (conversionTarget.kind == TypeKind.Union || conversionSource.kind == TypeKind.Union) {
		if (!heldInTarget(conversionSource, conversionTarget) && unionsOverlap(conversionSource, conversionTarget)) return false;
	}
	let refusalSource: Type = srcType;
	let refusalTarget: Type = targetType;
	let converted: Node | null = null;
	const scalarTarget = nullableTarget != null ? nullableTarget : targetType;
	const reachesScalar = isSlotUnion(srcType) && scalarTarget.kind != TypeKind.Union && !isMaybeType(scalarTarget)
		&& tagUnionMemberSlot(srcType, scalarTarget) < 0 && heldInTarget(srcType, scalarTarget);
	if (reachesScalar && nullableTarget == null) {
		const scalar = convertUnionToUnion(d.asExpr, srcType, targetType);
		node.kind = NodeKind.HiddenSubConv;
		node.data = scalar.data;
		node.flags = node.flags.incl(NodeFlag.Sem).incl(NodeFlag.ConvCheck);
		node.nodeType = targetType;
		return true;
	}
	if (nullableTarget != null && (convertsBetweenUnions(srcType, nullableTarget) || reachesScalar || unionConversionRefusal(srcType, nullableTarget, false) != "")) {
		refusalTarget = nullableTarget;
		if (unionConversionRefusal(srcType, nullableTarget, false) == "") converted = synthMaybeWrap(convertUnionToUnion(d.asExpr, srcType, nullableTarget), targetType, nullableTarget, ctx);
	} else {
		const storedRead = convertStoredUnionRead(d.asExpr, srcType, targetType);
		const payloads = nullableUnionPayloads(srcType, targetType);
		if (storedRead != null) {
			converted = storedRead;
		} else if (payloads != null) {
			refusalSource = payloads[0];
			refusalTarget = payloads[1];
			if (unionConversionRefusal(payloads[0], payloads[1], false) == "") converted = convertUnionToUnion(d.asExpr, srcType, targetType);
		} else if (convertsBetweenUnions(srcType, targetType) || instanceUnionBodies(srcType, targetType) != null
			|| (sameDeclarationUnionBodies(srcType, targetType) != null && !sameUpToDistinct(srcType, targetType))) {
			if (unionConversionRefusal(srcType, targetType, false) == "") converted = convertUnionToUnion(d.asExpr, srcType, targetType);
		} else {
			return false;
		}
	}
	if (converted == null) {
		addError(ctx, "cannot convert " + typeDisplayName(srcType) + " to " + typeDisplayName(targetType) + " — " + unionConversionRefusal(refusalSource, refusalTarget, false), asLoc.line, asLoc.column);
	} else if (converted.kind == NodeKind.HiddenSubConv) {
		node.kind = NodeKind.HiddenSubConv;
		node.data = converted.data;
		node.flags = node.flags.incl(NodeFlag.Sem);
		if (converted.flags.has(NodeFlag.ConvCheck)) node.flags = node.flags.incl(NodeFlag.ConvCheck);
	} else {
		node.data = { asExpr: converted, asType: d.asType };
	}
	node.nodeType = targetType;
	return true;
}
