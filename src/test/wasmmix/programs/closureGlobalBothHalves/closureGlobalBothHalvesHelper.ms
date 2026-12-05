class Key {
	label: string = "k";
}

const KEY = new Key();
let follow = (n: int32): string => `${KEY.label}${n}`;

export function show(n: int32): string {
	return follow(n);
}

export function factor(): int32 {
	return 3;
}
