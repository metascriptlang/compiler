import {
	GLIBC_LIBRARIES, glibcVersionName, parseAbilists, selectStubs, stubAssembly, versionScript,
} from "./glibcStubs";

let cases: int32 = 0;

function expect(condition: boolean, what: string): void {
	cases += 1;
	if (!condition) { throw new Error("failed: " + what); }
}

function expectRefusal<T>(result: Result<T, string>, needle: string, what: string): void {
	cases += 1;
	if (result.ok) { throw new Error("accepted: " + what); }
	if (!result.error.contains(needle)) {
		throw new Error(what + ": " + result.error + " lacks " + needle);
	}
}

function bytes(parts: (string | int32)[]): Buffer {
	let data = Buffer.alloc(0);
	for (const part of parts) {
		if (typeof part == "string") {
			data = Buffer.concat(data,
				Buffer.concat(Buffer.fromString(part, "utf8"), Buffer.alloc(1)));
		} else {
			const one = Buffer.alloc(1);
			one[0] = part as uint8;
			data = Buffer.concat(data, one);
		}
	}
	return data;
}

const HEADER: (string | int32)[] = [
	8, "m", "c", "ld", "resolv", "pthread", "dl", "rt", "util",
	3, 2, 2, 5, 2, 14, 0, 2, 31, 0,
	2, "aarch64-linux-gnu", "x86_64-linux-gnu",
];
const TERMINAL: int32 = 0x80;
const LAST: int32 = 0x80;

function sample(): Buffer {
	return bytes([
		...HEADER,
		4, 0,
		"memcpy", 2, 1, 0 | LAST, 2, 1 | TERMINAL, 1 | LAST,
		"sqrt", 3, 0 | TERMINAL, 0 | LAST,
		"later", 2, 1 | TERMINAL, 2 | LAST,
		2, 0,
		"stdout", 2, 8, 1 | TERMINAL, 0 | LAST,
		"signgam", 1, 4, 0 | TERMINAL, 1 | LAST,
	]);
}

function parseCases(): void {
	const parsed = parseAbilists(sample());
	if (!parsed.ok) { throw new Error(parsed.error); }
	const abi = parsed.value;
	expect(abi.versions.length == 3 && glibcVersionName(abi.versions[0]) == "2.2.5" &&
		glibcVersionName(abi.versions[2]) == "2.31" && abi.targets[1] == "x86_64-linux-gnu" &&
		abi.functions.length == 3 && abi.functions[0].inclusions.length == 2 &&
		abi.objects.length == 2 && abi.objects[0].inclusions[0].size == 8,
		"the versions, targets and both symbol tables are read");
	const chosen = selectStubs(abi, "x86_64-linux-gnu", { major: 2, minor: 14, patch: 0 });
	if (!chosen.ok) { throw new Error(chosen.error); }
	expect(versionScript(abi, chosen.value) == "GLIBC_2.2.5 { };\nGLIBC_2.14 { };\n",
		"the version script defines every version up to the target's");
	const libc = stubAssembly(abi, 1, chosen.value);
	expect(libc == ".text\n" +
		".balign 8\n.globl memcpy_2_2_5\n.type memcpy_2_2_5, %function\n" +
		".symver memcpy_2_2_5, memcpy@GLIBC_2.2.5, remove\nmemcpy_2_2_5: .quad 0\n" +
		".balign 8\n.globl memcpy_2_14\n.type memcpy_2_14, %function\n" +
		".symver memcpy_2_14, memcpy@@GLIBC_2.14, remove\nmemcpy_2_14: .quad 0\n" +
		".data\n" +
		".balign 8\n.globl stdout_2_2_5\n.type stdout_2_2_5, %object\n.size stdout_2_2_5, 8\n" +
		".symver stdout_2_2_5, stdout@@GLIBC_2.2.5, remove\nstdout_2_2_5: .fill 8, 1, 0\n",
		"libc's stub gives each version of a symbol the target has, the newest as the default, " +
		"and leaves out a version after the target's and another target's symbol");
	expect(stubAssembly(abi, 0, chosen.value) == ".text\n" +
		".balign 8\n.globl sqrt_2_2_5\n.type sqrt_2_2_5, %function\n" +
		".symver sqrt_2_2_5, sqrt@@GLIBC_2.2.5, remove\nsqrt_2_2_5: .quad 0\n" +
		".data\n",
		"libm's stub holds libm's symbols alone");
	expect(GLIBC_LIBRARIES[2].name == "ld" && stubAssembly(abi, 2, chosen.value) ==
		".text\n.data\n", "a library without symbols is an empty stub");
	expectRefusal(selectStubs(abi, "riscv64-linux-gnu", abi.versions[0]), "no target",
		"a target the file lacks");
	expectRefusal(selectStubs(abi, "x86_64-linux-gnu", { major: 2, minor: 30, patch: 0 }),
		"no glibc 2.30", "a version the file lacks");
	expectRefusal(selectStubs(abi, "x86_64-linux-gnu", { major: 2, minor: 34, patch: 0 }),
		"folds pthread", "a version without the separate libraries");
}

function refusalCases(): void {
	const whole = sample();
	for (let length: int32 = 0; length < (whole.length as int32); length += 1) {
		const cut = parseAbilists(whole.subarray(0, length));
		if (cut.ok) { throw new Error("accepted abilists cut at " + String(length)); }
	}
	cases += 1;
	expectRefusal(parseAbilists(bytes([7, "m"])), "7 libraries", "a different library count");
	expectRefusal(parseAbilists(bytes([...HEADER, 1, 0, "f", 1, 9 | TERMINAL, LAST])),
		"library 9", "a library index past the list");
	expectRefusal(parseAbilists(bytes([...HEADER, 1, 0, "f", 1, TERMINAL, 3 | LAST])),
		"version 3", "a version index past the list");
	expectRefusal(parseAbilists(bytes([...HEADER, 1, 0, "f", 1, 0, LAST])),
		"inside a", "a symbol without its last inclusion");
}

when (!testBuild) {
	parseCases();
	refusalCases();
	console.log("glibcStubs: " + String(cases) + " cases OK");
}
