// @stdout: raised boom 4 0 | after 4 9
// note: a callee that raises after writing one part of a ref struct leaves that write in the caller's struct, as on C

struct Pt { x: int32; y: int32; }

function halfway(ref p: Pt, fail: boolean): void {
	p.x = 4;
	if (fail) throw new Error("boom");
	p.y = 9;
}

function main(): void {
	let a: Pt = { x: 0, y: 0 };
	let message = "";
	try {
		halfway(a, true);
	} catch (e) {
		message = `raised ${(e as Error).message} ${a.x} ${a.y}`;
	}
	halfway(a, false);
	console.log(message, "|", `after ${a.x} ${a.y}`);
}
main();
