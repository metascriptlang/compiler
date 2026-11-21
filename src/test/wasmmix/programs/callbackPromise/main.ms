// @columns: js, mixed
// @stdout: 41
// @stdout: HI!
// @stdout: 5 -1
// @stdout: noted 7
// @stdout: caught bad x
// @stdout: 30
// @stdout: done
import { relay, relayText, relayMaybe, relayVoid, relayFail, relayBoth } from "./callbackPromiseWasm";

let noted = "";

async function run(): Promise<void> {
	console.log(`${await relay(async (n: int32): Promise<int32> => n * 2, 20)}`);
	console.log(await relayText(async (s: string): Promise<string> => s.toUpperCase(), "hi"));
	console.log(await relayMaybe(async (n: int32): Promise<int32 | null> => n % 2 == 0 ? n + 1 : null));
	const v = await relayVoid(async (): Promise<void> => { noted = "noted"; });
	console.log(`${noted} ${v}`);
	console.log(await relayFail(async (label: string): Promise<int32> => { throw new Error(`bad ${label}`); }));
	console.log(`${await relayBoth(async (n: int32): Promise<int32> => n * 10)}`);
}

await run();
console.log("done");
