import { compileToCWithStd, compileToJSWithStd } from "../helpers";

const LENT = "is lent to the spawn";
const CHANGED = "is potentially changed at";
const PRELUDE = `
extern function fillNative(arr: number[], n: int32): void from "&msGenericArrayPush";
extern function readNative(arr: Readonly<number[]>, n: int32): void from "&msGenericArrayPush";
extern function otherNative(arr: string[], n: int32): void from "&msGenericArrayPush";
extern function peekArgs(args: Readonly<string[]>, n: int32): int32 from "&msGenericArrayPush";
function helper(arr: number[]): void { fillNative(arr, 4); }
`;

function outcome(body: string, js: boolean): string {
	const source = PRELUDE + "function run(): number {\n\tconst xs: number[] = [1, 2, 3];\n\tconst names: string[] = [\"a\"];\n" + body + "\n}\n";
	const result = js ? compileToJSWithStd(source) : compileToCWithStd(source);
	return result.ok ? "compiled" : result.error;
}

const SPAWN = "\tconst h = spawn(() => xs.length);\n";
const VIEW = "\tconst sp: Span<number> = xs;\n";

test "an extern call that receives a lent array through a formal that is not Readonly is refused, directly or through a helper" {
	for (const call of ["fillNative(xs, 4);", "helper(xs);"]) {
		for (const js of [false, true]) {
			const got = outcome(SPAWN + "\t" + call + "\n\treturn await h;", js);
			assert got.contains(LENT) && got.contains("'xs'"), call + (js ? " (js)" : " (c)") + ": " + got;
		}
	}
}

test "an extern call that receives a viewed array through a formal that is not Readonly is refused, directly or through a helper" {
	for (const call of ["fillNative(xs, 4);", "helper(xs);"]) {
		for (const js of [false, true]) {
			const got = outcome(VIEW + "\t" + call + "\n\treturn sp[0];", js);
			assert got.contains(CHANGED), call + (js ? " (js)" : " (c)") + ": " + got;
		}
	}
}

test "an extern call that cannot write the lent or viewed array compiles" {
	const bodies = [
		SPAWN + "\treadNative(xs, 4);\n\treturn await h;",
		SPAWN + "\totherNative(names, 4);\n\treturn await h;",
		SPAWN + "\tconst seen = peekArgs([names[0]], 1);\n\treturn seen + await h;",
		VIEW + "\treadNative(xs, 4);\n\treturn sp[0];",
		VIEW + "\totherNative(names, 4);\n\treturn sp[0];",
	];
	for (const body of bodies) {
		const got = outcome(body, false);
		assert got == "compiled", body + ": " + got;
	}
}

test "a value pushed into an array by an extern does not make the array escape, so a later unknown call leaves its lent elements alone" {
	const source = `interface Job { path: string; }
function look(has: (p: string) => boolean, p: string): boolean { return has(p); }
async function run(paths: string[]): Promise<number> {
	const jobs: Job[] = [];
	for (const p of paths) jobs.push({ path: p });
	const futures: Promise<number>[] = [];
	for (const j of jobs) {
		const ok = look((q: string): boolean => q != "", j.path);
		futures.push(spawn(() => j.path.length + (ok ? 1 : 0)));
	}
	let total: number = 0;
	for (const f of futures) total += await f;
	return total;
}
run(["a"]);
`;
	for (const js of [false, true]) {
		const result = js ? compileToJSWithStd(source) : compileToCWithStd(source);
		assert result.ok, (js ? "js: " : "c: ") + (result.ok ? "" : result.error);
	}
}

test "a value an extern stores into a local array is joined to it, not escaped, so a later call that changes another array of its element type leaves a lend of the first alone" {
	const source = `interface S { tags: string[]; }
interface J { s: S; }
function touch(xs: string[]): void { xs.push("b"); }
async function run(): Promise<number> {
	const src: S[] = [{ tags: ["a"] }];
	const work: J[] = [];
	for (const x of src) {
		const s: S = { tags: [...x.tags] };
		work.push({ s });
	}
	const h = spawn(() => work.length);
	const other: string[] = [];
	touch(other);
	return await h;
}
run();
`;
	for (const js of [false, true]) {
		const result = js ? compileToJSWithStd(source) : compileToCWithStd(source);
		assert result.ok, (js ? "js: " : "c: ") + (result.ok ? "" : result.error);
	}
}

test "an extern reads the T[] it receives through a value Vec<T>, so module state it compares stays out of a lent array on C and JS, while a Vec of a class it can write through keeps it" {
	const source = (call: string): string => `class Node { next: Node | null = null; v: int32 = 1; }
const SHARED = new Node();
extern function hasAny<T>(this arr: Vec<T>, value: T): boolean from "&msGenericArrayPush";
extern function linkFirst(this arr: Vec<Node>, value: Node): boolean from "&msGenericArrayPush";
async function run(): Promise<int32> {
	const seen: Node[] = [new Node()];
	if (seen.${call}(SHARED)) return 0;
	return await spawn(() => seen.length);
}
run();
`;
	for (const js of [false, true]) {
		const reads = js ? compileToJSWithStd(source("hasAny")) : compileToCWithStd(source("hasAny"));
		assert reads.ok, (js ? "js: " : "c: ") + (reads.ok ? "" : reads.error);
		const links = js ? compileToJSWithStd(source("linkFirst")) : compileToCWithStd(source("linkFirst"));
		assert !links.ok && links.error.contains("uses module-level 'SHARED'"), (js ? "js: " : "c: ") + (links.ok ? "compiled" : links.error);
	}
}
