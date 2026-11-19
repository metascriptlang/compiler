// @serial
// @skip-raiser: the raiser tier of std/core/math has no random
// @stdout: tasks 16 in range 16 first draws apart 16
// note: Math.random keeps one generator per thread and seeds it on that thread's first call.
//   Each of sixteen tasks returns its first draw after checking that 20000 draws stay in
//   [0, 1) and none repeats the one before; a task that fails its own check returns -1.
//   Two tasks on one thread continue one sequence and two threads seed apart, so no two
//   first draws are equal: a seed taken from the clock alone gives every thread that
//   starts in the same second the same sequence.

function firstOfDraws(count: int32): float64 {
	const first = Math.random();
	if (first < 0 || first >= 1) return -1;
	let last = first;
	for (let i = 1; i < count; i++) {
		const next = Math.random();
		if (next < 0 || next >= 1 || next == last) return -1;
		last = next;
	}
	return first;
}

async function run(): Promise<void> {
	const tasks: Promise<float64>[] = [];
	for (let i = 0; i < 16; i++) tasks.push(spawn(() => firstOfDraws(20000)));
	const firsts = await Promise.all(tasks);
	let inRange = 0;
	let apart = 0;
	for (let i = 0; i < firsts.length; i++) {
		if (firsts[i] >= 0) inRange++;
		let alone = true;
		for (let j = 0; j < firsts.length; j++) {
			if (j != i && firsts[j] == firsts[i]) alone = false;
		}
		if (alone) apart++;
	}
	console.log(
		`tasks ${firsts.length} in range ${inRange} first draws apart ${apart}`,
	);
}

await run();
