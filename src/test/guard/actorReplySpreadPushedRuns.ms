// An actor replies with a local that holds spread copies pushed into it
//
// INVARIANT (ULTRALOCK V2): a spread of scalars is a copy, so a local built by pushing spreads (bare, in a
//   struct literal, from a loop over the actor's rows) is a local nothing else keeps and crosses as a reply.
//   Pushing the state itself, with no spread, stays refused: actorReplyStateRejects.ms (`pushedState`).
//
// RED MEANS: the sole-owner check treats a pushed spread as not fresh again. Old output: "the reply of
//   'pushedSpread' may cross to the caller while the actor still reaches it — 'out' is not the sole owner —
//   the argument passed into 'out.push' at 12:12 is not a fresh value".
//   Proven red 2026-11-22: with `storedFresh` in src/checker/effects.ms returning false for a spread, a
//   builder-built compiler fails this guard [drc] and [js] with the old message at the `pushedSpread`
//   reply (29:12); the host msc passes both.
//
// GUARD-JS

import { stop, ExitReason } from "std/actor";

struct Row { key: Vec<uint8>; }

actor Holder {
	keys: Vec<uint8> = [1, 2];
	rows: Vec<Row> = [{ key: [3, 4, 5] }];

	direct(): Vec<uint8> { return [...this.keys]; }
	pushedLiteral(): Vec<Vec<uint8>> {
		let out: Vec<Vec<uint8>> = [];
		out.push([1, 2]);
		return out;
	}
	pushedSpread(): Vec<Vec<uint8>> {
		let out: Vec<Vec<uint8>> = [];
		out.push([...this.keys]);
		return out;
	}
	pushedInLiteral(): Vec<Row> {
		let out: Vec<Row> = [];
		for (const row of this.rows) {
			out.push({ key: [...row.key] });
		}
		return out;
	}
}

async function main(): Promise<void> {
	const h = new Holder();
	const direct = await h.direct();
	const literal = await h.pushedLiteral();
	const spread = await h.pushedSpread();
	const rows = await h.pushedInLiteral();
	stop(h.pid, ExitReason.Normal);
	const got = `${direct.length} ${literal[0].length} ${spread[0].length} ${rows[0].key.length}`;
	if (got != "2 2 2 3") throw new Error(`spread pushed: ${got}`);
	console.log("GUARD-OK");
}

await main();
