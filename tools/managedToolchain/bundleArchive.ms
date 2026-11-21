import { env, platform } from "std/process";
import {
	basename, dirname, ensureDir, isExecutable, isFile, join, readFileBytes,
	remove, writeFileBytes,
} from "std/fs";
import { sha256File } from "./fileDigest";
import { readUtf8File } from "./textFile";
import { captureToolUtf8 } from "./processCapture";
import { appendBytes } from "./byteAppend";
import { physicalFileIdentity } from "./nativePath";
import { isSymbolicLink, readStoredSiblingName } from "./nativeAlias";
import {
	FileLinks, absoluteEnginePath, engineFileSize, engineIo, inventoryTree,
	sortEnginePaths, verifyEngineContract, writeEngineText,
} from "./engineFiles";

export const SUMS_NAME = "SHA256SUMS";
const IDENTITY_PREFIX: int32 = 12;

export struct PackedBundle {
	host: string;
	version: string;
	identity: string;
	archive: string;
	sha256: string;
	bytes: int64;
}

export function archiveName(host: string, version: string, identity: string): string {
	return "msc-toolchain-" + host + "-" + version + "-" + identity.slice(0, IDENTITY_PREFIX) +
		".tar.xz";
}

function sumsEntry(line: string): Result<string[], string> {
	if (line.length < 67 || line.slice(64, 66) != "  ") {
		return Result.err(SUMS_NAME + " line is not '<sha256>  <name>': " + line);
	}
	return Result.ok([line.slice(66), line.slice(0, 64)]);
}

export function sumsWith(existing: string, name: string, sha256: string): Result<string, string> {
	const digests = new Map<string, string>();
	for (const line of existing.split("\n")) {
		if (line == "") { continue; }
		const entry = try sumsEntry(line);
		digests.set(entry[0], entry[1]);
	}
	digests.set(name, sha256);
	const names: string[] = [];
	for (const known of digests.keys()) { names.push(known); }
	names.sort();
	let text = "";
	for (const known of names) { text += (digests.get(known) ?? "") + "  " + known + "\n"; }
	return Result.ok(text);
}

export function publishedRow(packed: PackedBundle, urlBase: string): string {
	const url = (urlBase.endsWith("/") ? urlBase : urlBase + "/") + basename(packed.archive);
	return "{ host: \"" + packed.host + "\", url: \"" + url + "\", sha256: \"" + packed.sha256 +
		"\", identity: \"" + packed.identity + "\" },";
}

export function tarProgram(): string {
	const system = env.get("SystemRoot");
	return platform == "windows" && system != "" ? join(system, "System32/tar.exe") : "tar";
}

const ARCHIVE_TOP = "msc-toolchain";
const BLOCK: int32 = 512;
const RECORD: int64 = 10240;
const NAME_FIELD: int32 = 100;
const PREFIX_FIELD: int32 = 155;
const LINK_FIELD: int32 = 100;
const DIRECTORY_MODE: int32 = 0o755;
const EXECUTABLE_MODE: int32 = 0o755;
const FILE_MODE: int32 = 0o644;
const SYMLINK_MODE: int32 = 0o777;
const REGULAR: uint8 = "0".code as uint8;
const HARD_LINK: uint8 = "1".code as uint8;
const SYMBOLIC_LINK: uint8 = "2".code as uint8;
const DIRECTORY: uint8 = "5".code as uint8;

struct TarMember {
	name: string;
	typeflag: uint8;
	mode: int32;
	size: int64;
	link: string;
}

function putText(header: Buffer, at: int32, text: string): void {
	const bytes = text.asBytes();
	for (let i: int32 = 0; i < (bytes.length as int32); i += 1) {
		header[at + i] = bytes[i];
	}
}

function putOctal(
	header: Buffer, at: int32, width: int32, value: int64,
): Result<void, string> {
	let rest = value;
	for (let i: int32 = width - 2; i >= 0; i -= 1) {
		header[at + i] = ("0".code + (rest % 8)) as uint8;
		rest = rest / 8;
	}
	if (value < 0 || rest != 0) {
		return Result.err("tar field of " + String(width) + " bytes cannot hold " +
			String(value));
	}
	return Result.ok(null);
}

function ustarPath(path: string): Result<string[], string> {
	const length = path.byteLength() as int32;
	if (length <= NAME_FIELD) { return Result.ok(["", path]); }
	for (let at: int32 = 0; at < length - 1; at += 1) {
		if (path.byteAt(at) != "/".code || length - at - 1 > NAME_FIELD) { continue; }
		if (at > PREFIX_FIELD) { break; }
		return Result.ok([path.byteSlice(0, at), path.byteSlice(at + 1, length)]);
	}
	return Result.err("path does not fit a ustar name and prefix: " + path);
}

function ustarHeader(member: TarMember): Result<Buffer, string> {
	const header = Buffer.alloc(BLOCK);
	const path = try ustarPath(member.name);
	if ((member.link.asBytes().length as int32) > LINK_FIELD) {
		return Result.err("link target does not fit a ustar header: " +
			member.name + " -> " + member.link);
	}
	putText(header, 0, path[1]);
	try putOctal(header, 100, 8, member.mode as int64);
	try putOctal(header, 108, 8, 0);
	try putOctal(header, 116, 8, 0);
	try putOctal(header, 124, 12, member.size);
	try putOctal(header, 136, 12, 0);
	header.fill(" ".code, 148, 156);
	header[156] = member.typeflag;
	putText(header, 157, member.link);
	putText(header, 257, "ustar");
	putText(header, 263, "00");
	putText(header, 345, path[0]);
	let sum: int64 = 0;
	for (let i: int32 = 0; i < BLOCK; i += 1) { sum += header[i] as int64; }
	try putOctal(header, 148, 7, sum);
	header[154] = 0;
	return Result.ok(header);
}

function append(tar: string, bytes: Readonly<Span<uint8>>): Result<void, string> {
	return engineIo(appendBytes(tar, bytes));
}

function appendMember(
	tar: string, member: TarMember, data: Buffer | null,
): Result<int64, string> {
	try append(tar, try ustarHeader(member));
	if (data == null) { return Result.ok(BLOCK as int64); }
	try append(tar, data);
	const padding = (BLOCK as int64 - member.size % (BLOCK as int64)) %
		(BLOCK as int64);
	if (padding > 0) { try append(tar, Buffer.alloc(padding as int32)); }
	return Result.ok((BLOCK as int64) + member.size + padding);
}

function parentDirectories(files: string[]): Set<string> {
	const directories = new Set<string>();
	for (const file of files) {
		let slash = file.lastIndexOf("/");
		while (slash > 0) {
			const parent = file.slice(0, slash);
			directories.add(parent);
			slash = parent.lastIndexOf("/");
		}
	}
	return directories;
}

export function writeBundleTar(root: string, tar: string): Result<void, string> {
	const files = try inventoryTree(root, FileLinks.ContainedFiles);
	const directories = parentDirectories(files);
	const paths: string[] = [];
	for (const directory of directories) { paths.push(directory); }
	for (const file of files) { paths.push(file); }
	sortEnginePaths(paths);
	try engineIo(writeFileBytes(tar, Buffer.alloc(0)));
	let written = try appendMember(tar, {
		name: ARCHIVE_TOP + "/", typeflag: DIRECTORY, mode: DIRECTORY_MODE, size: 0,
		link: "",
	}, null);
	const firstPathOf = new Map<string, string>();
	for (const rel of paths) {
		const name = ARCHIVE_TOP + "/" + rel;
		if (directories.has(rel)) {
			written += try appendMember(tar, {
				name: name + "/", typeflag: DIRECTORY, mode: DIRECTORY_MODE, size: 0,
				link: "",
			}, null);
			continue;
		}
		const path = join(root, rel);
		const symbolic = isSymbolicLink(path);
		if (!symbolic.ok) { return Result.err(symbolic.error.message); }
		if (symbolic.value) {
			const target = readStoredSiblingName(path);
			if (!target.ok) { return Result.err(target.error.message); }
			written += try appendMember(tar, {
				name, typeflag: SYMBOLIC_LINK, mode: SYMLINK_MODE, size: 0,
				link: target.value,
			}, null);
			continue;
		}
		const mode = isExecutable(path) ? EXECUTABLE_MODE : FILE_MODE;
		const identity = physicalFileIdentity(path);
		if (!identity.ok) { return Result.err(identity.error.message); }
		const first = firstPathOf.get(identity.value);
		if (first != null) {
			written += try appendMember(tar, {
				name, typeflag: HARD_LINK, mode, size: 0,
				link: ARCHIVE_TOP + "/" + first,
			}, null);
			continue;
		}
		firstPathOf.set(identity.value, rel);
		const data = readFileBytes(path);
		if (!data.ok) {
			return Result.err("cannot read " + path + ": " + data.error.message);
		}
		written += try appendMember(tar, {
			name, typeflag: REGULAR, mode, size: data.value.length as int64, link: "",
		}, data.value);
	}
	const end = written + 2 * (BLOCK as int64);
	const trailer = 2 * (BLOCK as int64) + (RECORD - end % RECORD) % RECORD;
	return append(tar, Buffer.alloc(trailer as int32));
}

function compressTar(tar: string, archive: string): Result<void, string> {
	if (archive != tar + ".xz") {
		return Result.err("the archive is the tar's name plus .xz: " + archive);
	}
	const compressed = platform == "linux"
		? captureToolUtf8("xz", ["-T1", "-6", "--check=crc64", "-q", tar])
		: captureToolUtf8(tarProgram(), [
			"--format", "raw", "--options", "xz:compression-level=6,xz:threads=1",
			"-cJf", archive, "-C", dirname(tar), basename(tar),
		]);
	if (!compressed.ok) { return Result.err(compressed.error); }
	if (compressed.value.returnCode != 0) {
		return Result.err("cannot compress " + tar + ": " +
			compressed.value.errorOutput);
	}
	if (isFile(tar)) { try engineIo(remove(tar)); }
	return Result.ok(null);
}

export function packBundle(bundle: string, outputDirectory: string): Result<PackedBundle, string> {
	const root = try absoluteEnginePath(bundle);
	const contract = try verifyEngineContract(root);
	const output = try absoluteEnginePath(outputDirectory);
	try engineIo(ensureDir(output));
	const archive = join(output, archiveName(contract.host, contract.version, contract.identity));
	if (isFile(archive)) { return Result.err(archive + " exists: an archive is written once"); }
	const tar = archive.slice(0, archive.length - 3);
	const written = writeBundleTar(root, tar);
	const packed: Result<void, string> = written.ok
		? compressTar(tar, archive) : written;
	if (!packed.ok) {
		for (const partial of [tar, archive]) {
			if (isFile(partial)) { remove(partial); }
		}
		return Result.err("cannot write " + archive + ": " + packed.error);
	}
	const sha256 = try sha256File(archive);
	const sums = join(output, SUMS_NAME);
	const existing = isFile(sums) ? try readUtf8File(sums) : "";
	try writeEngineText(sums, try sumsWith(existing, basename(archive), sha256));
	return Result.ok({
		host: contract.host, version: contract.version, identity: contract.identity,
		archive, sha256, bytes: try engineFileSize(archive),
	});
}
