// The compile-time host table: the runtime bridges, plus the bridges that read a macro's AST nodes through the checker.

import { RaiserValue, RaiserValueKind, RaiserObjectHeap, RaiserArrayHeap, raiserNil, raiserInt, heapStringText } from "../../raiser/value";
import { RaiserVM, addRuntimeInPlace, hostArg, hostArgCount, hostReturn, hostReturnFloat, hostReturnInt, hostReturnString, hostReturnBool } from "../../raiser/vm";
import { HostCapability, HostRoutines, CompileTimeObserver, lookupHostIn, raiseFromHost, createHostRoutines } from "../../raiser/hostRegistry";
import { registerRuntimeHosts, observeCompileTime } from "../../raiser/hostTable";
import { wireGet } from "../../raiser/wire";
import { wireLiteralIsFloat, wireLiteralInteger, wireLiteralIntegerRefusal, wireLiteralFloat, boundTypeOfObject, boundSymOfObject } from "./bridge";
import { nodeKindName } from "../../ast/fieldspec";
import { NodeKind, TypeKind, SymbolKind } from "../../ast/node";
import { distinctNumericBase, enumMemberValue } from "../../checker/types";
import { registerCompileTimeRead, registerCompileTimeEnv, registerCompileTimeProcess, registerCompileTimeCapture } from "../cache";
import { CompileTimeInputs } from "../options";
import { System } from "../../utils/system";

export { closeHostChildren, _resetBridgeStateForTests } from "../../raiser/hostTable";

function isWireNode(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, n: RaiserValue, kind: NodeKind): boolean {
	if (n.kind != RaiserValueKind.Object) return false;
	const k = wireGet(arrHeap, objHeap, n.intVal, "kind");
	return k.kind == RaiserValueKind.Int && k.intVal == (kind as int64);
}

function isTypedAsFloat(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, h: int64): boolean {
	const t = boundTypeOfObject(arrHeap, objHeap, h);
	const repr = distinctNumericBase(t) ?? t;
	return repr != null && (repr.kind == TypeKind.Float32 || repr.kind == TypeKind.Float64 || repr.kind == TypeKind.Number);
}

function _bridgeMsNodeIsFloatLiteral(vm: RaiserVM): void {
	const n = hostArgCount(vm) < 1 ? raiserNil() : hostArg(vm, 0);
	const objHeap = vm.objectHeap;
	const arrHeap = vm.arrayHeap;
	hostReturnBool(vm, isWireNode(arrHeap, objHeap, n, NodeKind.NumberLiteral) && (wireLiteralIsFloat(arrHeap, objHeap, n.intVal) || isTypedAsFloat(arrHeap, objHeap, n.intVal)));
}

function wireNodeKindText(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, n: RaiserValue): string {
	if (n.kind != RaiserValueKind.Object) return "null";
	const kind = wireGet(arrHeap, objHeap, n.intVal, "kind");
	return kind.kind == RaiserValueKind.Int ? nodeKindName(kind.intVal as NodeKind) : "a node without a kind";
}

function enumMemberOrdinal(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, n: RaiserValue): RaiserValue {
	const sym = n.kind == RaiserValueKind.Object ? boundSymOfObject(arrHeap, objHeap, n.intVal) : null;
	if (sym == null || sym.symbolKind != SymbolKind.EnumMember || sym.symbolType == null) return raiserNil();
	const enumType = sym.symbolType.kind == TypeKind.EnumLiteral && sym.symbolType.typeReturn != null ? sym.symbolType.typeReturn : sym.symbolType;
	const index: int32 = enumType.kind == TypeKind.Enum ? enumType.typeNames.indexOf(sym.name) as int32 : -1;
	return index < 0 ? raiserNil() : raiserInt(enumMemberValue(enumType, index) as int64);
}

function _bridgeMsNodeIntValue(vm: RaiserVM): void {
	const objHeap = vm.objectHeap;
	const arrHeap = vm.arrayHeap;
	if (hostArgCount(vm) < 1) {
		raiseFromHost(vm, "intValue needs an integer literal node", true);
		return;
	}
	const n = hostArg(vm, 0);
	const ordinal = enumMemberOrdinal(arrHeap, objHeap, n);
	if (ordinal.kind == RaiserValueKind.Int) { hostReturn(vm, ordinal); return; }
	if (!isWireNode(arrHeap, objHeap, n, NodeKind.NumberLiteral)) {
		raiseFromHost(vm, "intValue needs an integer literal or an enum member, got " + wireNodeKindText(arrHeap, objHeap, n), true);
		return;
	}
	if (wireLiteralIsFloat(arrHeap, objHeap, n.intVal)) {
		raiseFromHost(vm, "intValue needs an integer literal, got a float literal; read it with floatValue", true);
		return;
	}
	const refusal = wireLiteralIntegerRefusal(arrHeap, objHeap, n.intVal);
	if (refusal != "") {
		raiseFromHost(vm, "intValue: " + refusal, true);
		return;
	}
	hostReturnInt(vm, wireLiteralInteger(arrHeap, objHeap, n.intVal));
}

function _bridgeMsNodeFloatValue(vm: RaiserVM): void {
	const objHeap = vm.objectHeap;
	const arrHeap = vm.arrayHeap;
	if (hostArgCount(vm) < 1) {
		raiseFromHost(vm, "floatValue needs a float literal node", true);
		return;
	}
	const n = hostArg(vm, 0);
	if (!isWireNode(arrHeap, objHeap, n, NodeKind.NumberLiteral)) {
		raiseFromHost(vm, "floatValue needs a float literal, got " + wireNodeKindText(arrHeap, objHeap, n), true);
		return;
	}
	if (!wireLiteralIsFloat(arrHeap, objHeap, n.intVal) && !isTypedAsFloat(arrHeap, objHeap, n.intVal)) {
		raiseFromHost(vm, "floatValue needs a float literal, got an integer literal; read it with intValue", true);
		return;
	}
	hostReturnFloat(vm, wireLiteralFloat(arrHeap, objHeap, n.intVal));
}

function _bridgeMsNodeStringValue(vm: RaiserVM): void {
	const objHeap = vm.objectHeap;
	const arrHeap = vm.arrayHeap;
	if (hostArgCount(vm) < 1) {
		raiseFromHost(vm, "stringValue needs a string literal node", true);
		return;
	}
	const n = hostArg(vm, 0);
	if (isWireNode(arrHeap, objHeap, n, NodeKind.Identifier)) {
		const sym = boundSymOfObject(arrHeap, objHeap, n.intVal);
		if (sym != null && sym.symbolKind == SymbolKind.EnumMember) { hostReturnString(vm, sym.name); return; }
		hostReturnString(vm, heapStringText(arrHeap, wireGet(arrHeap, objHeap, n.intVal, "name")));
		return;
	}
	if (!isWireNode(arrHeap, objHeap, n, NodeKind.StringLiteral)) {
		raiseFromHost(vm, "stringValue needs a string literal or an identifier, got " + wireNodeKindText(arrHeap, objHeap, n), true);
		return;
	}
	hostReturnString(vm, heapStringText(arrHeap, wireGet(arrHeap, objHeap, n.intVal, "value")));
}


// A table an interpreter owns from its creation, loaded before its first compile, so every compile of it sees the same routines,
// with the bridges reaching `system` (the interpreter's sandbox, or null for the machine).
export function compileHostRoutines(system: System | null): HostRoutines {
	const routines = createHostRoutines(system);
	loadCompileHosts(routines);
	return routines;
}

export function loadCompileHosts(routines: HostRoutines): void {
	registerRuntimeHosts(routines);
	if (routines.entries.has("msNodeIntValue")) return;
	addRuntimeInPlace(routines, "msNodeIsFloatLiteral", _bridgeMsNodeIsFloatLiteral, HostCapability.Pure);
	addRuntimeInPlace(routines, "msNodeIntValue",        _bridgeMsNodeIntValue, HostCapability.Pure);
	addRuntimeInPlace(routines, "msNodeFloatValue",      _bridgeMsNodeFloatValue, HostCapability.Pure);
	addRuntimeInPlace(routines, "msNodeStringValue",     _bridgeMsNodeStringValue, HostCapability.Pure);
	if (routines.slots.compileTime == null) observeCompileTime(routines, compileTimeObserver(null));
}

// What compile-time code run on a table reads goes to the build that owns the table: into its project record's inputs when the build keeps one.
export function compileTimeObserver(inputs: CompileTimeInputs | null): CompileTimeObserver {
	return {
		read: (path: string): void => registerCompileTimeRead(inputs, path),
		env: (name: string): void => registerCompileTimeEnv(inputs, name),
		process: (): void => registerCompileTimeProcess(inputs),
		capture: (key: string, run: () => string): string => registerCompileTimeCapture(inputs, key, run),
	};
}

test "loadCompileHosts registers the runtime and node bridges, and again after a runtime-only load" {
	const fresh = createHostRoutines();
	loadCompileHosts(fresh);
	assert lookupHostIn(fresh, "msFsExists") != null && lookupHostIn(fresh, "msNodeIntValue") != null;
	const runtimeOnly = createHostRoutines();
	registerRuntimeHosts(runtimeOnly);
	assert lookupHostIn(runtimeOnly, "msFsExists") != null && lookupHostIn(runtimeOnly, "msNodeIntValue") == null;
	loadCompileHosts(runtimeOnly);
	assert lookupHostIn(runtimeOnly, "msNodeIntValue") != null;
}
