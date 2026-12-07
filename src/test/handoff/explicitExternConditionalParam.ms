import { checkSource } from "./helpers";
import { Severity } from "../../checker/context";

const CELLS = `
@include("stdatomic.h");
extern type AtomicInt32: int32 from "_Atomic int32_t";
extern type AtomicBool: boolean from "_Atomic bool";
type Cell<T> = T extends int32 ? AtomicInt32 : T extends boolean ? AtomicBool : never;
extern function load<T>(ref location: Cell<T>, order: int32): T;
type Word = int32;
let word: AtomicInt32 = 0 as AtomicInt32;
let flag: AtomicBool = false as AtomicBool;
`;

function firstError(body: string): string {
	const ctx = checkSource(CELLS + body);
	for (const err of ctx.errors) {
		if (err.severity == Severity.Error) return err.message;
	}
	return "";
}

test "explicitExternConditionalParam: an explicit type argument instantiates the conditional parameter of an extern before the fit" {
	assert firstError("const a = load<int32>(word, 5);") == "";
	assert firstError("const b = load<boolean>(flag, 5);") == "";
	assert firstError("const c = load<Word>(word, 5);") == "";
}

test "explicitExternConditionalParam: the instantiated parameter still refuses an argument of another cell" {
	assert firstError("const a = load<int32>(flag, 5);").includes("expected ref AtomicInt32");
}

test "explicitExternConditionalParam: a parameter whose conditional stays deferred is left unresolved" {
	assert firstError("function viaT<T>(cell: Cell<T>): T { return load<T>(cell, 5); }") == "";
	assert firstError("const a = load(word, 5);").includes("<kind:Conditional>");
}

test "explicitExternConditionalParam: a type argument that selects never is refused naming the type" {
	const message = firstError("const a = load<string>(word, 5);");
	assert message.includes("never"), message;
	assert message.includes("string"), message;
}
