// @stdout: kept 4
// @stdout: text-5 3
// @stdout: 4
class A {
	take(label: string, items: int32[], n: int32): int32 { return -1; }
	list(items: int32[], label: string): int32 { return -1; }
}
class B extends A {
	take(label: string): int32 { return label.length; }
	list(items: int32[]): int32 { return items.length; }
}
function build(n: int32): string { return "text-" + n.toString(); }
function items(n: int32): int32[] { const r: int32[] = []; for (let i = 0; i < n; i += 1) r.push(i); return r; }
const a: A = new B();
console.log("kept", a.take("ke" + "pt", items(3), 1));
console.log(build(5), a.list(items(3), build(7)));
console.log(a.take(build(1) + "xx", items(2), 9));
