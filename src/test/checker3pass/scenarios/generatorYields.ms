import { checkOnly } from "../helpers";

const SRC_NO_YIELD = `
function* nothing() { }
`;

const SRC_RETURN_VALUE = `
function* valued() { yield 1; return 2; }
class G { *items() { yield "a"; return "b"; } }
const r = valued().next();
const n: int32 = r.done ? r.value : r.value;
const s: string = new G().items().next().value;
`;

const SRC_DECLARED_RETURN = `
function* inner(): Generator<int32, string, void> { yield 1; return "x"; }
function* outer(): Generator<int32, string, void> { const r: string = yield* inner(); return r; }
const it = outer();
let step = it.next();
while (!step.done) { const v: int32 = step.value; step = it.next(); }
const last: string = step.value;
`;

const SRC_RETURN_MISFIT = `
function* wrong(): Generator<int32, string, void> { yield 1; return 2; }
`;

const SRC_RETURN_INTO_VOID = `
function* none(): Generator<int32, void, void> { yield 1; return 2; }
`;

const SRC_BARE_RETURN_OF_VALUED = `
function* bare(): Generator<int32, string, void> { yield 1; return; }
`;

const SRC_VALUELESS_DELEGATE = `
function* inner(): Iterator<int32> { yield 1; }
function* outer(): Iterator<int32> { const r = yield* inner(); }
`;

const SRC_YIELD_MISMATCH = `
function* g(): Iterator<int32> { yield "s"; }
`;

const SRC_ASYNC_DECLARED_SYNC = `
async function* g(): Iterator<int32> { yield 1; }
`;

const SRC_INFERRED = `
function* g() { yield 1; yield 2; }
const it = g();
const n: int32 = it.next().value;
`;

test "a generator with no yielded value cannot infer what it yields" {
	const text = checkOnly(SRC_NO_YIELD).errors.join("\n");
	assert text.contains("cannot infer what generator 'nothing' yields: it has no 'yield' with a value; annotate its return type as Iterator<T>"), "an empty generator must be refused at its declaration: " + text;
}

test "an unannotated generator's return value types the result that finishes it" {
	const result = checkOnly(SRC_RETURN_VALUE);
	assert result.errors.length == 0, "a return value is the done result's value: " + result.errors.join("\n");
}

test "a declared return type carries the return value, the value of yield*, and the narrowed done result" {
	const result = checkOnly(SRC_DECLARED_RETURN);
	assert result.errors.length == 0, result.errors.join("\n");
}

test "a return value is checked against the declared return type" {
	const text = checkOnly(SRC_RETURN_MISFIT).errors.join("\n");
	assert text.contains("Type 'int32' is not assignable to type 'string'"), text;
	const none = checkOnly(SRC_RETURN_INTO_VOID).errors.join("\n");
	assert none.contains("Type 'int32' is not assignable to type 'void'"), none;
}

test "a bare return in a generator declared to return a value is refused" {
	const text = checkOnly(SRC_BARE_RETURN_OF_VALUED).errors.join("\n");
	assert text.contains("a bare 'return;' gives no value"), text;
}

test "the value of yield* over a delegate that returns nothing cannot be read" {
	const text = checkOnly(SRC_VALUELESS_DELEGATE).errors.join("\n");
	assert text.contains("the value of 'yield*' cannot be read"), text;
}

test "a yield is checked against the declared element type" {
	const text = checkOnly(SRC_YIELD_MISMATCH).errors.join("\n");
	assert text.contains("Type 'string' is not assignable to type 'int32'"), "yield \"s\" into Iterator<int32> must be refused: " + text;
}

test "an unannotated generator's next() reads the yielded type" {
	const result = checkOnly(SRC_INFERRED);
	assert result.errors.length == 0, "the yields type next().value: " + result.errors.join("\n");
}

test "an async generator declared to return a synchronous iterator is refused at its declaration" {
	const text = checkOnly(SRC_ASYNC_DECLARED_SYNC).errors.join("\n");
	assert text.contains("an async generator returns an AsyncIterator<T>, which is not assignable to its declared return type 'Iterator<int32>'"), text;
}
