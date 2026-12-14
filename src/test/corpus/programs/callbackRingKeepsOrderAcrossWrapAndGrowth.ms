// @skip-js: a sync function awaits here, which the JS backend refuses (no blocking wait on JS, checker/syncAwait.ms); the program pins the native sync-context await
// @stdout: ring 300 bad 0
// note: The loop's callback queue runs callbacks in the order they were queued while its head moves past the start of its buffer and while the buffer grows with items wrapped.

let next = 0;
let bad = 0;

function queueRange(from: int32, count: int32): void {
	for (let i = from; i < from + count; i++) {
		Promise.resolve(i).then((v: int32): void => {
			if (v != next) bad++;
			next++;
		});
	}
}

function settle(): void {
	await Promise.resolve(0);
}

function main2(): void {
	queueRange(0, 5);
	settle();
	queueRange(5, 7);
	settle();
	queueRange(12, 40);
	settle();
	queueRange(52, 3);
	settle();
	queueRange(55, 245);
	settle();
	console.log(`ring ${next} bad ${bad}`);
}

main2();
