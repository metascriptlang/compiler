let kept: (n: int32) => string = (n: int32): string => "";

@wasm
export function named(n: int32, name: (n: int32) => string): string {
	return `[${name(n)}] ${name(n + 1).length}`;
}

@wasm
export function measured(count: int32, make: (i: int32) => string): string {
	let parts: string[] = [];
	for (let i = 0; i < count; i += 1) {
		const s = make(i);
		let sum: int32 = 0;
		for (let k = 0; k < s.length; k += 1) sum += s.charCodeAt(k);
		parts.push(`${s.length}:${sum}`);
	}
	return parts.join(" ");
}

@wasm
export function echoed(make: () => string): string {
	return make();
}

@wasm
export function viewed(label: (xs: Span<int32>) => string): string {
	let xs: Vec<int32> = [1, 2, 3];
	const got = label(xs);
	return `${got.length} ${xs.join(",")}`;
}

@wasm
export function caught(make: (n: int32) => string): string {
	try {
		return make(1);
	} catch (e) {
		return `caught ${e.message}`;
	}
}

@wasm
export function listen(make: (n: int32) => string): void {
	kept = make;
}

@wasm
export function fire(n: int32): string {
	return kept(n);
}

@wasm
export function forget(): void {
	kept = (n: int32): string => "";
}
