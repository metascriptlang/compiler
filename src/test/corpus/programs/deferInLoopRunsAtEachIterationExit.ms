// @stdout: break b0 d0 b1 d1 d2 after
// @stdout: continue b0 d0 d1 b2 d2 after
// @stdout: while b0 d0 d1 b2 d2 after
// note: a defer in a loop body runs when that iteration's scope exits, through a break, a continue or the end of the body, before the code after the loop (inbox 2026-10-19-raiser-defer-in-a-loop-is-skipped-by-continue-and-late-after-break)
function viaBreak(): string {
	const log: string[] = ["break"];
	for (let i: int32 = 0; i < 5; i++) {
		defer log.push("d" + i);
		if (i == 2) { break; }
		log.push("b" + i);
	}
	log.push("after");
	return log.join(" ");
}

function viaContinue(): string {
	const log: string[] = ["continue"];
	for (let i: int32 = 0; i < 3; i++) {
		defer log.push("d" + i);
		if (i == 1) { continue; }
		log.push("b" + i);
	}
	log.push("after");
	return log.join(" ");
}

function viaWhileContinue(): string {
	const log: string[] = ["while"];
	let i: int32 = 0;
	while (i < 3) {
		const k = i;
		i++;
		defer log.push("d" + k);
		if (k == 1) { continue; }
		log.push("b" + k);
	}
	log.push("after");
	return log.join(" ");
}

console.log(viaBreak());
console.log(viaContinue());
console.log(viaWhileContinue());
