// A call through a NoThrow<F> value calls the function it held before its arguments ran, even when an
// argument reassigns the variable.
//
// @stdout: 2 2

type Step = NoThrow<CFunction<(n: int32) => int32>>;
function a(x: int32): int32 { return x + 1; }
function b(x: int32): int32 { return x + 100; }

let moduleStep: Step = a;
function swapModule(x: int32): int32 { moduleStep = b; return x; }

function local(): int32 {
	let step: Step = a;
	const swap = (x: int32): int32 => { step = b; return x; };
	return step(swap(1));
}

console.log(`${moduleStep(swapModule(1))} ${local()}`);
