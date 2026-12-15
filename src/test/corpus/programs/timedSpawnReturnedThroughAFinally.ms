// @skip-raiser
// @stdout: timed 25 fin
// @stdout: caught late fin
// @exit: 0
// note: an awaited spawn with a timeout, returned from inside a try whose finally runs, gives its
// value after the finally, and a throw in that finally rejects in its place.

let log = "";
function square(n: int32): int32 { return n * n; }

async function timed(raise: boolean): Promise<int32> {
	try {
		return await spawn((): int32 => square(5), { timeout: 5000 });
	} finally {
		log += "fin";
		if (raise) throw new Error("late");
	}
}

console.log(`timed ${await timed(false)} ${log}`);
log = "";
try { await timed(true); } catch (e) { console.log(`caught ${e.message} ${log}`); }
