// @stdout: caught 1 1 2
// note: a raise while the second property of an object literal is evaluated leaves a class's struct field as it was, after the first property's call ran

struct Pt { x: int32; y: int32; }
class H { p: Pt = { x: 1, y: 2 }; }

let calls = 0;

function first(): int32 {
	calls += 1;
	return 7;
}

function boom(): int32 {
	throw new Error("boom");
}

function main(): void {
	const h = new H();
	let outcome = "ok";
	try {
		h.p = { x: first(), y: boom() };
	} catch (e) {
		outcome = "caught";
	}
	console.log(outcome, calls, h.p.x, h.p.y);
}
main();
