// @stdout: generic 28 4 | plain 28 4 | local 28 4 | nested 28 4 | named 28 ab | fallback 0 0
// note: a struct of scalars moved out of a narrowed Result into a value the frame holds leaves its cell in the Result, which releases it, so the Raiser ends with no live object, as C does.
struct TitleStrip { height: float64; leading: float64; }
struct Named { height: float64; name: string; }
struct SurfaceValue<T> { value: T; }

function decoded<T>(text: string): T {
	const read = JSON.parse<SurfaceValue<T>>(text);
	if (!read.ok) throw new Error("did not decode");
	return read.value.value;
}

function made(ok: boolean): Result<TitleStrip, string> {
	return ok ? Result.ok({ height: 28, leading: 4 }) : Result.err("none");
}

function plain(ok: boolean): TitleStrip {
	const read = made(ok);
	if (!read.ok) return { height: 0, leading: 0 };
	return read.value;
}

function local(): TitleStrip {
	const read = made(true);
	if (!read.ok) return { height: 0, leading: 0 };
	const v = read.value;
	return { height: v.height, leading: v.leading };
}

function nested(text: string): TitleStrip {
	const read = JSON.parse<SurfaceValue<TitleStrip>>(text);
	if (!read.ok) throw new Error("did not decode");
	const v = read.value;
	return v.value;
}

const g = decoded<TitleStrip>(`{"value":{"height":28,"leading":4}}`);
const p = plain(true);
const l = local();
const n = nested(`{"value":{"height":28,"leading":4}}`);
const s = decoded<Named>(`{"value":{"height":28,"name":"ab"}}`);
const f = plain(false);
console.log(`generic ${g.height} ${g.leading} | plain ${p.height} ${p.leading} | local ${l.height} ${l.leading} | nested ${n.height} ${n.leading} | named ${s.height} ${s.name} | fallback ${f.height} ${f.leading}`);
