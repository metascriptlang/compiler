export class First extends Error {
	n: int32;
	constructor(m: string, n: int32) {
		super(m);
		this.n = n;
	}
}

export class Second extends Error {
	n: int32;
	constructor(m: string, n: int32) {
		super(m);
		this.n = n;
	}
}

@wasm
export function swap(f: (x: int32) => int32): int32 {
	try {
		return f(1);
	} catch (e) {
		throw new Second(e.message, 2);
	}
}

@wasm
export function same(f: (x: int32) => int32): int32 {
	try {
		return f(1);
	} catch (e) {
		throw e;
	}
}
