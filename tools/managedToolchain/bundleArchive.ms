import { env, platform } from "std/process";
import { basename, dirname, ensureDir, isFile, join } from "std/fs";
import { sha256File } from "./fileDigest";
import { readUtf8File } from "./textFile";
import { captureToolUtf8 } from "./processCapture";
import {
	absoluteEnginePath, engineFileSize, engineIo, verifyEngineContract, writeEngineText,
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

export function packBundle(bundle: string, outputDirectory: string): Result<PackedBundle, string> {
	const root = try absoluteEnginePath(bundle);
	const contract = try verifyEngineContract(root);
	const output = try absoluteEnginePath(outputDirectory);
	try engineIo(ensureDir(output));
	const archive = join(output, archiveName(contract.host, contract.version, contract.identity));
	if (isFile(archive)) { return Result.err(archive + " exists: an archive is written once"); }
	const packed = try captureToolUtf8(tarProgram(),
		["-cJf", archive, "-C", dirname(root), basename(root)]);
	if (packed.returnCode != 0) {
		return Result.err("tar cannot write " + archive + ": " + packed.errorOutput);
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
