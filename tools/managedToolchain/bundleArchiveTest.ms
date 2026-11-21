import { cwd, platform } from "std/process";
import {
	basename, chmod, ensureDir, isExecutable, isFile, join, removeAll, symlink,
	writeFile,
} from "std/fs";
import { randomUUIDSync } from "std/crypto";
import { readUtf8File } from "./textFile";
import { sha256File } from "./fileDigest";
import { captureToolUtf8 } from "./processCapture";
import { samePhysicalFile } from "./nativePath";
import { hardLink, isSymbolicLink } from "./nativeAlias";
import { verifyEngineContract, writeEngineContract } from "./engineFiles";
import {
	SUMS_NAME, archiveName, packBundle, publishedRow, sumsWith, tarProgram,
	writeBundleTar,
} from "./bundleArchive";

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

function written(path: string, text: string): void {
	if (!ensureDir(path.slice(0, path.lastIndexOf("/"))).ok || !writeFile(path, text).ok) {
		throw new Error("cannot write " + path);
	}
}

const FIRST = "1111111111111111111111111111111111111111111111111111111111111111";
const SECOND = "2222222222222222222222222222222222222222222222222222222222222222";

function textCases(): void {
	expect(archiveName("x86_64-linux", "23.1.4", FIRST) ==
		"msc-toolchain-x86_64-linux-23.1.4-111111111111.tar.xz", "an archive is named by host, version and identity");
	const one = sumsWith("", "b.tar.xz", FIRST);
	expect(one.ok && one.value == FIRST + "  b.tar.xz\n", "the first line of the sums");
	const two = sumsWith(one.ok ? one.value : "", "a.tar.xz", SECOND);
	expect(two.ok && two.value == SECOND + "  a.tar.xz\n" + FIRST + "  b.tar.xz\n", "sums stay sorted by name");
	const again = sumsWith(two.ok ? two.value : "", "b.tar.xz", SECOND);
	expect(again.ok && again.value == SECOND + "  a.tar.xz\n" + SECOND + "  b.tar.xz\n", "a name keeps one line");
	expectRefusal(sumsWith("not a sums line\n", "a", FIRST), "is not '<sha256>  <name>'", "a malformed sums file");
	const row = publishedRow({
		host: "x86_64-linux", version: "23.1.4", identity: FIRST, archive: "/release/a.tar.xz",
		sha256: SECOND, bytes: 1,
	}, "https://example.invalid/v1");
	expect(row == "{ host: \"x86_64-linux\", url: \"https://example.invalid/v1/a.tar.xz\", sha256: \"" +
		SECOND + "\", identity: \"" + FIRST + "\" },", "the row of the published table");
}

const UNIX_ARCHIVE_SHA256 =
	"cda79e0f9b8d04c32d65a5aa93c595e7d439e7b9a0cfe0c9ccddae065520cd16";
const WINDOWS_ARCHIVE_SHA256 =
	"85b21272fa80077e0ba7fd3b2a7dbb5a95d02412bc4850c65e6f510ae03f47cd";

function fixtureBundle(bundle: string, windowsShape: boolean): void {
	written(join(bundle, "bin/llvm"), "engine\n");
	written(join(bundle, "notices/LICENSE"), "notice\n");
	const linked = hardLink(join(bundle, "bin/llvm"), join(bundle, "bin/ld.lld"));
	if (!linked.ok) { throw new Error(linked.error.message); }
	if (!windowsShape) {
		if (!chmod(join(bundle, "bin/llvm"), 0o755).ok ||
			!symlink("llvm", join(bundle, "bin/clang")).ok) {
			throw new Error("cannot finish the fixture links");
		}
	}
	const sealed = writeEngineContract(bundle, "x86_64-linux", "23.1.4");
	if (!sealed.ok) { throw new Error(sealed.error); }
	if (!windowsShape || platform == "windows") { return; }
	for (const file of [
		"bin/llvm", "notices/LICENSE", "HOST", "VERSION", "FILES.sha256", "IDENTITY",
	]) {
		if (!chmod(join(bundle, file), 0o755).ok) {
			throw new Error("cannot mark " + file + " executable");
		}
	}
}

function installCases(archive: string, stage: string, identity: string): void {
	if (!ensureDir(stage).ok) { throw new Error("cannot create " + stage); }
	const extracted = captureToolUtf8(tarProgram(),
		["xf", archive, "-C", stage, "--strip-components=1"]);
	expect(extracted.ok && extracted.value.returnCode == 0,
		"the host tar extracts the archive as the installer does");
	const contract = verifyEngineContract(stage);
	expect(contract.ok && contract.value.identity == identity,
		"the extracted tree passes its manifest with the packed identity");
	const linked = samePhysicalFile(join(stage, "bin/llvm"), join(stage, "bin/ld.lld"));
	expect(linked.ok && linked.value, "a hard link extracts as one file");
	if (platform == "windows") { return; }
	const symbolic = isSymbolicLink(join(stage, "bin/clang"));
	expect(symbolic.ok && symbolic.value, "a symlink extracts as a symlink");
	expect(isExecutable(join(stage, "bin/llvm")) &&
		!isExecutable(join(stage, "notices/LICENSE")), "the executable bit is kept");
}

function packCases(dir: string): void {
	const bundle = join(dir, "msc-toolchain");
	fixtureBundle(bundle, platform == "windows");
	const release = join(dir, "release");
	const packed = packBundle(bundle, release);
	if (!packed.ok) { throw new Error(packed.error); }
	const identity = readUtf8File(join(bundle, "IDENTITY"));
	expect(identity.ok && identity.value == packed.value.identity + "\n", "the packed identity is the bundle's");
	expect(isFile(packed.value.archive) && basename(packed.value.archive) ==
		archiveName("x86_64-linux", "23.1.4", packed.value.identity), "the archive is in the release directory");
	expect(!isFile(packed.value.archive.slice(0, packed.value.archive.length - 3)),
		"the uncompressed tar is removed");
	const digest = sha256File(packed.value.archive);
	const sums = readUtf8File(join(release, SUMS_NAME));
	expect(digest.ok && sums.ok && sums.value == digest.value + "  " + basename(packed.value.archive) + "\n" &&
		packed.value.sha256 == digest.value, "the sums line is the archive's digest");
	const expected = platform == "windows" ? WINDOWS_ARCHIVE_SHA256 : UNIX_ARCHIVE_SHA256;
	expect(packed.value.sha256 == expected, "the archive bytes are the fixture's on every host: " +
		packed.value.sha256);
	const listed = captureToolUtf8(tarProgram(), ["-tf", packed.value.archive]);
	let tops = "";
	if (listed.ok) {
		for (const line of listed.value.output.split("\n")) {
			const top = line.trim().split("/")[0];
			if (top != "" && !tops.contains("|" + top + "|")) { tops += "|" + top + "|"; }
		}
	}
	expect(listed.ok && listed.value.returnCode == 0 && tops == "|msc-toolchain|",
		"the archive holds the bundle under one top-level directory");
	installCases(packed.value.archive, join(dir, "stage"), packed.value.identity);
	const renamed = join(dir, "renamed");
	fixtureBundle(renamed, true);
	const again = packBundle(renamed, join(dir, "again"));
	expect(again.ok && again.value.sha256 == WINDOWS_ARCHIVE_SHA256,
		"the Windows-shaped tree under another directory name packs to the bytes Windows writes");
	expectRefusal(packBundle(bundle, release), "is written once", "a second pack of the same bundle");
	written(join(bundle, "notices/LICENSE"), "tampered\n");
	expectRefusal(packBundle(bundle, join(dir, "other")), "hash mismatch: notices/LICENSE", "a bundle that fails its manifest");
	const deep = join(dir, "deep");
	written(join(deep, "x".repeat(101)), "\n");
	expectRefusal(writeBundleTar(deep, join(dir, "deep.tar")), "does not fit a ustar name",
		"a path past the ustar name field");
}

function run(): void {
	textCases();
	const token = randomUUIDSync();
	if (!token.ok) { throw new Error(token.error.message); }
	const dir = join(join(cwd(), "out"), "bundleArchiveTest-" + token.value);
	packCases(dir);
	if (!removeAll(dir).ok) { throw new Error("cannot remove " + dir); }
	console.log("bundleArchive: " + String(cases) + " cases OK");
}

when (!testBuild) { run(); }
