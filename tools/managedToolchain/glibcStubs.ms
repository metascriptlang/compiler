import { utf8String } from "std/core/string/bytes";

export struct GlibcVersion {
	major: int32;
	minor: int32;
	patch: int32;
}

export struct GlibcLibrary {
	name: string;
	soVersion: int32;
}

export const GLIBC_LIBRARIES: GlibcLibrary[] = [
	{ name: "m", soVersion: 6 },
	{ name: "c", soVersion: 6 },
	{ name: "ld", soVersion: 2 },
	{ name: "resolv", soVersion: 2 },
	{ name: "pthread", soVersion: 0 },
	{ name: "dl", soVersion: 2 },
	{ name: "rt", soVersion: 1 },
	{ name: "util", soVersion: 1 },
];
const SEPARATE_LIBRARIES_END: GlibcVersion = { major: 2, minor: 34, patch: 0 };

export struct AbiInclusion {
	targets: uint64;
	library: int32;
	size: int32;
	versions: int32[];
}

export struct AbiSymbol {
	name: string;
	inclusions: AbiInclusion[];
}

export struct Abilists {
	versions: GlibcVersion[];
	targets: string[];
	functions: AbiSymbol[];
	objects: AbiSymbol[];
}

struct Decoded {
	value: uint64;
	next: int64;
}

struct Text {
	value: string;
	next: int64;
}

struct Section {
	symbols: AbiSymbol[];
	next: int64;
}

const TRUNCATED = "abilists ends inside a record";

function byteAt(data: Readonly<Span<uint8>>, at: int64): Result<uint8, string> {
	if (at < 0 || at >= data.length) { return Result.err(TRUNCATED); }
	return Result.ok(data[at]);
}

function nameAt(data: Readonly<Span<uint8>>, at: int64): Result<Text, string> {
	let end = at;
	while (end < data.length && data[end] != 0) {
		if (data[end] >= 0x80) { return Result.err("abilists name is not ASCII"); }
		end += 1;
	}
	if (end >= data.length || end == at) { return Result.err(TRUNCATED); }
	return Result.ok({ value: utf8String(data[at..end], false), next: end + 1 });
}

function leb128(data: Readonly<Span<uint8>>, at: int64): Result<Decoded, string> {
	let value: uint64 = 0;
	let shift: uint32 = 0;
	let cursor = at;
	while (true) {
		const byte = try byteAt(data, cursor);
		cursor += 1;
		if (shift > 63) { return Result.err("abilists number exceeds 64 bits"); }
		value |= ((byte & 0x7f) as uint64) << (shift as uint64);
		if ((byte & 0x80) == 0) { return Result.ok({ value, next: cursor }); }
		shift += 7;
	}
}

function sectionAt(
	data: Readonly<Span<uint8>>, at: int64, sized: boolean, versionCount: int32,
): Result<Section, string> {
	const low = try byteAt(data, at);
	const high = try byteAt(data, at + 1);
	const count = (low as int32) | ((high as int32) << 8);
	const symbols: AbiSymbol[] = [];
	let cursor = at + 2;
	let open = false;
	for (let i: int32 = 0; i < count; i += 1) {
		if (!open) {
			const name = try nameAt(data, cursor);
			cursor = name.next;
			symbols.push({ name: name.value, inclusions: [] });
			open = true;
		}
		const targets = try leb128(data, cursor);
		cursor = targets.next;
		let size: int32 = 0;
		if (sized) {
			const decoded = try leb128(data, cursor);
			if (decoded.value > 0xffff) { return Result.err("abilists object size exceeds 16 bits"); }
			size = decoded.value as int32;
			cursor = decoded.next;
		}
		const tagged = try byteAt(data, cursor);
		cursor += 1;
		const library = (tagged & 0x7f) as int32;
		if (library >= GLIBC_LIBRARIES.length) {
			return Result.err("abilists names library " + String(library));
		}
		const versions: int32[] = [];
		while (true) {
			const byte = try byteAt(data, cursor);
			cursor += 1;
			const version = (byte & 0x7f) as int32;
			if (version >= versionCount) {
				return Result.err("abilists names version " + String(version));
			}
			versions.push(version);
			if ((byte & 0x80) != 0) { break; }
		}
		symbols[symbols.length - 1].inclusions.push({
			targets: targets.value, library, size, versions,
		});
		if ((tagged & 0x80) != 0) { open = false; }
	}
	if (open) { return Result.err("abilists ends inside a symbol"); }
	return Result.ok({ symbols, next: cursor });
}

export function parseAbilists(data: Readonly<Span<uint8>>): Result<Abilists, string> {
	let cursor: int64 = 1;
	const libraryCount = (try byteAt(data, 0)) as int32;
	if (libraryCount != GLIBC_LIBRARIES.length) {
		return Result.err("abilists lists " + String(libraryCount) + " libraries");
	}
	for (const library of GLIBC_LIBRARIES) {
		const name = try nameAt(data, cursor);
		if (name.value != library.name) {
			return Result.err("abilists lists library " + name.value + " where " +
				library.name + " belongs");
		}
		cursor = name.next;
	}
	const versionCount = (try byteAt(data, cursor)) as int32;
	cursor += 1;
	if (versionCount > 128) { return Result.err("abilists lists more than 128 versions"); }
	const versions: GlibcVersion[] = [];
	for (let i: int32 = 0; i < versionCount; i += 1) {
		versions.push({
			major: (try byteAt(data, cursor)) as int32,
			minor: (try byteAt(data, cursor + 1)) as int32,
			patch: (try byteAt(data, cursor + 2)) as int32,
		});
		cursor += 3;
	}
	const targetCount = (try byteAt(data, cursor)) as int32;
	cursor += 1;
	if (targetCount > 64) { return Result.err("abilists lists more than 64 targets"); }
	const targets: string[] = [];
	for (let i: int32 = 0; i < targetCount; i += 1) {
		const name = try nameAt(data, cursor);
		targets.push(name.value);
		cursor = name.next;
	}
	const functions = try sectionAt(data, cursor, false, versionCount);
	const objects = try sectionAt(data, functions.next, true, versionCount);
	return Result.ok({
		versions, targets, functions: functions.symbols, objects: objects.symbols,
	});
}

function versionOrder(left: GlibcVersion, right: GlibcVersion): int32 {
	if (left.major != right.major) { return left.major - right.major; }
	if (left.minor != right.minor) { return left.minor - right.minor; }
	return left.patch - right.patch;
}

export function glibcVersionName(version: GlibcVersion): string {
	const short = String(version.major) + "." + String(version.minor);
	return version.patch == 0 ? short : short + "." + String(version.patch);
}

export struct StubSelection {
	target: int32;
	version: int32;
}

export function selectStubs(
	abi: Abilists, target: string, version: GlibcVersion,
): Result<StubSelection, string> {
	if (versionOrder(version, SEPARATE_LIBRARIES_END) >= 0) {
		return Result.err("glibc " + glibcVersionName(version) + " folds pthread, dl, rt and " +
			"util into libc, which these stubs keep apart: they serve versions before " +
			glibcVersionName(SEPARATE_LIBRARIES_END));
	}
	const targetIndex = abi.targets.indexOf(target) as int32;
	if (targetIndex < 0) { return Result.err("abilists has no target " + target); }
	for (let i: int32 = 0; i < abi.versions.length; i += 1) {
		if (versionOrder(abi.versions[i], version) == 0) {
			return Result.ok({ target: targetIndex, version: i });
		}
	}
	return Result.err("abilists has no glibc " + glibcVersionName(version));
}

export function versionScript(abi: Abilists, selection: StubSelection): string {
	let text = "";
	for (let i: int32 = 0; i <= selection.version; i += 1) {
		text += "GLIBC_" + glibcVersionName(abi.versions[i]) + " { };\n";
	}
	return text;
}

function symbolStubs(
	abi: Abilists, symbol: AbiSymbol, library: int32, selection: StubSelection, object: boolean,
): string {
	const versions: int32[] = [];
	const sizes: int32[] = [];
	let newest: int32 = -1;
	for (const inclusion of symbol.inclusions) {
		if (inclusion.library != library ||
			((inclusion.targets >> (selection.target as uint64)) & 1) == 0) { continue; }
		for (const version of inclusion.versions) {
			if (version > selection.version) { continue; }
			const seen = versions.indexOf(version) as int32;
			if (seen >= 0) {
				sizes[seen] = inclusion.size;
				continue;
			}
			versions.push(version);
			sizes.push(inclusion.size);
			if (version > newest) { newest = version; }
		}
	}
	let text = "";
	for (let i: int32 = 0; i < versions.length; i += 1) {
		const version = abi.versions[versions[i]];
		const name = glibcVersionName(version);
		const label = symbol.name + "_" + name.replaceAll(".", "_");
		const binding = versions[i] == newest ? "@@" : "@";
		text += ".balign 8\n.globl " + label + "\n.type " + label +
			(object ? ", %object\n.size " + label + ", " + String(sizes[i]) + "\n" : ", %function\n") +
			".symver " + label + ", " + symbol.name + binding + "GLIBC_" + name + ", remove\n" +
			label + (object ? ": .fill " + String(sizes[i]) + ", 1, 0\n" : ": .quad 0\n");
	}
	return text;
}

export function stubAssembly(abi: Abilists, library: int32, selection: StubSelection): string {
	const parts: string[] = [".text\n"];
	for (const symbol of abi.functions) {
		parts.push(symbolStubs(abi, symbol, library, selection, false));
	}
	parts.push(".data\n");
	for (const symbol of abi.objects) {
		parts.push(symbolStubs(abi, symbol, library, selection, true));
	}
	return parts.join("");
}
