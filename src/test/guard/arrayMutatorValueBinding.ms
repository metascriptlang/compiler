// GUARD-CHECK-FAIL cannot mutate value-type parameter 'v'
// GUARD-CHECK-FAIL cannot mutate value-type parameter 'w'
// GUARD-CHECK-FAIL cannot mutate value-type parameter 'x'
// GUARD-CHECK-FAIL cannot mutate value-type parameter 'y'
// GUARD-CHECK-FAIL cannot mutate value-type loop variable 'p'

function f(v: Vec<int32>): int32 {
	v.push(1); // GUARD-REFUSED
	return v.length;
}

function g(w: Vec<float64>): int32 {
	w.sort(); // GUARD-REFUSED
	return w.length;
}

function h(vv: Vec<Vec<int32>>): int32 {
	for (const p of vv) {
		p.push(7); // GUARD-REFUSED
	}
	return vv.length;
}

function k(x: Vec<number>): number {
	x.sort(); // GUARD-REFUSED
	return x.length;
}

function m(y: Vec<string>): number {
	y.fill("z"); // GUARD-REFUSED
	return y.length;
}
