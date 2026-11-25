// @stdout: found 1
// @stdout: set true
class N { v: int32 = 1; }
function line(d: N): int32 { return d.v; }
function each(cb: (n: N) => void): void { cb(new N()); }
function found(): int32 {
	let decl: N | null = null;
	each((n: N): void => { if (decl == null) decl = n; });
	if (decl == null) return -1;
	return line(decl);
}
function set(): boolean {
	let decl: N | null = null;
	each((n: N): void => { decl = n; });
	return decl != null;
}
console.log("found", found());
console.log("set", set());
