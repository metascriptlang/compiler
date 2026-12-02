import { compileToC } from "../helpers";

const SHAPES = "struct R { id: int32; }\n"
	+ "struct Owner { r: R; tag: int32; }\n"
	+ "type Handle = distinct int32;\n"
	+ "let closed: int32 = 0;\n"
	+ "function onDestroy(this r: R): void { closed += r.id; }\n"
	+ "function onDestroy(this h: Handle): void { closed += h as int32; }\n"
	+ "function mk(id: int32): R { return { id: id }; }\n"
	+ "function own(id: int32): Owner { return { r: mk(id), tag: id }; }\n"
	+ "function grab(id: int32): Handle { return id as Handle; }\n";

function copyRefusals(body: string): string[] {
	const result = compileToC(SHAPES + body);
	if (result.ok) return [];
	const refusals: string[] = [];
	for (const part of result.error.split("cannot copy '").slice(1)) {
		refusals.push(part.slice(0, part.indexOf("'")));
	}
	return refusals.length > 0 ? refusals : [result.error];
}

test "destructuredLiteral: a fresh or last-use element of a literal moves into its binding" {
	const moved = [
		{ name: "two calls", body: "export function run(): int32 { const [a, b] = [mk(1), mk(2)]; return a.id + b.id; }" },
		{ name: "a nested literal", body: "export function run(): int32 { const [[a, b], [c, d]] = [[mk(1), mk(2)], [mk(3), mk(4)]]; return a.id + b.id + c.id + d.id; }" },
		{ name: "a local at its last use", body: "export function run(): int32 { const x = mk(1); const [a, b] = [x, mk(2)]; return a.id + b.id; }" },
		{ name: "a field at its last read", body: "export function run(): int32 { const o = own(1); const [a, b] = [o.r, mk(2)]; return a.id + b.id + o.tag; }" },
		{ name: "a struct holding one", body: "export function run(): int32 { const [a, b] = [own(1), own(2)]; return a.tag + b.tag; }" },
		{ name: "a distinct type with onDestroy", body: "export function run(): int32 { const [a, b] = [grab(1), grab(2)]; return (a as int32) + (b as int32); }" },
		{ name: "an elided element", body: "export function run(): int32 { const [, b] = [mk(1), mk(2)]; return b.id; }" },
		{ name: "let bindings", body: "export function run(): int32 { let [a, b] = [mk(1), mk(2)]; a = mk(3); return a.id + b.id; }" },
	];
	for (const item of moved) {
		const refusals = copyRefusals(item.body);
		assert refusals.length == 0, item.name + ": " + refusals.join(" | ");
	}
}

test "destructuredLiteral: an element read again after the destructuring is the one refused copy" {
	const refused = [
		{ name: "a local read afterwards", place: "x", body: "export function run(): int32 { const x = mk(1); const [a, b] = [x, mk(2)]; const n = x.id; return a.id + b.id + n; }" },
		{ name: "a field read afterwards", place: "o.r", body: "export function run(): int32 { const o = own(1); const [a, b] = [o.r, mk(2)]; const n = o.r.id; return a.id + b.id + n; }" },
		{ name: "a local read afterwards, in a nested literal", place: "x", body: "export function run(): int32 { const x = mk(1); const [[a, b], [c, d]] = [[x, mk(2)], [mk(3), mk(4)]]; const n = x.id; return a.id + b.id + c.id + d.id + n; }" },
	];
	for (const item of refused) {
		const refusals = copyRefusals(item.body);
		assert refusals.length == 1 && refusals[0] == item.place, item.name + ": " + refusals.join(" | ");
	}
}
