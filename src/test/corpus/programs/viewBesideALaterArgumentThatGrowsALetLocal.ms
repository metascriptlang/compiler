// @stdout: true | 4 64 | 2
struct Store { version: uint8[]; }

function zeros(n: int32): uint8[] {
	let out: uint8[] = [];
	for (let i = 0; i < n; i++) out.push(0);
	return out;
}

function renewed(): uint8[] {
	let out: uint8[] = [7];
	out = [];
	out.push(1);
	out.push(2);
	return out;
}

function same(a: Readonly<Span<uint8>>, b: Readonly<Span<uint8>>): boolean {
	if (a.length != b.length) { return false; }
	for (let i = 0; i < a.length; i++) { if (a[i] != b[i]) { return false; } }
	return true;
}

function count(a: Readonly<Span<uint8>>, b: Readonly<Span<uint8>>): string { return `${a.length} ${b.length}`; }

function isFresh(this store: Store): boolean {
	return same(store.version, zeros(4));
}

const s: Store = { version: zeros(4) };
console.log(`${s.isFresh()} | ${count(s.version, zeros(64))} | ${renewed().length}`);
