// @stdout: caught 2 5
// @stdout: nested 40
// @stdout: nestedErr neg
// @stdout: propagated neg
// @stdout: yield 7 8
function f(n: int32): Result<int32, string> { return n > 0 ? Result.ok(n) : Result.err("neg"); }
async function id(x: int32): Promise<int32> { return x; }
async function plus(x: int32): Promise<Result<int32, string>> { return Result.ok(x + 1); }

async function caught(): Promise<void> {
	const b: int32 = await id((try f(-1) catch 2));
	const c: int32 = await id(b > 1 ? (try f(5) catch 0) : 9);
	console.log("caught", b, c);
}

async function nested(n: int32): Promise<Result<int32, string>> {
	const y = try await plus(try f(n));
	return Result.ok(y * 10);
}

async function propagated(n: int32): Promise<Result<int32, string>> {
	return await plus(try f(n));
}

function* gen(n: int32): Iterator<int32> {
	yield (try f(n) catch 7);
	yield (try f(n + 1) catch 8);
}

await caught();
const ok = await nested(3);
console.log("nested", ok.ok ? ok.value : -1);
const bad = await nested(-3);
console.log("nestedErr", bad.ok ? "ok" : bad.error);
const p = await propagated(-1);
console.log("propagated", p.ok ? "ok" : p.error);
let line = "yield";
for (const v of gen(-1)) line += " " + v.toString();
console.log(line);
