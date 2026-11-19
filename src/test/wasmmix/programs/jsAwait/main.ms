// @columns: js, mixed
// @stdout: start
// @stdout: after run
// @stdout: 20
// @stdout: hi! some none 9007199254740993 none 5
// @stdout: caught [bad x]
// @stdout: rejected bad y true
// @stdout: threw at the call [sync z]
// @stdout: 22
// @stdout: done
import { doubled, described, recovered, failing, syncThrow, together } from "./jsAwaitWasm";

when (js) {
	extern function isLastRejection(e: Error): boolean from "(globalThis.jsAwaitLast === #)";
}

async function run(): Promise<void> {
	console.log(`${await doubled(5)}`);
	console.log(await described("hi"));
	console.log(await recovered("x"));
	try {
		await failing("y");
	} catch (e) {
		console.log(`rejected ${e.message} ${isLastRejection(e)}`);
	}
	console.log(await syncThrow("z"));
	console.log(`${await together(5)}`);
}

console.log("start");
run().then(() => { console.log("done"); });
console.log("after run");
