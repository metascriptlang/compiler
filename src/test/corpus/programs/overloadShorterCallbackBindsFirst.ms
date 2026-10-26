// @stdout: shorter-callback fn fn fn value value fn fn
// note: a callback with fewer parameters than a generic overload's callback slot fits that overload as in TS, binds the type parameter from its return and wins by declaration specificity over the catch-all overload; a plain value still takes the catch-all. The zero-parameter arrow took the value overload on C and JS.
function g<T>(compute: (prev: T | null) => T): string { return "fn"; }
function g<T>(value: T): string { return "value"; }

function two<T>(compute: (prev: T | null, n: int32) => T): string { return "fn"; }
function two<T>(value: T): string { return "value"; }

function zero(): int32 { return 4; }

const out = [
	g(() => 2),
	g((prev: int32 | null): int32 => 1),
	g((prev: int32 | null) => 1),
	g(5),
	g("s"),
	two(() => 2),
	g(zero),
];
const want = "fn fn fn value value fn fn";
console.log(out.join(" ") == want ? "shorter-callback " + want : "shorter-callback wrong " + out.join(" "));
