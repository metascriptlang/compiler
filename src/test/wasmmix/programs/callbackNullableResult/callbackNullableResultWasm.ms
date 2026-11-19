export enum Mode {
	Off,
	On,
	Auto,
}

@wasm
export function pick(callback: (x: int32) => int32 | null): int32 {
	return callback(1) ?? -1;
}

@wasm
export function wholes(n: int32, f: (i: int32) => int32 | null): string {
	let parts: string[] = [];
	for (let i = 0; i < n; i += 1) {
		const v = f(i);
		if (v == null) parts.push("none");
		else parts.push(`${v}`);
	}
	return parts.join(",");
}

@wasm
export function flags(n: int32, f: (i: int32) => boolean | null): string {
	let parts: string[] = [];
	for (let i = 0; i < n; i += 1) {
		const v = f(i);
		if (v == null) parts.push("none");
		else parts.push(v ? "true" : "false");
	}
	return parts.join(",");
}

@wasm
export function reals(n: int32, f: (i: int32) => float64 | null): string {
	let parts: string[] = [];
	for (let i = 0; i < n; i += 1) {
		const v = f(i);
		if (v == null) parts.push("none");
		else parts.push(`${v}`);
	}
	return parts.join(",");
}

@wasm
export function wides(n: int32, f: (i: int32) => int64 | null): string {
	let parts: string[] = [];
	for (let i = 0; i < n; i += 1) {
		const v = f(i);
		if (v == null) parts.push("none");
		else parts.push(`${v}`);
	}
	return parts.join(",");
}

@wasm
export function texts(n: int32, f: (i: int32) => string | null): string {
	let parts: string[] = [];
	for (let i = 0; i < n; i += 1) {
		const v = f(i);
		if (v == null) parts.push("none");
		else parts.push(`[${v}]`);
	}
	return parts.join(",");
}

@wasm
export function modes(n: int32, f: (i: int32) => Mode | null): string {
	let parts: string[] = [];
	for (let i = 0; i < n; i += 1) {
		const v = f(i);
		if (v == null) parts.push("none");
		else parts.push(v == Mode.Auto ? "auto" : v == Mode.On ? "on" : "off");
	}
	return parts.join(",");
}

@wasm
export function viewed(label: (xs: Span<int32>) => string | null): string {
	let xs: Vec<int32> = [1, 2, 3];
	const first = label(xs);
	const second = label(xs);
	return `${first ?? "none"} ${second ?? "none"} ${xs.join(",")}`;
}

@wasm
export function caught(f: (i: int32) => string | null): string {
	let first = "returned";
	try {
		f(0);
	} catch (e) {
		first = `caught ${e.message}`;
	}
	const second = f(1);
	return `${first} ${second ?? "none"}`;
}
