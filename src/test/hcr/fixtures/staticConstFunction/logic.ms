type Step = CFunction<(x: int32) => int32>;
struct Table { run: Step; base: int32; name: string }

function body(x: int32): int32 {
	return x + 1;
}

const TABLE: Table = { run: body, base: 10, name: "v1" };

export function viaTable(x: int32): int32 {
	return TABLE.run(TABLE.base + x);
}

export function label(): string {
	return TABLE.name;
}
