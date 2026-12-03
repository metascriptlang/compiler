when (js) {
	extern function jsEach(n: int32, f: (i: int32) => void): void
		from "((n, f) => { for (let i = 0; i < n; i++) f(i); })(#, #)";
	extern function jsFold(n: int32, f: (acc: int64, i: int32) => int64): int64
		from "((n, f) => { let a = 0n; for (let i = 0; i < n; i++) a = f(a, i); return a; })(#, #)";
	extern function jsFlags(f: (b: boolean) => boolean): string
		from "((f) => `${f(true)} ${f(false)}`)(#)";
	extern function jsText(s: string, f: (t: string) => string): string
		from "((s, f) => f(s) + '|' + f(s + '!'))(#, #)";
	extern function jsMaybe(f: (x: int32 | null) => string | null): string
		from "((f) => `${f(5)} ${f(null)}`)(#)";
	extern function jsWide(f: (x: float64, y: uint8) => float64 | null): string
		from "((f) => `${f(1.5, 200)} ${f(-1, 0)}`)(#)";
	extern function jsApply(n: int32, f: (k: int32) => int32): int32
		from "((n, f) => f(n))(#, #)";
	extern function jsTwo(f: (a: int32) => int32, g: (b: int32) => int32): int32
		from "((f, g) => f(1) * 10 + g(2))(#, #)";
	extern function jsRun(f: () => void): void from "((f) => f())(#)";
	extern function jsTry(f: (i: int32) => void): string
		from "((f) => { try { f(1); return 'none'; } catch (e) { return 'js caught ' + e.message; } })(#)";
	extern function jsLog(x: int32): void
		from "(globalThis.closureLog = (globalThis.closureLog ?? 0) + #)";
	extern function jsLogged(): int32 from "(globalThis.closureLog ?? 0)";
} else {
	function jsEach(n: int32, f: (i: int32) => void): void {
		for (let i = 0; i < n; i += 1) f(i);
	}
}

function twice(x: int32): int32 {
	return x * 2;
}

@wasm
export function sumTo(n: int32): int32 {
	let total = 0;
	jsEach(n, (i: int32): void => {
		total += i;
	});
	return total;
}

@wasm
export function folded(n: int32): int64 {
	return jsFold(n, (acc: int64, i: int32): int64 => acc + (i as int64) * 5000000000);
}

@wasm
export function flags(): string {
	let calls = 0;
	const r = jsFlags((b: boolean): boolean => {
		calls += 1;
		return !b;
	});
	return `${r} ${calls}`;
}

@wasm
export function texts(s: string): string {
	return jsText(s, (t: string): string => `<${t.length}:${t}>`);
}

@wasm
export function maybes(): string {
	return jsMaybe((x: int32 | null): string | null => x == null ? null : `got ${x}`);
}

@wasm
export function wides(): string {
	return jsWide((x: float64, y: uint8): float64 | null => y == 0 ? null : x * (y as float64));
}

@wasm
export function fact(n: int32): int32 {
	return jsApply(n, (k: int32): int32 => k <= 1 ? 1 : k * fact(k - 1));
}

@wasm
export function mixed(n: int32): int32 {
	let seen = 0;
	jsEach(n, (i: int32): void => {
		jsLog(i);
		seen += twice(i);
	});
	return seen * 100 + jsLogged();
}

@wasm
export function both(): int32 {
	let a = 0;
	let b = 0;
	return jsTwo(
		(x: int32): int32 => {
			a += x;
			return a + 1;
		},
		(y: int32): int32 => {
			b += y;
			return b + 1;
		},
	) + a + b;
}

@wasm
export function never(): int32 {
	let count = 0;
	jsEach(0, (i: int32): void => {
		count += 1;
	});
	return count;
}

@wasm
export function caughtInJs(): string {
	return jsTry((i: int32): void => {
		throw new Error(`boom ${i}`);
	});
}

@wasm
export function caughtInWasm(): string {
	try {
		jsRun((): void => {
			throw new Error("deep é✓");
		});
		return "no throw";
	} catch (e) {
		return `wasm caught ${e.message}`;
	}
}

@wasm
export function explode(): void {
	jsRun((): void => {
		throw new Error("outer");
	});
}
