// @stdout: bytes 250 250 250 250 | slice 5 5 5 | whole 10 10 10 | grow 5 250 | text 153 153 153 | deep 5 10 | borrow 10 10 | temp 10 5
function churn(): int32 {
	const junk: string[] = [];
	for (let i = 0; i < 64; i++) junk.push("x" + i.toString() + "y");
	const nums: int32[][] = [];
	for (let i = 0; i < 64; i++) nums.push([9, 9, 9, 9, 9, 9, 9, 9]);
	return junk.length + nums.length;
}

function sumBytes(v: Readonly<Span<uint8>>): int32 {
	let sum = 0;
	for (let i = 0; i < v.length; i++) sum = sum + v[i];
	return sum;
}

function sumInts(v: Readonly<Span<int32>>): int32 {
	let sum = 0;
	for (let i = 0; i < v.length; i++) sum = sum + v[i];
	return sum;
}

function four(): int32[] {
	const a: int32[] = [];
	for (let i: int32 = 1; i <= 4; i++) a.push(i);
	return a;
}

let s = "ab" + (7).toString();
let ga: int32[] = four();

function bytesDirect(v: Readonly<Span<uint8>>): int32 {
	s = "";
	churn();
	return sumBytes(v);
}

function bytesViaClosure(v: Readonly<Span<uint8>>, kill: () => void): int32 {
	kill();
	churn();
	return sumBytes(v);
}

class Box {
	t: string = "ab" + (7).toString();
	a: int32[] = four();
}

function bytes(): string {
	const direct = bytesDirect(s.asBytes());
	s = "ab" + (7).toString();
	const closure = bytesViaClosure(s.asBytes(), (): void => { s = ""; });
	let t = "ab" + (7).toString();
	const captured = bytesViaClosure(t.asBytes(), (): void => { t = ""; });
	const b = new Box();
	const field = bytesViaClosure(b.t.asBytes(), (): void => { b.t = ""; });
	return `bytes ${direct} ${closure} ${captured} ${field}`;
}

function intsDirect(v: Readonly<Span<int32>>): int32 {
	ga = [];
	churn();
	return sumInts(v);
}

function intsViaClosure(v: Readonly<Span<int32>>, kill: () => void): int32 {
	kill();
	churn();
	return sumInts(v);
}

function slice(): string {
	ga = four();
	const direct = intsDirect(ga[1..3]);
	ga = four();
	const closure = intsViaClosure(ga[1..3], (): void => { ga = []; });
	const b = new Box();
	const field = intsViaClosure(b.a[1..3], (): void => { b.a = []; });
	return `slice ${direct} ${closure} ${field}`;
}

function whole(): string {
	ga = four();
	const direct = intsDirect(ga);
	let local = four();
	const captured = intsViaClosure(local, (): void => { local = []; });
	const b = new Box();
	const field = intsViaClosure(b.a, (): void => { b.a = []; });
	return `whole ${direct} ${captured} ${field}`;
}

function growThenSum(a: int32[], v: Readonly<Span<int32>>): int32 {
	for (let i: int32 = 0; i < 3000; i += 1) a.push(i);
	churn();
	return sumInts(v);
}

function appendThenSum(v: Readonly<Span<uint8>>): int32 {
	for (let i = 0; i < 3000; i += 1) s += "x";
	churn();
	return sumBytes(v);
}

function grow(): string {
	const xs = four();
	const sliced = growThenSum(xs, xs[1..3]);
	s = "ab" + (7).toString();
	const appended = appendThenSum(s.asBytes());
	return `grow ${sliced} ${appended}`;
}

function sumChars(v: Readonly<Span<char>>): int32 {
	let sum = 0;
	for (let i = 0; i < v.length; i++) sum = sum + (v[i] as int32);
	return sum;
}

function textDirect(v: Readonly<Span<char>>): int32 {
	s = "";
	churn();
	return sumChars(v);
}

function textViaClosure(v: Readonly<Span<char>>, kill: () => void): int32 {
	kill();
	churn();
	return sumChars(v);
}

class Deep {
	box: Box = new Box();
}

function head(xs: int32[]): Borrow<int32[]> {
	return xs;
}

function text(): string {
	s = "ab" + (7).toString();
	const direct = textDirect(s[1..3]);
	let t = "ab" + (7).toString();
	const captured = textViaClosure(t[1..3], (): void => { t = ""; });
	const b = new Box();
	const field = textViaClosure(b.t[1..3], (): void => { b.t = ""; });
	return `text ${direct} ${captured} ${field}`;
}

function deep(): string {
	const d = new Deep();
	const sliced = intsViaClosure(d.box.a[1..3], (): void => { d.box.a = []; });
	const e = new Deep();
	const whole = intsViaClosure(e.box.a, (): void => { e.box.a = []; });
	return `deep ${sliced} ${whole}`;
}

function borrow(): string {
	const b = new Box();
	const viaCall = intsViaClosure(head(b.a), (): void => { b.a = []; });
	ga = four();
	const viaGlobal = intsDirect(head(ga));
	return `borrow ${viaCall} ${viaGlobal}`;
}

function temp(): string {
	const whole = intsViaClosure(four(), (): void => { ga = []; });
	const sliced = intsViaClosure(four()[1..3], (): void => { ga = []; });
	return `temp ${whole} ${sliced}`;
}

console.log(`${bytes()} | ${slice()} | ${whole()} | ${grow()} | ${text()} | ${deep()} | ${borrow()} | ${temp()}`);
