import { compileToC } from "../helpers";

const SOURCE = `type T = { v: string | number };
const it = { v: 7 } satisfies T;
const plain: T = { v: "s" };
function pick(): boolean { return true; }
const j = pick() ? it : plain;
j.v = 9;
console.log(it.v * 2, j.v);
`;

function lineWith(code: string, token: string, also: string): string {
	for (const line of code.split("\n")) {
		if (line.indexOf(token) >= 0 && line.indexOf(also) >= 0) return line;
	}
	return "";
}

test "heldMemberPlaces: a narrowed field read through a union receiver reads the member out of the stored union" {
	const r = compileToC(SOURCE);
	assert r.ok;
	if (r.ok) {
		const read = lineWith(r.value, "msNumberToString", ".v0->v");
		assert read.contains("->v).v0"), "narrowed read: " + read;
	}
}

const PLAIN = `type T = { v: string | number };
const k: T = { v: 7 };
if (typeof k.v == "number") { console.log(k.v * 2); }
console.log(k.v);
`;

test "heldMemberPlaces: a narrowed read of a plain union field reads the member out of the stored union, with no satisfies" {
	const r = compileToC(PLAIN);
	assert r.ok;
	if (r.ok) {
		const read = lineWith(r.value, "msNumberToString", ").v0 * 2");
		assert read.contains(".v).v0 * 2"), "narrowed read: " + read;
	}
}

test "heldMemberPlaces: a read after the narrowing branch converts the field's stored union at the read site, with no satisfies" {
	const r = compileToC(PLAIN);
	assert r.ok;
	if (r.ok) {
		const site = lineWith(r.value, "msUnionConv_", "(&((*k");
		assert site.contains(").v)"), "no stored-union conversion of k.v: " + site;
	}
}
