// @columns: mixed
// @stdout: held: the error it throws is still held on the wasm side, so the copy JS receives would stop seeing its writes: throw a copy nothing else holds, as in new Error(e.message)
// @stdout: fresh 2
// @stdout: fresh async 4
import { holdAndThrow, fresh, freshAsync, KeptError } from "./errorHeldEscapeWasm";

async function run(): Promise<void> {
	try {
		holdAndThrow();
	} catch (e) {
		console.log(`held: ${(e as Error).message}`);
	}
	try {
		fresh();
	} catch (e) {
		console.log(`${(e as Error).message} ${(e as KeptError).n}`);
	}
	try {
		await freshAsync();
	} catch (e) {
		console.log(`${(e as Error).message} ${(e as KeptError).n}`);
	}
}

run();
