// @stdout: sum 55 | depth 1 15 10
// note: a recursive routine that passes the address of its own frame block down reaches the frame block of every outer activation, and the activations that returned leave their writes in place

struct Acc { total: int64; calls: int32; }

function addUpTo(n: int32, ref acc: Acc): void {
	if (n == 0) return;
	acc.total += n;
	acc.calls += 1;
	addUpTo(n - 1, acc);
}

function nest(depth: int32, ref outer: Acc): int32 {
	let mine: Acc = { total: depth, calls: 0 };
	if (depth > 0) {
		nest(depth - 1, mine);
		outer.total += mine.total;
	}
	outer.calls += 1;
	return depth;
}

function main(): void {
	let acc: Acc = { total: 0, calls: 0 };
	addUpTo(10, acc);
	let top: Acc = { total: 0, calls: 0 };
	nest(5, top);
	console.log(`sum ${acc.total}`, "|", `depth ${top.calls} ${top.total} ${acc.calls}`);
}
main();
