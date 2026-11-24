import { compileToCWithStd } from "../helpers";

test "a view bound from a value made inside one arm of a conditional is refused, and an arm that is itself the temporary is accepted" {
	const pre = "class Box { items: uint8[] = []; }\nstruct Row { n: int32; }\nfunction keyOf(v: int32): uint8[] { return [1, 2, v as uint8]; }\nfunction rowOf(v: int32): Row { return { n: v }; }\nfunction boxOf(v: int32): Box { const b = new Box(); b.items = keyOf(v); return b; }\nfunction maybe(v: int32): uint8[] | null { return v > 0 ? keyOf(v) : null; }\n";
	const branch = "'v' borrows from a temporary made in a branch";
	const refused = [
		[pre + "function run(k: int32): int32 { const v: Readonly<Span<uint8>> = k > 100 ? [] : boxOf(k).items; return v[0] as int32; }", branch],
		[pre + "function run(k: int32): int32 { const v: Span<uint8> = k > 100 ? [] : boxOf(k).items; return v[0] as int32; }", branch],
		[pre + "function run(k: int32): int32 { const v: Readonly<Span<uint8>> = k > 100 ? [] : maybe(k)!; return v[0] as int32; }", branch],
		[pre + "function run(k: int32): int32 { const v: Readonly<Span<uint8>> = k > 100 ? [] : keyOf(k)[0..3]; return v[0] as int32; }", branch],
		[pre + "function run(k: int32): int32 { const kept = keyOf(1); let v: Readonly<Span<uint8>> = kept; v = k > 100 ? [] : boxOf(k).items; return v[0] as int32; }", branch],
		[pre + "function run(k: int32): int32 { const v: Readonly<Span<uint8>> = k > 100 ? [] : k > 200 ? [] : keyOf(k); return v[0] as int32; }", branch],
		[pre + "function run(k: int32): int32 { const kept = rowOf(1); const r: Borrow<Row> = k > 100 ? kept : rowOf(k); return r.n; }", "a Borrow<Row> local holds the address of a variable"],
	];
	const missed: string[] = [];
	for (const row of refused) {
		const c = compileToCWithStd(row[0]);
		if (c.ok || c.error.indexOf(row[1]) < 0) missed.push(row[0] + " — C: " + (c.ok ? "compiled" : c.error));
	}
	const accepted = [
		pre + "function run(k: int32): int32 { const v: Readonly<Span<uint8>> = k > 100 ? [] : keyOf(k); return v[0] as int32; }",
		pre + "function run(k: int32): int32 { const kept = boxOf(1); const v: Readonly<Span<uint8>> = k > 100 ? [] : kept.items; return v[0] as int32; }",
	];
	for (const body of accepted) {
		const c = compileToCWithStd(body);
		if (!c.ok) missed.push(body + " — C: " + c.error);
	}
	assert missed.length == 0, missed.join("\n");
}
