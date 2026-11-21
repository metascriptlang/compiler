// @stdout: none none 7
// @stdout: 7 9 4 5 5
// @stdout: 1 1 7 12 6
// A default of an arrow or a function expression rides on the function's type: a call
// through the value fills it, as a call by name fills a declaration's. A null and a
// non-null default, one that reads an earlier parameter, a value passed as an argument,
// one held in an object field, a nested function, a recursive arrow; a default that names
// a module binding reads that binding even where the caller has a local of the same name.
const base: int32 = 1;
const f = function (s: string | null = null): string { return s == null ? "none" : s; };
const a = (s: string | null = null): string => s == null ? "none" : s;
const b = (n: int32 = 7): int32 => n;
const fe7 = function (n: int32 = 7): int32 { return n; };
const twice = (x: int32, y: int32 = x * 2): int32 => x + y;
const fromModule = (x: int32 = base): int32 => x;
function declared(x: int32 = base): int32 {
	return x;
}
function apply(g: (n: int32) => int32): int32 {
	return g(5);
}
function shadowed(): string {
	const base: int32 = 99;
	return `${fromModule()} ${declared()} ${base}`;
}
const box = { run: b };
function outer(): int32 {
	function inner(k: int32 = base + 1): int32 {
		return k;
	}
	return inner() + inner(10);
}
const rec = (n: int32 = 3): int32 => n <= 0 ? 0 : n + rec(n - 1);
console.log(f(), a(), b());
console.log(fe7(), twice(3), twice(3, 1), apply(b), apply(fe7));
const seen = shadowed().split(" ");
console.log(seen[0], seen[1], box.run(), outer(), rec());
