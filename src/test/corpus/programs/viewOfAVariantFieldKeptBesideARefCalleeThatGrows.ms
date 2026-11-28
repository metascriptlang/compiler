// @stdout: direct 4 2 a b 9 | nested 5 2 x y z 9 | long 1 1
// A view of a string read through a match struct's variant, passed beside a `ref` array the callee grows, is kept
// on a copy of that string, whether the variant is the parameter itself or a field of a struct parameter.
enum Kind { Long, Text }

struct Value = match (kind: Kind) {
	Kind.Long => { long: int64 },
	Kind.Text => { text: string },
};

struct Row { id: int32; value: Value; }

function writeText(ref out: Vec<uint8>, bytes: Readonly<Span<uint8>>): void {
	out.push(2);
	for (let i = 0; i < bytes.length; i += 1) out.push(bytes[i]);
}

function writeValue(ref out: Vec<uint8>, value: Readonly<Value>): void {
	if (value.kind === Kind.Text) {
		writeText(out, value.text.asBytes());
		return;
	}
	out.push(1);
}

function writeRow(ref out: Vec<uint8>, row: Readonly<Row>): void {
	if (row.value.kind === Kind.Text) {
		writeText(out, row.value.text.asBytes());
		return;
	}
	out.push(1);
}

function shown(out: Vec<uint8>): string {
	let s = `${out.length}`;
	for (let i = 0; i < out.length; i += 1) s += " " + (out[i] < 10 ? `${out[i]}` : String.fromCharCode(out[i]));
	return s;
}

let direct: Vec<uint8> = [];
const v: Value = { kind: Kind.Text, text: "ab" + String(9) };
writeValue(direct, v);
let nested: Vec<uint8> = [];
const r: Row = { id: 1, value: { kind: Kind.Text, text: "xyz" + String(9) } };
writeRow(nested, r);
let long: Vec<uint8> = [];
writeValue(long, { kind: Kind.Long, long: 3 });
console.log(`direct ${shown(direct)} | nested ${shown(nested)} | long ${shown(long)}`);
