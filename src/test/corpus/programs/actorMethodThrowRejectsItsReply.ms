// @stdout: held: ping 1, then caught no
// @stdout: group: caught no, alive 1
// @stdout: string reply: caught no text
// @stdout: array reply: caught no list
// @stdout: after it: 1 2 ok 3
// @exit: 0
// @xfail(raiser): the Raiser VM has no actors: stdout empty, exit 1
// note: an actor method that throws without suspending rejects its own reply, so the caller's catch at that await sees the error and no other await does; the calls sent around it keep their values (old compiler on C: the call resolved with the default value and the error surfaced at the next await on that thread, and a suspending call dispatched after it aborted)
import { stop, ExitReason } from "std/actor";

actor Tally {
	ping(): int32 { return 1; }
	slow(): int32 { await sleepAsync(5); return 2; }
	fails(): int32 { throw new Error("no"); }
	text(ok: boolean): string { if (!ok) throw new Error("no text"); return "ok"; }
	list(ok: boolean): int32[] { if (!ok) throw new Error("no list"); return [1, 2, 3]; }
}

async function held(w: Tally, v: Tally): Promise<string> {
	const q = v.fails();
	let first = "";
	try { first = `ping ${await w.ping()}`; } catch (e) { first = `ping threw ${(e as Error).message}`; }
	try { return `${first}, then gave ${await q}`; } catch (e) { return `${first}, then caught ${(e as Error).message}`; }
}

async function group(w: Tally, v: Tally): Promise<string> {
	let seen = "";
	try { const rs = await Promise.all([w.slow(), v.fails()]); seen = `gave ${rs[0]}`; } catch (e) { seen = `caught ${(e as Error).message}`; }
	return `${seen}, alive ${await w.ping()}`;
}

async function main(): Promise<void> {
	const w = new Tally();
	const v = new Tally();
	console.log(`held: ${await held(w, v)}`);
	console.log(`group: ${await group(w, v)}`);
	try { console.log(`string reply: ${await v.text(false)}`); } catch (e) { console.log(`string reply: caught ${(e as Error).message}`); }
	try { const xs = await v.list(false); console.log(`array reply: ${xs.length}`); } catch (e) { console.log(`array reply: caught ${(e as Error).message}`); }
	const xs = await v.list(true);
	console.log(`after it: ${await v.ping()} ${await v.slow()} ${await v.text(true)} ${xs.length}`);
	stop(w.pid, ExitReason.Normal);
	stop(v.pid, ExitReason.Normal);
}

await main();
