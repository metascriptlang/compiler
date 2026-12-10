import { RaiserVM, registerInPlaceHostFn, hostArgInt, hostArgFloat, hostArgString, hostReturnInt, hostReturnFloat } from "./vm";

@include("runtime/hcr.h")
@include("runtime/raiser/bridge.h")
extern function msHcrImageOpen(path: cstring): Ptr<void>;
extern function msHcrImageSymbol(handle: Ptr<void>, name: cstring): Ptr<void>;
extern function msHcrImageFailure(): cstring;
extern function msHcrImageIsNull(value: Ptr<void>): int32;
extern function msRaiserBridgeF64(bits: int64): float64;
extern function msRaiserBridgeBits(d: float64): int64;
extern struct MsRaiserBridge from "MsRaiserBridge" {
	name: cstring;
	sig: cstring;
	fn: Ptr<void>;
}
type BridgeCall = CFunction<(args: Ptr<int64>, result: Ptr<int64>) => void>;

function bridgeCount(rows: Ptr<MsRaiserBridge>): int64 {
	let n: int64 = 0;
	while ((rows[n].name as Ptr<void>) != null) n += 1;
	return n;
}

export const BRIDGE_TABLE_SYMBOL = "msRaiserBridges";

const CLASS_INT: int32 = 105;
const CLASS_FLOAT: int32 = 102;
const CLASS_TEXT: int32 = 115;
const CLASS_VOID: int32 = 118;

function classesOf(sig: string): int32[] {
	const classes: int32[] = [];
	for (let i = 0; i < sig.length; i += 1) classes.push(sig.charCodeAt(i) as int32);
	return classes;
}

function signatureRefusal(name: string, sig: string): string | null {
	const colon = sig.indexOf(":");
	if (colon < 0 || colon != sig.length - 2) return `the native bridge of '${name}' has signature '${sig}', which names no result class`;
	for (let i = 0; i < sig.length; i += 1) {
		if (i == colon) continue;
		const c = sig.charCodeAt(i) as int32;
		const result = i == sig.length - 1;
		if (c == CLASS_INT || c == CLASS_FLOAT || (result ? c == CLASS_VOID : c == CLASS_TEXT)) continue;
		return `the native bridge of '${name}' has signature '${sig}', whose class '${sig.charAt(i)}' the Raiser does not read`;
	}
	return null;
}

function registerBridge(name: string, sig: string, fn: Ptr<void>): void {
	const params = classesOf(sig.slice(0, sig.length - 2));
	const result = sig.charCodeAt(sig.length - 1) as int32;
	const n = params.length;
	const argWords: int64[] = [];
	for (let i: int32 = 0; i < n; i += 1) argWords.push(0);
	const outWord: int64[] = [0];
	const call = fn as BridgeCall;
	registerInPlaceHostFn(name, (vm: RaiserVM): void => {
		const args = (argWords as Span<int64>) as Ptr<int64>;
		const out = (outWord as Span<int64>) as Ptr<int64>;
		const held: string[] = [];
		for (let i: int32 = 0; i < n; i += 1) {
			const c = params[i];
			if (c == CLASS_INT) args[i] = hostArgInt(vm, i);
			else if (c == CLASS_FLOAT) args[i] = msRaiserBridgeBits(hostArgFloat(vm, i));
			else {
				held.push(hostArgString(vm, i));
				args[i] = ((held[held.length - 1] as cstring) as Ptr<void>) as uint64 as int64;
			}
		}
		call(args, out);
		const word = out[0];
		if (result == CLASS_INT) hostReturnInt(vm, word);
		else if (result == CLASS_FLOAT) hostReturnFloat(vm, msRaiserBridgeF64(word));
	});
}

export function registerBridgeTable(table: Ptr<void>): string | null {
	const rows = table as Ptr<MsRaiserBridge>;
	const count = bridgeCount(rows);
	for (let i: int64 = 0; i < count; i += 1) {
		const refusal = signatureRefusal(rows[i].name as string, rows[i].sig as string);
		if (refusal != null) return refusal;
	}
	for (let i: int64 = 0; i < count; i += 1) registerBridge(rows[i].name as string, rows[i].sig as string, rows[i].fn);
	return null;
}

export function loadBridgeLibrary(path: string): string | null {
	const handle = msHcrImageOpen(path as cstring);
	if (msHcrImageIsNull(handle) != 0) return `cannot load the native bridges of the program from ${path}: ${msHcrImageFailure() as string}`;
	const table = msHcrImageSymbol(handle, BRIDGE_TABLE_SYMBOL as cstring);
	if (msHcrImageIsNull(table) != 0) return `${path} exports no '${BRIDGE_TABLE_SYMBOL}' table`;
	return registerBridgeTable(table);
}
