// @stdout: d/a! | d/a,d/b | 3 | m/a! | tk! | t:w
// note: a closure or a local function that reads a sibling routine of its own frame links nothing upward, in a function, a method and a local-declaration pair, also when the module has a top-level block whose closure captures a block binding; a function declared inside that block still reads the block's binding. C and the Raiser used to stop on `_envP`. Same output on C, JS and the Raiser.
function siblings(): string {
	const dir = "d";
	const inner = (x: string): string => `${dir}/${x}`;
	const outer = (y: string): string => inner(y) + "!";
	return outer("a");
}

function passed(): string {
	const dir = "d";
	const inner = (x: string): string => `${dir}/${x}`;
	const outer = (ys: string[]): string => ys.map(inner).join(",");
	return outer(["a", "b"]);
}

function counter(): () => number {
	let n = 0;
	function a(): number {
		n += 1;
		return n < 3 ? b() : n;
	}
	function b(): number { return a(); }
	return a;
}

class Holder {
	run(): string {
		const dir = "m";
		const inner = (x: string): string => `${dir}/${x}`;
		const outer = (y: string): string => inner(y) + "!";
		return outer("a");
	}
}

const out: string[] = [siblings(), passed(), `${counter()()}`, new Holder().run()];
if (1 + 1 == 2) {
	const top = "t";
	function reader(): string {
		const k = "k";
		const a = (): string => top + k;
		const b = (): string => a() + "!";
		return b();
	}
	const watching = (d: string): string => `${top}:${d}`;
	out.push(reader());
	out.push(watching("w"));
}
console.log(out.join(" | "));
