// @stdout: 4
// @stdout: wrapped true first 1 inner plain
// @stdout: bare null true deep 5
import { run, StepError, WrapError } from "./errorCauseEscapeWasm";

function show(n: int32): void {
	try {
		console.log(`${run(n)}`);
	} catch (e) {
		const w = e as WrapError;
		const c = w.cause;
		const inner = w.inner;
		const innerStep = inner instanceof StepError ? `${(inner as StepError).step}` : "-";
		if (c == null) console.log(`${w.message} null ${inner instanceof StepError} ${inner.message} ${innerStep}`);
		else console.log(`${w.message} ${c instanceof StepError} ${c.message} ${(c as StepError).step} ${inner.message}`);
	}
}

show(4);
show(0);
show(1);
