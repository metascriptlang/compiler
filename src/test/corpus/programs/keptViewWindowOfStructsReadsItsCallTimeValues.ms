// @xfail(js): the JS snapshot of a view of struct elements shares the element objects, so it reads the callee's in-place store (inbox 2026-12-14-js-view-snapshot-of-struct-elements-reads-a-later-in-place-store)
// @xfail(esm): as js
// @stdout: struct 30 live 500
struct P { a: int32; b: int32; }

function growThenSumPoints(view: Readonly<Span<P>>, ps: P[]): int32 {
	ps[1] = { a: 500, b: 0 };
	ps.push({ a: 0, b: 0 });
	let s: int32 = 0;
	for (let i: int32 = 0; i < view.length; i += 1) s += view[i].a + view[i].b;
	return s;
}

function structs(): void {
	const ps: P[] = [{ a: 1, b: 2 }, { a: 10, b: 20 }, { a: 100, b: 200 }];
	const r = growThenSumPoints(ps[1..2], ps);
	console.log(`struct ${r} live ${ps[1].a}`);
}

structs();
