export class CbError extends Error {
	code: int32;
	tag: string | null;
	constructor(m: string, code: int32, tag: string | null) {
		super(m);
		this.code = code;
		this.tag = tag;
	}
}

@wasm
export function describe(f: (x: int32) => int32): string {
	try {
		return `ok ${f(1)}`;
	} catch (e) {
		const c = e instanceof CbError;
		if (c) return `${c} ${e.message} ${(e as CbError).code} ${(e as CbError).tag}`;
		return `${c} ${e.message} ${e.name}`;
	}
}

@wasm
export function bump(f: (x: int32) => int32): int32 {
	try {
		return f(1);
	} catch (e) {
		if (e instanceof CbError) (e as CbError).code = (e as CbError).code + 1;
		throw e;
	}
}
