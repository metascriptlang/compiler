// @skip-js: a sync function awaits here, which the JS backend refuses (no blocking wait on JS, checker/syncAwait.ms); the program pins the native sync-context await
// @xfail(raiser): the Raiser's synchronous wait runs the queued callbacks but not the one the nested wait queues (read 'a0a1a2(qo)[o]'); card 2026-12-03-raiser-a-sync-await-inside-a-callback-run-during-another-sync-await-drops-the-rest-of-the-callback
// @stdout: a0a1a2(qo)(qn)[n][o]
// note: A synchronous await of a settled promise returns after the callbacks queued before it ran. One of those callbacks awaits the same way: its wait consumes the outer wait's marker, and the outer wait stops there.

let log = "";

function inner(tag: string): int32 {
	Promise.resolve(0).then((v: int32): void => { log += "(q" + tag + ")"; });
	const v = await Promise.resolve(1);
	log += "[" + tag + "]";
	return v;
}

function main2(): void {
	for (let i = 0; i < 3; i++) {
		Promise.resolve(i).then((v: int32): void => {
			log += "a" + v.toString();
			if (v == 1) inner("n");
		});
	}
	inner("o");
	console.log(log);
}

main2();
