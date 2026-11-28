// @stdout: 4 | kept 2
// An element store into a value array names the place holding it: a reader whose chain stores into a module
// registry's array leaves the struct it reads uncopied, while a store into the parameter's own field through the
// module variable it came from still keeps the parameter's value.
struct Registry { indices: Vec<int32>; }
let registry: Registry = { indices: [0, 0, 0] };
function note(k: int32): void { registry.indices[k] = k; }

struct Layout { levels: Vec<int32>; lines: Vec<int32>; }
function decorations(this l: Layout): int32 {
	note(1);
	return (l.levels.length as int32) + (l.lines.length as int32);
}
class Entry { layout: Layout = { levels: [1, 2], lines: [3, 4] }; }
const entry = new Entry();

let gl: Layout = { levels: [2, 3], lines: [] };
function kept(this l: Layout): int32 {
	gl.levels[0] = 9;
	return l.levels[0];
}

console.log(`${entry.layout.decorations()} | kept ${gl.kept()}`);
