// Everything clang reads to resolve -march=native or -mcpu=native on this machine: the cpuid leaves below and
// XCR0 on x86-64, hw.cpufamily on Apple arm64, and on Linux arm64 the /proc/cpuinfo lines it parses (CPU
// implementer, Hardware, CPU part, CPU variant, Features), each distinct line once, since every core repeats them.
// Empty where it reads something this does not: add that source here before a bundle targets such a host.

const DIGITS = "0123456789abcdef";

function hex(value: uint32): string {
	if (value == 0) return "0";
	let text = "";
	let rest = value;
	while (rest != 0) {
		text = DIGITS[(rest & 15) as int32] + text;
		rest = rest >> 4;
	}
	return text;
}

when (amd64 || x86_64) {
	@include("cpuid.h");
	@include("immintrin.h");

	extern function __get_cpuid_count(leaf: uint32, sub: uint32, ref a: uint32, ref b: uint32, ref c: uint32, ref d: uint32): int32;
	extern function _xgetbv(index: uint32): uint64;

	@codegenDecl("__attribute__((target(\"xsave\"))) $# $#$#")
	function xcr0(): uint64 {
		return _xgetbv(0);
	}

	export function hostCpuSignature(): string {
		let a: uint32 = 0;
		let b: uint32 = 0;
		let c: uint32 = 0;
		let d: uint32 = 0;
		__get_cpuid_count(0, 0, a, b, c, d);
		const top = a;
		let text = `x86 ${hex(a)} ${hex(b)} ${hex(c)} ${hex(d)}`;
		__get_cpuid_count(0x80000000, 0, a, b, c, d);
		const topExtended = a;
		const leaves: uint32[] = [1, 7, 7, 0xd, 0x14, 0x19, 0x1e, 0x24, 0x80000001, 0x80000008, 0x80000021];
		const subs: uint32[] = [0, 0, 1, 1, 0, 0, 1, 0, 0, 0, 0];
		let osSavesState = false;
		for (let i = 0; i < leaves.length; i++) {
			const leaf = leaves[i];
			if (leaf > (leaf >= 0x80000000 ? topExtended : top)) continue;
			__get_cpuid_count(leaf, subs[i], a, b, c, d);
			if (leaf == 1) {
				b = 0;
				osSavesState = ((c >> 27) & 1) != 0;
			}
			text += ` ${hex(leaf)}.${hex(subs[i])} ${hex(a)} ${hex(b)} ${hex(c)} ${hex(d)}`;
		}
		if (osSavesState) {
			const state = xcr0();
			text += ` xcr0 ${hex((state & 0xFFFFFFFF) as uint32)} ${hex((state >> 32) as uint32)}`;
		}
		return text;
	}
} else when ((arm64 || aarch64) && (macos || ios)) {
	@include("sys/types.h");
	@include("sys/sysctl.h");

	extern type CSize: uint64 from "size_t";
	extern function sysctlbyname(name: cstring, ref value: uint32, ref size: CSize, newValue: Ptr<void> | null, newSize: uint64): int32;

	export function hostCpuSignature(): string {
		let family: uint32 = 0;
		let size: CSize = 4;
		return sysctlbyname("hw.cpufamily", family, size, null, 0) == 0 ? `apple ${hex(family)}` : "";
	}
} else when ((arm64 || aarch64) && linux) {
	import { readFile } from "std/fs";

	const PREFIXES: string[] = ["CPU implementer", "Hardware", "CPU part", "CPU variant", "Features"];

	export function hostCpuSignature(): string {
		const lines = (try readFile("/proc/cpuinfo") catch "").split("\n");
		let text = "";
		for (const line of lines) {
			let wanted = false;
			for (const prefix of PREFIXES) {
				if (line.startsWith(prefix)) wanted = true;
			}
			if (!wanted || text.includes(line) || text.length + line.length + 2 >= 1024) continue;
			text += (text.length == 0 ? "" : ";") + line;
		}
		return text;
	}
} else {
	export function hostCpuSignature(): string {
		return "";
	}
}
