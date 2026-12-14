// @skip-js: the JS backend runs no onDestroy hook
// @stdout: hook sees owned2 | 4
// note: an owner's onDestroy reads the string part of its struct field while the owner's cell is alive, and the string is released after it

struct Tag { name: string; n: int32; }
class Dying { t: Tag = { name: "init", n: 0 }; }
let seen = "";
function onDestroy(this d: Dying): void { seen = `${d.t.name}${d.t.n}`; }

function main(): void {
	let d: Dying | null = new Dying();
	d.t = { name: "owned".repeat(1), n: 2 };
	d = null;
	console.log("hook sees", seen, "|", 4);
}
main();
