export class StepError extends Error {
	step: int32;
	constructor(m: string, step: int32) {
		super(m);
		this.step = step;
	}
}

export class WrapError extends Error {
	cause: Error | null;
	inner: Error;
	constructor(m: string, cause: Error | null, inner: Error) {
		super(m);
		this.cause = cause;
		this.inner = inner;
	}
}

@wasm
export function run(n: int32): int32 {
	if (n == 0) throw new WrapError("wrapped", new StepError("first", 1), new Error("inner plain"));
	if (n == 1) throw new WrapError("bare", null, new StepError("deep", 5));
	return n;
}
