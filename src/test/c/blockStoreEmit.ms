// Emitted C of a checked element-store loop run in sticky blocks; src/test/corpus/programs/blockStore*.ms and lambdaLeafStops run them.

import { builtModuleC } from "../helpers";

function built(name: string, body: string): string {
	const source = `function f(a: int32[], b: int32[], k: int32): int32[] {\n\t${body}\n}\nconsole.log(f([1, 2, 3], [4, 5, 6], 3).length);\n`;
	return builtModuleC("blockStoreEmit", name, source, ["--release"]);
}

test "E2E C: a checked store of each element into another array, under one bound or two, runs in sticky blocks guarded against a shared array" {
	const bodies: string[] = [
		"return a.values().map((x) => x * 2).toArray();",
		"for (let i = 0; i < a.length; i++) b[i] = a[i] + k; return b;",
		"for (let i = 0; i < a.length; i++) { const t = a[i] ^ k; b[i] = t * 3; } return b;",
		"for (let i = 0; i < k && i < a.length; i++) b[i] = a[i] + k; return b;",
		"const n = a.length; let i = 0; while (i < n && i < a.length) { b[i] = a[i] + k; i += 1; } return b;",
		"return a.map((x) => x * 2);",
	];
	for (const body of bodies) {
		const c = built("sticky", body);
		assert !c.startsWith("error:"), c.slice(0, 400);
		assert c.contains("msBlockSameData("), body;
	}
}

test "E2E C: a store loop that reads the array it writes, stores off its index, or calls keeps the checked loop alone" {
	const bodies: string[] = [
		"for (let i = 0; i < a.length; i++) a[i] = a[i] * 2; return a;",
		"for (let i = 0; i + 1 < a.length; i++) a[i] = a[i + 1] * 2; return a;",
		"for (let i = 0; i + 1 < a.length; i++) b[i + 1] = a[i] * 2; return b;",
		"for (let i = 0; i < a.length; i++) b[i] = a[i] * String(k).length; return b;",
	];
	for (const body of bodies) {
		const c = built("checked", body);
		assert !c.startsWith("error:"), c.slice(0, 400);
		assert !c.contains("msBlockSameData("), body;
	}
}

const CURSOR = "let n: int32 = 0; for (let i = 0; i < a.length; i++) { const x = a[i]; ";

test "E2E C: a checked store at a cursor under a test runs in blocks that check the array's room once" {
	const bodies: string[] = [
		"return a.filter((x) => x % 3 != 0);",
		"const out: int32[] = []; for (const x of a) { if (x % 3 != 0) out.push(x); } return out;",
		CURSOR + "if (x > k) { b[n] = x * 2; n += 1; } } return b;",
	];
	for (const body of bodies) {
		const c = built("cursor", body);
		assert !c.startsWith("error:"), c.slice(0, 400);
		assert c.contains("msBlockRoomSpan(") && c.contains("msBlockSameData("), body;
	}
}

test "E2E C: a cursor read by its own test or store, or a store that reads the array it fills, keeps the checked loop alone" {
	const bodies: string[] = [
		CURSOR + "if (x > n) { b[n] = x; n += 1; } } return b;",
		CURSOR + "if (x > k) { b[n] = x + n; n += 1; } } return b;",
		CURSOR + "if (x > k) { b[n] = b[0] + x; n += 1; } } return b;",
		CURSOR + "if (x > k) { b[n] = x; n += 1; } if (n > 2) b[0] = x; } return b;",
		CURSOR + "if (x % k != 0) { b[n] = x; n += 1; } } return b;",
	];
	for (const body of bodies) {
		const c = built("cursorchecked", body);
		assert !c.startsWith("error:"), c.slice(0, 400);
		assert !c.contains("msBlockRoomSpan("), body;
	}
}
