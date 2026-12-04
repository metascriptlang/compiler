export struct Gauge { lo: uint8; on: boolean; hi: float64; n: int32; }

export function advance(ref g: Gauge, step: float64): void {
	g.lo += 1;
	g.on = !g.on;
	g.hi = g.hi + step;
	g.n = g.n * 2 + 1;
}

export function reset(out g: Gauge): void {
	g = { lo: 0, on: true, hi: 0.5, n: 1 };
}

export function bumpLo(this ref g: Gauge): void {
	g.lo += 2;
}

export function stepThrough(g: Ptr<Gauge>, step: float64): Ptr<Gauge> {
	g[].hi = g[].hi + step;
	g[].n = g[].n + 100;
	return g;
}
