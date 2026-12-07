// @stdout: 1|2|1|1
interface Parser {
	parse: (s: string) => number;
}
function parseOne(s: string): number {
	return 1;
}
function parseTwo(s: string): number {
	return 2;
}
const one: Parser = { parse: parseOne };
export const two: Parser = { parse: parseTwo };
const held = new Map<string, string | number>();
held.set("text", "10");
const entries: string[] = [];
entries.push("a");
console.log(`${one.parse("x")}|${two.parse("y")}|${entries.length}|${held.size}`);
