// @stdout: array p+q|text k|p,q|n3:5|s2|ro 1
type Words = readonly string[] | string;
function words(u: Words): string { return Array.isArray(u) ? "array " + u.join("+") : typeof u === "string" ? "text " + u : "?"; }

function joined(x: readonly string[]): string { return Array.isArray(x) ? x.join(",") : "no"; }

type Mixed = readonly number[] | string;
function mixed(w: Mixed): string { return Array.isArray(w) ? "n" + w.length + ":" + w[0] : typeof w === "string" ? "s" + w.length : "?"; }

interface Box { items: readonly string[]; }
function boxed(b: Box | number): string {
	if (typeof b === "number") return "num";
	const it = b.items;
	return Array.isArray(it) ? "ro " + it.length : "none";
}

const ro: readonly string[] = ["p", "q"];
const nums: readonly number[] = [5, 6, 7];
const box: Box = { items: ["only"] };
console.log([words(ro), words("k"), joined(ro), mixed(nums), mixed("xy"), boxed(box)].join("|"));
