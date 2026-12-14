// @stdout: abab:3 | filled:fillfill:4 | abababab:5
// note: a struct with a string passed by ref and out to functions of another module crosses the chunk boundary as its address, so caller and callee agree on where each part sits

import { Tag, grow, fill, describe } from "./tag";

function main(): void {
	let t: Tag = { name: "ab", n: 1 };
	grow(t, 2);
	const first = describe(t);
	let u: Tag = { name: "x", n: 0 };
	fill(u, 4);
	const second = `filled:${describe(u)}`;
	grow(t, 2);
	console.log(first, "|", second, "|", describe(t));
}
main();
