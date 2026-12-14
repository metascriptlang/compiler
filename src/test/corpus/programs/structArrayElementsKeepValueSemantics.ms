// @stdout: 5,6 3,4 50,6 3,40
// @stdout: cc7 bb3 cc!7 bb30
// @stdout: bb30 cc!7 bb3 cc7
// @stdout: bb30 z9 cc7
// @stdout: z9 cc7| bb30 changed9 cc7
// @stdout: cc7 bb3 aa1
// @stdout: bb3 cc7| aa1aa
// @stdout: 77 4 40
// note: array elements that are structs, scalar and with strings, are values: an element assigned from another element or pushed from one is its own copy, and reverse, splice, a view and a slice keep every string counted

struct Pt { x: int64; y: int64; }
struct Tag { name: string; n: int64; }

function pts(): Pt[] {
	return [{ x: 1, y: 2 }, { x: 3, y: 4 }, { x: 5, y: 6 }];
}
function tags(): Tag[] {
	return [{ name: "a".repeat(2), n: 1 }, { name: "b".repeat(2), n: 3 }, { name: "c".repeat(2), n: 7 }];
}
function line(a: Tag[]): string {
	let s = "";
	for (let i = 0; i < a.length; i += 1) s += `${a[i].name}${a[i].n} `;
	return s.trim();
}

const p = pts();
p[0] = p[2];
p[2].x = 50;
p.push(p[1]);
p[3].y = 40;
console.log(p.map((e) => `${e.x},${e.y}`).join(" "));

const t = tags();
t[0] = t[2];
t[2].name = t[2].name + "!";
t.push(t[1]);
t[3].n = 30;
console.log(line(t));
t.reverse();
console.log(line(t));
t.splice(1, 2, { name: "z", n: 9 });
console.log(line(t));
const s = t.slice(1);
t[1].name = "changed";
console.log(line(s) + "| " + line(t));
const sorted = tags();
sorted.sort((l, r) => (r.n - l.n) as number);
console.log(line(sorted));
const q = tags();
const first = q.shift()!;
q.push(first);
const last = q.pop()!;
console.log(line(q) + "| " + last.name + last.n + first.name);

function viaView(v: Span<Pt>): string {
	return `${v[1].x} ${v.length} ${v[v.length - 1].y}`;
}
p[1].x = 77;
console.log(viaView(p));
