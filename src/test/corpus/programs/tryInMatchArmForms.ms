// @stdout: v=7 e=no n=4 n=no c=9 c=no a=12 a=no l=6
// note: a `try` in a match expression arm returns its error only when that arm is chosen: both outcomes, a nested match, a conditional arm, a call argument and an arm inside a loop with `continue`.
function f(n: int32): Result<int32, string> { return n > 0 ? Result.ok(n) : Result.err("no"); }
function add(a: int32, b: int32): int32 { return a + b; }

function plain(k: int32, n: int32): Result<int32, string> {
	const p = match (k) { 0 => 7, _ => try f(n) };
	return Result.ok(p);
}
function nested(k: int32, n: int32): Result<int32, string> {
	const p = match (k) { 0 => 1, _ => match (n) { 5 => 2, _ => try f(n) } };
	return Result.ok(p);
}
function conditional(k: int32, n: int32): Result<int32, string> {
	const p = match (k) { 0 => 1, _ => n > 100 ? 2 : try f(n) };
	return Result.ok(p);
}
function argument(k: int32, n: int32): Result<int32, string> {
	const p = match (k) { 0 => 1, _ => add(3, try f(n)) };
	return Result.ok(p);
}
function looped(n: int32): Result<int32, string> {
	let sum = 0;
	for (let i = 0; i < n; i++) {
		if (i == 2) continue;
		sum += match (i % 2) { 0 => 1, _ => try f(i) };
	}
	return Result.ok(sum);
}
function show(r: Result<int32, string>, tag: string): string { return tag + "=" + (r.ok ? r.value.toString() : r.error); }

console.log(
	show(plain(0, 0), "v"), show(plain(1, 0), "e"),
	show(nested(1, 4), "n"), show(nested(1, 0), "n"),
	show(conditional(1, 9), "c"), show(conditional(1, 0), "c"),
	show(argument(1, 9), "a"), show(argument(1, 0), "a"),
	show(looped(5), "l"),
);
