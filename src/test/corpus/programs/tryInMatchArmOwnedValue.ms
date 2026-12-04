// @stdout: ok item-3! err bad-0 ok item-3! err bad-0
// note: a match arm whose `try` operand owns a string built at run time releases it on both the ok path and the early-return path, so the leak audits stay clean.
function build(n: int32): Result<string, string> {
	const s = "item-" + n.toString();
	return n > 0 ? Result.ok(s) : Result.err("bad-" + n.toString());
}
function arm(k: int32, n: int32): Result<string, string> {
	const p = match (k) { 0 => "zero", _ => try build(n) };
	return Result.ok(p + "!");
}
function show(r: Result<string, string>): string { return r.ok ? "ok " + r.value : "err " + r.error; }
let out = "";
for (let i = 0; i < 2; i++) out += (i > 0 ? " " : "") + show(arm(1, 3)) + " " + show(arm(1, 0));
console.log(out);
