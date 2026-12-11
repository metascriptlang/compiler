// @stdout: method 14 | function 14 | direct 14
// A module Vec read before the module finished initializing is checked for it between the operands of a call, so
// the view argument's data pointer and span are bound to locals first: a callee that grows the Vec through its
// `ref` parameter still reads the view's own elements.
struct B { levels: Vec<int32>; }
struct L { bidi: B; }

function fill(levels: Readonly<Span<int32>>, ref out: Vec<int32>): int32 {
	let sum: int32 = 0;
	for (let k = 0; k < (levels.length as int32); k++) { out.push(levels[k] + 100); sum += levels[k]; }
	return sum;
}

let gl: L = { bidi: { levels: [2, 3, 4, 5] } };
function viaMethod(this l: L): int32 {
	return fill(gl.bidi.levels[0..4], gl.bidi.levels);
}

let gm: L = { bidi: { levels: [2, 3, 4, 5] } };
function viaFunction(): int32 {
	return fill(gm.bidi.levels[0..4], gm.bidi.levels);
}

let gv: Vec<int32> = [2, 3, 4, 5];
function grow(levels: Readonly<Span<int32>>, ref out: Vec<int32>): int32 {
	return fill(levels, out);
}
function viaDirect(this l: L): int32 {
	return grow(gv[0..4], gv);
}

const l: L = { bidi: { levels: [2, 3] } };
console.log(`method ${l.viaMethod()} | function ${viaFunction()} | direct ${l.viaDirect()}`);
