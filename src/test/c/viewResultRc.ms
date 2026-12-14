import { compileToCWithStd } from "../helpers";

function functionBody(code: string, name: string): string {
	for (const line of code.split("\n")) {
		const at = line.indexOf(" " + name);
		if (at < 0 || !line.endsWith(" {") || line.indexOf("(", at) < 0) continue;
		const start = code.indexOf(line + "\n");
		const end = code.indexOf("\n}", start);
		if (end >= 0) return code.slice(start, end);
	}
	return "";
}

function rcOps(body: string): int32 {
	return (body.split("msIncref").length - 1 + body.split("msDecref").length - 1) as int32;
}

function rcFault(source: string, names: string[]): string {
	const result = compileToCWithStd(source);
	if (!result.ok) return result.error;
	for (const name of names) {
		const body = functionBody(result.value, name);
		if (body == "") return name + " has no definition";
		if (rcOps(body) != 0) return name + " takes an rc op on a view result:\n" + body;
	}
	return "";
}

test "a discarded fill, sort or reverse on an array takes no rc op" {
	const fault = rcFault(`
export function stmtFill(a: number[]): void { a.fill(0); }
export function stmtSort(a: number[]): void { a.sort(); }
export function stmtReverse(a: string[]): void { a.reverse(); }
`, ["stmtFill", "stmtSort", "stmtReverse"]);
	assert fault == "", fault;
}

test "a local bound to the view result of an array mutator takes no rc op" {
	const fault = rcFault(`
export function boundSort(a: number[]): int32 { const b = a.sort(); return b.length; }
export function boundFill(a: string[]): int32 { const b = a.fill("x"); return b.length; }
`, ["boundSort", "boundFill"]);
	assert fault == "", fault;
}
