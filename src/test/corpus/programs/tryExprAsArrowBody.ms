// @stdout: body 8
// @stdout: iife 12
// @stdout: arg 5 7
// @stdout: propagate 6 neg
function f(n: int32): Result<int32, string> { return n > 0 ? Result.ok(n) : Result.err("neg"); }
function apply(n: int32, h: (q: int32) => int32): int32 { return h(n); }

const g = (q: int32): int32 => (try f(q) catch 7);
console.log("body", g(1) + g(-1));
console.log("iife", ((q: int32): int32 => (try f(q) catch 3) * 4)(-2));
console.log("arg", apply(5, (q: int32): int32 => try f(q) catch 0), apply(-5, (q: int32): int32 => try f(q) catch 7));
const twice = (q: int32): Result<int32, string> => Result.ok((try f(q)) * 2);
const t = twice(3);
const u = twice(-3);
console.log("propagate", t.ok ? t.value : -1, u.ok ? "ok" : u.error);
