// @stdout: nn48 nn49 | nn1 nn1 nn1 z
// @stdout: nn1:1 nn2:2 nn1:1 nn2:2 | 1 | nn1:1 nn2:2 | nn1:1 nn2:2 nn1:1 nn2:2
// @stdout: raised nn7:7 nn2:2
// @stdout: nn4 nn1 | nn2:2 nn8:8 nn3:3 | nn6:6 nn6:6 nn6:6
// @stdout: nn2:2 nn1:1 nn2!:1
// note: array elements that are structs with strings sit in the array's memory and count each string: an element overwritten in a loop, pushed from itself while the array grows, copied into arrays that outlive their source, written by a literal that raises, removed or inserted by pop, shift, splice and fill, and swapped through other elements keep one count per holder

struct Tag { name: string; n: int64; }

function nm(i: int64): string { return "n".repeat(2) + `${i}`; }
function tag(i: int64): Tag { return { name: nm(i), n: i }; }
function line(a: Tag[]): string {
	let s = "";
	for (let i = 0; i < a.length; i += 1) s += (i > 0 ? " " : "") + `${a[i].name}:${a[i].n}`;
	return s;
}
function boom(): int64 { throw new Error("boom"); }

function overwrite(): string {
	const a: Tag[] = [tag(0), tag(1)];
	for (let i: int64 = 0; i < 50; i += 1) a[i & 1] = { name: nm(i), n: i };
	const b: Tag[] = [tag(1)];
	for (let i = 0; i < 40; i += 1) b.push(b[0]);
	b[b.length - 1].name = "z";
	return `${a[0].name} ${a[1].name} | ${b[1].name} ${b[20].name} ${b[39].name} ${b[40].name}`;
}

function outlives(): string {
	const a: Tag[] = [tag(1), tag(2)];
	const b = a.slice(0);
	const c = [...a, ...b];
	const d = a.concat(b);
	a.splice(0, 2);
	a.push(tag(5));
	return `${line(c)} | ${a.length} | ${line(b)} | ${line(d)}`;
}

function raised(): string {
	const a: Tag[] = [tag(7), tag(2)];
	let out = "";
	try {
		a[0] = { name: nm(9), n: boom() };
	} catch (e) {
		out = "raised";
	}
	return `${out} ${line(a)}`;
}

function removed(): string {
	const a: Tag[] = [tag(1), tag(2), tag(3), tag(4)];
	const last = a.pop()!;
	const first = a.shift()!;
	a.splice(1, 0, tag(8));
	const kept = line(a);
	a.fill(tag(6));
	return `${last.name} ${first.name} | ${kept} | ${line(a)}`;
}

function swapped(): string {
	const a: Tag[] = [tag(1), tag(2), tag(3)];
	a.reverse();
	a[0] = a[2];
	a[2].name = a[1].name + "!";
	const t = a[1];
	a[1] = a[0];
	a[0] = t;
	return line(a);
}

console.log(overwrite());
console.log(outlives());
console.log(raised());
console.log(removed());
console.log(swapped());
