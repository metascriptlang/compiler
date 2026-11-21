struct Spec {
	to: float64;
	durationMs: float64;
	velocity: float64;
	count: int32;
	children: Spec[];
}
struct Small { to: float64; children: Spec[]; }
class Run {
	spec: Spec;
	children: Run[] = [];
	to: float64;
	constructor(spec: Spec) {
		this.spec = spec;
		this.to = spec.to;
		for (const child of spec.children) {
			this.children.push(new Run(child));
		}
	}
}
class Hold {
	kids: Spec[];
	constructor(s: Small) { this.kids = s.children; }
}
function total(r: Run): float64 { let t = r.to; for (const c of r.children) t += total(c); return t; }
function count(sink s: Spec): int32 { const kids = s.children; return kids.length + s.count; }
const leaf: Spec = { to: 2, durationMs: 1, velocity: 0, count: 1, children: [] };
const root: Spec = { to: 1, durationMs: 1, velocity: 0, count: 2, children: [leaf, leaf] };
const r = new Run(root);
console.log(`run total ${total(r)} kids ${r.children.length} root kids ${root.children.length}`);
const small: Small = { to: 3, children: [leaf] };
const h = new Hold(small);
console.log(`hold ${h.kids.length} small ${small.children.length}`);
console.log(`sink ${count({ to: 0, durationMs: 0, velocity: 0, count: 4, children: [leaf, leaf, leaf] })}`);
