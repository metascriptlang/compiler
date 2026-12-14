// @stdout: local copy: q 3
// @stdout: array: q q 3
// @stdout: returned: r 4
// @stdout: parameter: p 5
// @stdout: element: e 6 f
// @stdout: converted: pv
// note: a `match` arm whose C struct omits its one-value discriminant keeps that field in its cell, so its parts sit at other offsets there than in the C struct: such an arm is held as a cell and copied through the cell, never through an address. Covered: a narrowed arm copied into a local, into an array twice, returned, passed, read back from an element, and an object converted into an arm of strings.
enum K { R, P }
struct G = match (kind: K) { K.R => { y: string }, K.P => { w: string, x: int32 } };
struct Pair = match (ok: boolean) { true => { value: string }, false => { error: string } };

function hold<T>(v: T): T[] { return [v, v]; }

function localCopy(): string {
	const g: G = { kind: K.P, w: "q", x: 3 };
	if (g.kind == K.P) { const h = g; return `${h.w} ${h.x}`; }
	return "none";
}

function array(): string {
	const g: G = { kind: K.P, w: "q", x: 3 };
	if (g.kind == K.P) { const xs = [g, g]; return `${xs[0].w} ${xs[1].w} ${xs[1].x}`; }
	return "none";
}

function made(): G { return { kind: K.P, w: "r", x: 4 }; }

function returned(): string {
	const g = made();
	return g.kind == K.P ? `${g.w} ${g.x}` : "none";
}

function describe(g: G): string { return g.kind == K.P ? `${g.w} ${g.x}` : g.y; }

function parameter(): string {
	const g: G = { kind: K.P, w: "p", x: 5 };
	return describe(g);
}

function element(): string {
	const g: G = { kind: K.P, w: "e", x: 6 };
	if (g.kind == K.P) {
		const xs = hold(g);
		const second = xs[1];
		return `${second.w} ${second.x} ${xs[0].w == "e" ? "f" : "t"}`;
	}
	return "none";
}

function pairText(p: Pair): string { return p.ok ? p.value : p.error; }

function converted(): string {
	const o: { ok: true; value: string } = { ok: true, value: "pv" };
	const p: Pair = o;
	return pairText(p);
}

console.log("local copy:", localCopy());
console.log("array:", array());
console.log("returned:", returned());
console.log("parameter:", parameter());
console.log("element:", element());
console.log("converted:", converted());
