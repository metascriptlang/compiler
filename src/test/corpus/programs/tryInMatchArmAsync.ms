// @stdout: ok 9 err no ok 1 err no
// note: a `try` over an awaited Result in a match expression arm returns its error after the await, and an arm that is not chosen never awaits.
async function g(n: int32): Promise<Result<int32, string>> { return n > 0 ? Result.ok(n) : Result.err("no"); }
async function arm(k: int32, n: int32): Promise<Result<int32, string>> {
	const p = match (k) { 0 => 1, _ => try await g(n) };
	return Result.ok(p);
}
function show(r: Result<int32, string>): string { return r.ok ? "ok " + r.value.toString() : "err " + r.error; }
async function main(): Promise<void> {
	console.log(show(await arm(1, 9)), show(await arm(1, 0)), show(await arm(0, 0)), show(await arm(1, -1)));
}
main();
