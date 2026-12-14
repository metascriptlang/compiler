// @stdout: caught partial 5 | kept
// note: a callee that replaces a string part of its ref parameter and then raises leaves the caller's struct with the new string and the old one released, so the ledger audit at the end finds nothing live

struct Tag { name: string; n: int64; }

function partial(ref t: Tag): void {
	t.name = "par".repeat(1) + "tial";
	t.n = 5;
	throw new Error("boom");
}
function keep(ref t: Tag): string { return t.name + "|kept"; }

function main(): void {
	let t: Tag = { name: "old".repeat(3), n: 1 };
	let first = "ok";
	try {
		partial(t);
	} catch (e) {
		first = "caught";
	}
	const k = keep(t);
	console.log(first, t.name, t.n, "|", k.slice(k.length - 4));
}
main();
