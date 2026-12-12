// Native transform pipeline, run after transformProgram for the C backend: the calls below, in order,
// are the pass order.

import { Node } from "../../ast/node";
import { flowLap, flowMark } from "../../compiler/flows";
import { TransformContext } from "../context";
import { markClosureCalls } from "./closureCallMarker";
import { injectRangeChecks } from "./rangeCheckInject";
import { injectIntChecks, lowerNumberBitwiseOperands } from "./intCheckInject";
import { coerceOptionals } from "./optionalCoercion";
import { lowerEnumToString } from "./enumToStringLower";
import { insertVarParamDerefs } from "./varParamDeref";
import { lowerUnownedStores } from "./unownedStoreLower";
import { lowerDownConversions } from "./downConvLower";
import { lowerPresizedPushes } from "./presizedPush";
import { lowerInductionPointers } from "./inductionPointer";
import { lowerLoopSpans } from "./loopSpanCache";
import { markConstData } from "./constDataMark";
import { markImmortalConsts } from "./immortalConstMark";
import { reportShareIfRequested } from "../shareCount";

export function transformForNative(program: Node, ctx: TransformContext): Node {
	flowMark();
	let result = markClosureCalls(program, ctx);
	flowLap("pass.markClosureCalls");
	result = lowerNumberBitwiseOperands(result, ctx);
	flowLap("pass.native.lowerNumberBitwiseOperands");
	result = injectRangeChecks(result, ctx);
	flowLap("pass.injectRangeChecks");
	result = injectIntChecks(result, ctx);
	flowLap("pass.injectIntChecks");
	result = coerceOptionals(result, ctx);
	flowLap("pass.coerceOptionals");
	// Runs after every pass that can request an Enum_toString (lowerBuiltins in transformProgram).
	result = lowerEnumToString(result, ctx);
	flowLap("pass.native.lowerEnumToString");
	result = lowerDownConversions(result, ctx);
	flowLap("pass.lowerDownConversions");
	result = insertVarParamDerefs(result, ctx);
	flowLap("pass.insertVarParamDerefs");
	result = lowerUnownedStores(result, ctx);
	flowLap("pass.native.lowerUnownedStores");
	result = lowerPresizedPushes(result, ctx);
	flowLap("pass.lowerPresizedPushes");
	result = lowerInductionPointers(result, ctx);
	flowLap("pass.lowerInductionPointers");
	result = lowerLoopSpans(result, ctx);
	flowLap("pass.lowerLoopSpans");
	result = markConstData(result, ctx);
	flowLap("pass.native.markConstData");
	result = markImmortalConsts(result, ctx);
	flowLap("pass.native.markImmortalConsts");
	reportShareIfRequested(result, "native");
	return result;
}
