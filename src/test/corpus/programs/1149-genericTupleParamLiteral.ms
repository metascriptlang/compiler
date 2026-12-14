// @stdout: 1a 1a 1a 2b
// @stdout: 1xtrue c3 1a,2b 1n
// note: a concrete optional slot beside a generic one may be left out. An array literal passed straight to a generic tuple parameter takes the tuple context: two, three and nested-generic elements, and a generic return built from the inferred parameters. Same output on every lane.
function f(x: [int32, string]): string { return `${x[0]}${x[1]}`; }
function g<A, B>(x: [A, B]): string { return `${x[0]}${x[1]}`; }
function h<A, B, C>(x: [A, B, C]): string { return `${x[0]}${x[1]}${x[2]}`; }
function opt<A>(x: [A, string?]): string { return `${x[0]}${x[1] == null ? "n" : x[1]}`; }
function swap<A, B>(p: [A, B]): [B, A] { return [p[1], p[0]]; }
function* nums(): Iterator<int32> { yield 1; yield 2; }
function* strs(): Iterator<string> { yield "a"; yield "b"; }
function* pairs<A, B>(items: [Iterator<A>, Iterator<B>]): Iterator<[A, B]> {
	const a = items[0];
	const b = items[1];
	while (true) {
		const x = a.next();
		const y = b.next();
		if (x.done || y.done) return;
		yield [x.value, y.value];
	}
}
const t: [int32, string] = [1, "a"];
console.log(`${f([1, "a"])} ${f(t)} ${g(t)} ${g([2, "b"])}`);
const s = swap([3, "c"]);
const zipped: string[] = [];
for (const p of pairs([nums(), strs()])) zipped.push(`${p[0]}${p[1]}`);
console.log(`${h([1, "x", true])} ${s[0]}${s[1]} ${zipped.join(",")} ${opt([1])}`);
