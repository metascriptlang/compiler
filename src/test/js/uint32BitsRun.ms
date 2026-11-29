// A uint32 local the JS backend holds as int32 bits prints the value C prints, and a local read anywhere else
// keeps its unsigned value: each case below runs the emitted JS and compares with uint32 arithmetic done by hand.
// The compiler under test is $MSC, else ./msc.

import { cwd, env, execFileCapture } from "std/process";
import { writeFile, ensureDir } from "std/fs";
import { compileToJS } from "../helpers";
import { isAbsolute } from "std/fs/path";

const program = `
import { argv } from "std/process";

function mix(a: uint32, b: uint32): uint32 {
	let x = a;
	let y = b;
	for (let i = 0; i < 8; i++) {
		x = x + y;
		y = (y << 7) | (y >> 25);
		y = y ^ x;
		x = x - (y & 255);
	}
	return x ^ y;
}

function loaded(a: uint32, b: uint32): uint32 {
	const w: uint32[] = [a, b, 4294967295, 2147483648];
	let x: uint32 = 4026531840;
	for (let i = 0; i < 4; i++) x = (x ^ w[i]) + w[i];
	return x ^ 0;
}

function compared(a: uint32, b: uint32): string {
	const x = a + (b & 255);
	return \`\${x},\${x > 2147483648 ? 1 : 0}\`;
}

function copiedThenCompared(a: uint32, b: uint32): string {
	const x = a | b;
	const y = x;
	return \`\${y >= 2147483648 ? 1 : 0},\${y % 1000}\`;
}

function copiedHeld(a: uint32, b: uint32): uint32 {
	const x = a ^ b;
	let y = x;
	y = y + a;
	return y ^ 0;
}

function captured(a: uint32, b: uint32): uint32 {
	const x = a | b;
	const f = (): uint32 => x;
	return f();
}

function id(v: uint32): uint32 {
	return v;
}

function passed(a: uint32, b: uint32): uint32 {
	const x = a | b;
	return id(x);
}

function returned(a: uint32, b: uint32): uint32 {
	const x = a | b;
	return x;
}

function shiftAssigned(a: uint32, b: uint32): uint32 {
	let x = a ^ b;
	x >>= 3;
	return x ^ 0;
}

function stepped(a: uint32, b: uint32): string {
	let x = a | b;
	const before = x++;
	return \`\${before ^ 0},\${x ^ 0}\`;
}

function concatenated(a: uint32, b: uint32): string {
	const x = a | b;
	return "v" + x;
}

function indexed(a: uint32, b: uint32): number {
	const arr: number[] = [10, 20];
	const x = (a | b) & 1;
	return arr[x];
}

function divided(a: uint32, b: uint32): uint32 {
	const x = a | b;
	return x / 3;
}

const a: uint32 = 2654435769;
const b: uint32 = 3735928559;
const c = argv[1];
if (c == "mix") console.log(\`\${mix(a, b)}\`);
if (c == "loaded") console.log(\`\${loaded(a, b)}\`);
if (c == "compared") console.log(compared(a, b));
if (c == "copiedThenCompared") console.log(copiedThenCompared(a, b));
if (c == "copiedHeld") console.log(\`\${copiedHeld(a, b)}\`);
if (c == "captured") console.log(\`\${captured(a, b)}\`);
if (c == "passed") console.log(\`\${passed(a, b)}\`);
if (c == "returned") console.log(\`\${returned(a, b)}\`);
if (c == "shiftAssigned") console.log(\`\${shiftAssigned(a, b)}\`);
if (c == "stepped") console.log(stepped(a, b));
if (c == "concatenated") console.log(concatenated(a, b));
if (c == "indexed") console.log(\`\${indexed(a, b)}\`);
if (c == "divided") console.log(\`\${divided(a, b)}\`);
`;

// name, expected for a = 2654435769, b = 3735928559, worked out with every result reduced modulo 2^32.
const rows: string[][] = [
	["mix", "2577449256"],
	["loaded", "1317991282"],
	["compared", "2654436008,1"],
	["copiedThenCompared", "1,863"],
	["copiedHeld", "3738321167"],
	["captured", "3737124863"],
	["passed", "3737124863"],
	["returned", "3737124863"],
	["shiftAssigned", "135485674"],
	["stepped", "3737124863,3737124864"],
	["concatenated", "v3737124863"],
	["indexed", "20"],
	["divided", "1245708287"],
];

function compilerPath(): string {
	const named = env.get("MSC");
	if (named != "") return isAbsolute(named) ? named : `${cwd()}/${named}`;
	return `${cwd()}/msc`;
}

function buildJs(): string {
	const dir = `${cwd()}/out/uint32BitsRun-${performance.now().toString()}`;
	ensureDir(dir);
	const src = `${dir}/main.ms`;
	if (!writeFile(src, program).ok) return "error: cannot write " + src;
	const r = execFileCapture(compilerPath(), ["build", "--target=js", `--output=${dir}/main.js`, src], dir);
	if (!r.ok) return "error: " + r.error.output + r.error.errorOutput;
	return `${dir}/main.js`;
}

test "uint32 locals print the values C prints, held as int32 bits or not" {
	const js = buildJs();
	assert !js.startsWith("error:"), js;
	const bad: string[] = [];
	for (const row of rows) {
		const r = execFileCapture("node", [js, row[0]]);
		const got = r.ok ? r.value.trim() : "crash: " + r.error.errorOutput;
		if (got != row[1]) bad.push(`${row[0]}: want ${row[1]}, got ${got}`);
	}
	assert bad.length == 0, bad.join("\n");
}

test "a loop whose uint32 locals are read only modulo 2^32 stores their int32 bits" {
	const result = compileToJS("function f(a: uint32, b: uint32): uint32 { let x = a; let y = b; for (let i = 0; i < 4; i++) { x = x + y; y = y ^ x; } return x ^ y; }");
	assert result.ok;
	assert result.value.contains("(x + y) | 0"), result.value;
	assert !result.value.contains("(x + y) >>> 0"), result.value;
}

test "one uint32 local that is compared keeps the trims of every local in the routine" {
	const result = compileToJS("function f(a: uint32, b: uint32): boolean { let x = a; let y = b; for (let i = 0; i < 4; i++) { x = x + y; y = y ^ x; } return y > b; }");
	assert result.ok;
	assert result.value.contains("(x + y) >>> 0"), result.value;
}

test "straight-line uint32 locals keep their trims" {
	const result = compileToJS("function f(a: uint32, b: uint32): uint32 { let x = a; x = x + b; return x ^ b; }");
	assert result.ok;
	assert result.value.contains("(x + b) >>> 0"), result.value;
}
