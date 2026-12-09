// @stdout: d/a! | u:w v:w
// note: a closure that reads a sibling routine of its own frame links nothing upward when the module has a top-level loop whose closure captures the loop binding. C and the Raiser used to stop on `_envP`. Same output on C, JS and the Raiser.
function siblings(): string {
	const dir = "d";
	const inner = (x: string): string => `${dir}/${x}`;
	const outer = (y: string): string => inner(y) + "!";
	return outer("a");
}

const seen: string[] = [];
for (const each of ["u", "v"]) {
	const watching = (d: string): string => `${each}:${d}`;
	seen.push(watching("w"));
}
console.log(siblings() + " | " + seen.join(" "));
