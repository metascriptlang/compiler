// @stdout: ns2b3b3s1i4b3s1b3
// note: a union holding a brand, narrowed by typeof to the brand, reads as the brand's base wherever the union is held:
// a nullable parameter, a class field, a union of two brands and a for-of element.
type Bytes = uint8[] & { __brand: "Bytes" };
type Id = string & { __brand: "Id" };
type Holds = string | Bytes;

class Box {
	h: Holds;
	constructor(h: Holds) { this.h = h; }
}

function nullable(h: Holds | null): string {
	if (h == null) return "n";
	if (typeof h == "string") return `s${h.length}`;
	return `b${h.length}`;
}
function field(b: Box): string {
	if (typeof b.h == "string") return `s${b.h.length}`;
	return `b${b.h.length}`;
}
function ids(x: Id | Bytes): string {
	if (typeof x == "string") return `i${x.length}`;
	return `b${x.length}`;
}
function each(xs: Holds[]): string {
	let out = "";
	for (const h of xs) out += typeof h == "string" ? `s${h.length}` : `b${h.length}`;
	return out;
}

const raw: uint8[] = [1, 2, 3];
const b = raw as Bytes;
console.log(nullable(null) + nullable("xy") + nullable(b) + field(new Box(b)) + field(new Box("q")) + ids("abcd" as Id) + ids(b) + each(["a", b]));
