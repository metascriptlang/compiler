// @stdout: left -1
// @stdout: Error: unhandled rejection: no
// @exit: 1
// @skip-js: Node reports the unhandled rejection itself (ERR_UNHANDLED_REJECTION on stderr, exit 1), so the output differs from C's byte for byte (ULTRALOCK T1)
// note: a lending actor CALL whose method throws and whose promise the scope leaves without awaiting is joined at the scope exit and still reported as an unhandled rejection, exit 1: the join waits for the reply without observing its failure (ULTRALOCK V6, T1)
class State { count: int32 = 0; }

actor Worker {
	fails(s: State, sent: int32): int32 { await sleepAsync(5); if (s.count >= sent) throw new Error("no"); return 0; }
}

async function leaves(w: Worker, st: State): Promise<int32> {
	const p = w.fails(st, st.count);
	if (st.count >= 0) return -1;
	return await p;
}

async function main(): Promise<void> {
	const w = new Worker();
	const st = new State();
	console.log(`left ${await leaves(w, st)}`);
}

await main();
