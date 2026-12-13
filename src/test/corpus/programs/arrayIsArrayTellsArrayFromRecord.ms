// @stdout: array 2|record 1|string s|map 1|list 2|{a:[x,{b:y;}];}|array p+q|record v|ro array|ro record|array 3|object 7|two arrays|two arrays
type Nums = number[] | Record<string, number>;
function byIsArray(u: Nums): string { return Array.isArray(u) ? "array " + u.length : "record " + u.size; }
function byInstanceof(u: Nums): string { return u instanceof Map ? "map " + u.size : "list " + u.length; }

type Text = string | number[] | Record<string, number>;
function byTypeofFirst(u: Text): string {
	if (typeof u === "string") return "string " + u;
	return byIsArray(u);
}

type V = string | V[] | Record<string, V>;
function walk(v: V): string {
	if (typeof v === "string") return v;
	if (Array.isArray(v)) return "[" + v.map((x: V): string => walk(x)).join(",") + "]";
	let out = "{";
	for (const [k, x] of v) out += k + ":" + walk(x) + ";";
	return out + "}";
}

type Words = string[] | Record<string, string>;
function words(u: Words): string { return Array.isArray(u) ? "array " + u.join("+") : "record " + u.get("k"); }

type Frozen = readonly string[] | Record<string, string>;
function frozen(u: Frozen): string { return Array.isArray(u) ? "ro array" : "ro record"; }

interface P { a: number; }
type Shape = number[] | P;
function shape(u: Shape): string { return Array.isArray(u) ? "array " + u.length : "object " + u.a; }

type Two = number[] | string[];
function two(u: Two): string { return Array.isArray(u) ? "two arrays" : "none"; }

const nums: Record<string, number> = { a: 1 };
const inner: Record<string, V> = { b: "y" };
const tree: Record<string, V> = { a: ["x", inner] };
const kv: Record<string, string> = { k: "v" };
const ro: readonly string[] = ["p", "q"];
const p: P = { a: 7 };
const ints: number[] = [1];
const strs: string[] = ["x", "y"];
console.log([
	byIsArray([1, 2]), byIsArray(nums), byTypeofFirst("s"), byInstanceof(nums), byInstanceof([1, 2]), walk(tree),
	words(["p", "q"]), words(kv), frozen(ro), frozen(kv), shape([1, 2, 3]), shape(p), two(ints), two(strs),
].join("|"));
