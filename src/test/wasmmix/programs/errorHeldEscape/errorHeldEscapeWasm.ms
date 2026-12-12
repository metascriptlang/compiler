export class KeptError extends Error {
	n: int32;
	constructor(m: string, n: int32) {
		super(m);
		this.n = n;
	}
}

let kept: KeptError | null = null;

@wasm
export function holdAndThrow(): int32 {
	kept = new KeptError("held", 1);
	throw kept!;
}

@wasm
export function fresh(): int32 {
	throw new KeptError("fresh", 2);
}

@wasm
export async function freshAsync(): Promise<int32> {
	throw new KeptError("fresh async", 4);
}
