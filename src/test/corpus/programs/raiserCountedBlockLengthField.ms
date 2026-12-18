// @stdout: 2 g
// @stdout: 3 hx
// @stdout: 4 k1
// @stdout: 5 r0
// @stdout: 6 a3 6
// @stdout: 7 in4 9
// @stdout: 2 g 8 g!
// note: a value struct holding a string and a field named `length` copies like any other field: a copy into a local, a pass by value, a return, a copy into an array element and one nested in another struct read the field back, and a write to the copy's `length` leaves the source's. The field's name is not the builtin length of an array or string.

struct Piece { length: int32; text: string }
struct Holder { piece: Piece; n: int32 }
const names: string[] = ["g", "h", "k", "r", "a", "in"];

function weigh(p: Piece): string {
	return `${p.length} ${p.text}`;
}

function make(i: int32): Piece {
	const p: Piece = { length: i + 5, text: names[3] + i };
	return p;
}

function copied(): string {
	const a: Piece = { length: 3, text: names[1] + "x" };
	const b = a;
	return `${b.length} ${b.text}`;
}

function inArray(): string {
	const a: Piece = { length: 6, text: names[4] + 3 };
	const xs: Piece[] = [];
	xs.push(a);
	return `${xs[0].length} ${xs[0].text} ${a.length}`;
}

function nested(): string {
	const a: Piece = { length: 7, text: names[5] + 4 };
	const h: Holder = { piece: a, n: 9 };
	const g = h;
	return `${g.piece.length} ${g.piece.text} ${g.n}`;
}

const a: Piece = { length: 2, text: names[0] };
const b = a;
console.log(b.length, b.text);
console.log(copied());
console.log(weigh({ length: 4, text: names[2] + 1 }));
const m = make(0);
console.log(weigh(m));
console.log(inArray());
console.log(nested());
let c = a;
c.length = 8;
c.text = c.text + "!";
console.log(a.length, a.text, c.length, c.text);
