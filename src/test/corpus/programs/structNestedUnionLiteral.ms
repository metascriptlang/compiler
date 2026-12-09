// @stdout: fn 4 7 | lit 8 9 2 | local 5 6 | arr 3 42
// note: an object literal given where a union holding a nested scalar struct is expected builds the struct arm the checker chose for it, whether it is an argument, a local or an array element, so a reader narrowed to the struct finds its parts laid as that struct lays them
struct Vec3 { x: int32; y: int32; z: int32; }
struct Frame { origin: Vec3; size: Vec3; id: int32; }

function apply(f: Frame, next: Frame | ((v: Frame) => Frame)): Frame {
	if (typeof next === "function") return next(f);
	return next;
}

function area(v: Frame | int32): int32 {
	if (typeof v === "number") return v;
	return v.size.x + v.size.y;
}

function main(): void {
	const base: Frame = { origin: { x: 1, y: 2, z: 3 }, size: { x: 3, y: 4, z: 0 }, id: 1 };
	const grown = apply(base, (p: Frame): Frame => {
		let n = p;
		n.size.x += p.origin.x;
		n.id = 7;
		return n;
	});
	const lit = apply(base, { origin: { x: 0, y: 0, z: 0 }, size: { x: 8, y: 9, z: 0 }, id: 2 });
	const u: Frame | int32 = { origin: { x: 5, y: 6, z: 0 }, size: { x: 1, y: 1, z: 0 }, id: 3 };
	const local = typeof u === "number" ? "num" : `${u.origin.x} ${u.origin.y}`;
	const arr: (Frame | int32)[] = [{ origin: { x: 0, y: 0, z: 0 }, size: { x: 1, y: 2, z: 0 }, id: 4 }, 42];
	console.log(`fn ${grown.size.x} ${grown.id}`, "|", `lit ${lit.size.x} ${lit.size.y} ${lit.id}`, "|", `local ${local}`, "|", `arr ${area(arr[0])} ${area(arr[1])}`);
}
main();
