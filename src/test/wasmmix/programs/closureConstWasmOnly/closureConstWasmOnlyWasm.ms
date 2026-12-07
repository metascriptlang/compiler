class Tag {
	label: int32 = 7;
}

function seed(): int32 {
	return 40;
}

let base = seed();
const tag = new Tag();
const add = (n: int32): int32 => base + n;
const tagged = function (n: int32): int32 {
	return n + tag.label;
};

@wasm
export function direct(): int32 {
	return add(2);
}

@wasm
export function asValue(n: int32): int32 {
	return [n].map(add)[0] + [n].map(tagged)[0];
}
