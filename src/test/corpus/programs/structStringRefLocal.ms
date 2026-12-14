// @stdout: ababab!!! 2 11 | new 7 | ababab! 3
// note: a local struct with a string, passed as a ref and as an out, is read and written by the callee at the caller's own block, so the caller sees the new string and number and the strings stay counted

struct Tag { name: string; n: int64; }

function bump(ref t: Tag): void {
	t.n += 1;
	t.name = t.name + "!";
}
function size(ref t: Tag): int64 { return t.name.length + t.n; }
function rename(out t: Tag): void { t = { name: "new".repeat(1), n: 7 }; }
function twice(ref t: Tag): void {
	bump(t);
	bump(t);
}

function main(): void {
	let t: Tag = { name: "ab".repeat(3), n: 1 };
	twice(t);
	bump(t);
	t.n -= 2;
	let first = `${t.name} ${t.n} ${size(t)}`;
	t.name = "x";
	t.name = "ababab!";
	t.n = 3;
	let u: Tag = { name: "old".repeat(2), n: 0 };
	rename(u);
	const third = `${t.name} ${t.n}`;
	console.log(first, "|", `${u.name} ${u.n}`, "|", third);
}
main();
