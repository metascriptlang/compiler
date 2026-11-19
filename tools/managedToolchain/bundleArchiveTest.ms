import { cwd } from "std/process";
import { basename, ensureDir, isFile, join, removeAll, writeFile } from "std/fs";
import { randomUUIDSync } from "std/crypto";
import { readUtf8File } from "./textFile";
import { sha256File } from "./fileDigest";
import { captureToolUtf8 } from "./processCapture";
import { writeEngineContract } from "./engineFiles";
import {
	SUMS_NAME, archiveName, packBundle, publishedRow, sumsWith, tarProgram,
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

function packCases(dir: string): void {
	const bundle = join(dir, "msc-toolchain");
	written(join(bundle, "bin/clang"), "engine\n");
	written(join(bundle, "notices/LICENSE"), "notice\n");
	const sealed = writeEngineContract(bundle, "x86_64-linux", "23.1.4");
	if (!sealed.ok) { throw new Error(sealed.error); }
	const release = join(dir, "release");
	const packed = packBundle(bundle, release);
	if (!packed.ok) { throw new Error(packed.error); }
	const identity = readUtf8File(join(bundle, "IDENTITY"));
	expect(identity.ok && identity.value == packed.value.identity + "\n", "the packed identity is the bundle's");
	expect(isFile(packed.value.archive) && basename(packed.value.archive) ==
		archiveName("x86_64-linux", "23.1.4", packed.value.identity), "the archive is in the release directory");
	const digest = sha256File(packed.value.archive);
	const sums = readUtf8File(join(release, SUMS_NAME));
	expect(digest.ok && sums.ok && sums.value == digest.value + "  " + basename(packed.value.archive) + "\n" &&
		packed.value.sha256 == digest.value, "the sums line is the archive's digest");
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
	expectRefusal(packBundle(bundle, release), "is written once", "a second pack of the same bundle");
	written(join(bundle, "bin/clang"), "tampered\n");
	expectRefusal(packBundle(bundle, join(dir, "other")), "hash mismatch: bin/clang", "a bundle that fails its manifest");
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
