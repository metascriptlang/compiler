type Hook = CFunction<(n: int32) => int32>;

struct Table {
	name: cstring;
	weight: int32;
	hook: Hook | null;
	none: Hook | null;
}

function twice(n: int32): int32 {
	return n * 2;
}

@exportName("hcrCoreConstTable")
const table: Table = { name: "core", weight: 7, hook: twice, none: null };

export function tableWeight(): int32 {
	return table.weight;
}

export function tableName(): string {
	return table.name as string;
}
