import { hasError, strictErrorCount } from "./helpers";

const SETUP = `
type Visit = NoThrow<CFunction<(p: Ptr<void>) => void>>;
type Pair = NoThrow<CFunction<(a: int32, b: int32) => int32>>;
type Plain = CFunction<(p: Ptr<void>) => void>;
interface Holder { visit: Visit; }
extern function quiet(p: Ptr<void>): void;
function calm(p: Ptr<void>): void { }
function add(a: int32, b: int32): int32 { return a + b; }
function risky(p: Ptr<void>): void { throw new Error("x"); }
function viaCalm(p: Ptr<void>): void { calm(p); }
function viaRisky(p: Ptr<void>): void { risky(p); }
function guarded(p: Ptr<void>): void { try { risky(p); } catch (e) { } }
@throws
function loud(p: Ptr<void>): void { }
function use(v: Visit): void { }
function usePlain(v: Plain): void { }
`;

test "noThrowFunction: a function the checker sees raise nothing converts, by argument, assignment, field, one and two parameters" {
	const accepted = [
		{ name: "a module function as an argument", source: SETUP + "use(calm);" },
		{ name: "an extern function without @throws", source: SETUP + "use(quiet);" },
		{ name: "a function calling one that raises nothing", source: SETUP + "use(viaCalm);" },
		{ name: "a function that catches what it throws", source: SETUP + "use(guarded);" },
		{ name: "an assignment", source: SETUP + "const v: Visit = calm;" },
		{ name: "a field", source: SETUP + "const h: Holder = { visit: calm };" },
		{ name: "two parameters", source: SETUP + "const p: Pair = add;" },
		{ name: "a closure type", source: SETUP + "const c: NoThrow<(n: int32) => int32> = (n: int32): int32 => n + 1;" },
		{ name: "an alias declared after its use", source: SETUP + "const l: Late = calm;\ntype Late = NoThrow<Inner>;\ntype Inner = CFunction<(p: Ptr<void>) => void>;" },
	];
	for (const row of accepted) {
		assert strictErrorCount(row.source) == 0, row.name;
	}
}

test "noThrowFunction: a NoThrow value is accepted where the plain function type is expected" {
	assert strictErrorCount(SETUP + "const v: Visit = calm;\nusePlain(v);\nconst p: Plain = v;") == 0;
}

test "noThrowFunction: a function that can raise is refused, naming the cause and the fix" {
	const fix = "write 'as NoThrow<(p: Ptr<void>) => void>'";
	assert hasError(SETUP + "use(risky);", "'risky' throws");
	assert hasError(SETUP + "use(viaRisky);", "'viaRisky' calls 'risky'");
	assert hasError(SETUP + "use(loud);", "'loud' is marked @throws");
	assert hasError(SETUP + "const v: Visit = risky;", "does not convert to NoThrow<");
	assert hasError(SETUP + "const h: Holder = { visit: risky };", "does not convert to NoThrow<");
	assert hasError(SETUP + "const c: NoThrow<(n: int32) => int32> = (n: int32): int32 => { throw new Error(\"y\"); };", "this function throws");
	assert hasError(SETUP + "use(risky);", fix);
}

test "noThrowFunction: a function value of unknown raises is refused" {
	assert hasError(SETUP + "function f(h: Plain): void { use(h); }", "'h' is a function value whose raises are not known");
}

test "noThrowFunction: a cast is unchecked" {
	const casts = [
		{ name: "from a pointer", source: SETUP + "function f(raw: Ptr<void>): Visit { return raw as Visit; }" },
		{ name: "from a plain function pointer", source: SETUP + "function f(h: Plain): Visit { return h as Visit; }" },
	];
	for (const row of casts) {
		assert strictErrorCount(row.source) == 0, row.name;
	}
}

test "noThrowFunction: NoThrow takes one function type" {
	assert hasError("const d: NoThrow<int32> = 1;", "NoThrow<F> takes a function type, got 'int32'");
}
