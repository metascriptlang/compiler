// @stdout: 7 3 7 | 2 30 2 | 5 2 5 | 3 16 24 | 12 15
// note: a typed array's length, byteOffset and byteLength read through Readonly<Buffer> and Readonly<TypedArray> views, as fetch's body parser reads them; the values are the subarray's, not its buffer's.
function describe(b: Readonly<Buffer>): string { return `${b.length} ${b.byteOffset} ${b.byteLength}`; }
function describeBytes(a: Readonly<Uint8Array>): string { return `${a.length} ${a.byteOffset} ${a.byteLength}`; }
function describeDoubles(a: Readonly<Float64Array>): string { return `${a.length} ${a.byteOffset} ${a.byteLength}`; }
function total(pieces: Readonly<Buffer[]>): number {
	let sum: number = 0;
	for (const piece of pieces) sum += piece.length;
	return sum;
}

const whole = Buffer.alloc(32);
const words = new Float64Array(new ArrayBuffer(64), 16, 3);
const rows = [
	describe(whole.subarray(3, 10)),
	describe(whole.subarray(30)),
	describeBytes(new Uint8Array(new ArrayBuffer(8), 2, 5)),
	describeDoubles(words),
	`${total([Buffer.alloc(4), Buffer.alloc(8)])} ${total([whole.subarray(1, 16)])}`,
];
console.log(rows.join(" | "));
