// @stdout: comptime 5 ok 11 err no
// note: the same match with a `try` arm inside a `@comptime` function body evaluates on the Raiser at build time and at run time.
function f(n: int32): Result<int32, string> { return n > 0 ? Result.ok(n) : Result.err("no"); }
@comptime
function folded(): int32 {
	const r = ((k: int32): Result<int32, string> => { const p = match (k) { 0 => 7, _ => try f(5) }; return Result.ok(p); })(1);
	return r.ok ? r.value : 0;
}
function arm(k: int32, n: int32): Result<int32, string> {
	const p = match (k) { 0 => 7, _ => try f(n) };
	return Result.ok(p + 6);
}
const c: int32 = folded();
const a = arm(1, 5);
const b = arm(1, 0);
console.log("comptime", c, a.ok ? "ok " + a.value.toString() : "err", b.ok ? "ok" : "err " + b.error);
