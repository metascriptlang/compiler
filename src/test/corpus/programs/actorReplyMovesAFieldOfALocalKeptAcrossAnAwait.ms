// @stdout: lifted 200 1
// @stdout: lifted 200 1
// @stdout: lifted 200 1
// @stdout: json 200 q
// @stdout: json 200 q
// @stdout: json 200 q
// @exit: 0
// note: `move answered.body` out of a struct local that lives across an await empties the field, as the same move of a local that does not live across one does, so the reply carries the only reference to the cyclic graph and the actor keeps none (NIM-REF AN-34: an explicit move empties its slot; old compiler: the field was shared, the reply crossed with the actor's count still on it, `200 1` then `M1 owner violation at free`). A JSON body held the same way behaves the same. A field one struct deeper is not covered: the frame copies the struct out of a lifted temporary (inbox 2026-11-20-a-value-local-kept-across-an-await-is-copied-at-its-last-read-and-the-frame-keeps-a-count). The builder awaits an author async function, not `Promise.resolve`: a reply `move` must prove its root the sole owner of a fresh graph (ULTRALOCK V2), and the checker charges a builder that awaits the std native `Promise.resolve` as a side effect (NIM-REF AN-2)
import { JsonValue } from "std/serialize/json/types";
import { jsonString } from "std/serialize/json/builder";
class Node { next: Node | null = null; n: int32 = 1; }
struct Answer { status: int32; body: Node; }
struct JsonAnswer { status: int32; body: JsonValue; }

async function tick(): Promise<void> { }

async function build(): Promise<Answer> {
	const a = new Node();
	a.next = new Node();
	await tick();
	return { status: 200, body: a };
}

actor Reader {
	read(): Answer {
		let answered = await build();
		await Promise.resolve(0);
		return { status: answered.status, body: move answered.body };
	}
	readJson(name: string): JsonAnswer {
		let answered: JsonAnswer = { status: 200, body: jsonString(name) };
		await Promise.resolve(0);
		return { status: answered.status, body: move answered.body };
	}
}

async function main(): Promise<void> {
	const r = new Reader();
	for (let i = 0; i < 3; i += 1) { const a = await r.read(); console.log(`lifted ${a.status} ${a.body.n}`); }
	for (let i = 0; i < 3; i += 1) { const a = await r.readJson("q"); console.log(`json ${a.status} ${a.body.asString()}`); }
}

await main();
