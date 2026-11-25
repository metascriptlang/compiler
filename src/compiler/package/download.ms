// msc download — fetch, verify, and extract packages from the registry.
//
// Flow:
//   1. fetchSync(archiveUrl) → raw zip bytes
//   2. sha256(bytes) == lockfile.integrity → verified
//   3. write to cache/download/registry/<name>/<version>.zip
//   4. extract to cache/extracted/<name>@<version>.partial/, then rename it to
//      cache/extracted/<name>@<version>/ (the rename is the commit)
//   5. every extracted file is chmod 0444

import { exists, writeFileBytes, ensureDir, chmod, rename, removeAll } from "std/fs";
import { join, dirname } from "std/fs/path";
import { createHeaders } from "std/http/headers";
import { sha256Sync, toBase64 } from "std/crypto";
import { Buffer } from "std/core/buffer";
import { openZip, zipEntries, zipExtract, zipFindByName, closeZip, ZipReader, newZipWriter, zipAdd, zipFinalize, closeZipWriter } from "std/compress/zip";
import { tmpDir } from "../../utils/path";
import { registryDownloadPath, registrySrcPath } from "./cache";
import { isAbsoluteEntry, leavesPackage } from "./bin";

export enum PackageError {
	NoCacheDir,
	Download,
	HttpStatus,
	Integrity,
	BadArchive,
	UnsafePath,
	Write,
}

export function packageErrorMessage(e: PackageError): string {
	return match (e) {
		PackageError.NoCacheDir => "HOME not set, cannot resolve cache path",
		PackageError.Download => "download failed",
		PackageError.HttpStatus => "registry did not return HTTP 200",
		PackageError.Integrity => "integrity missing or mismatched",
		PackageError.BadArchive => "invalid zip archive",
		PackageError.UnsafePath => "archive entry would be written outside the package",
		PackageError.Write => "could not write the extracted files",
	};
}

function verifyIntegrity(archiveBytes: Buffer, expectedIntegrity: string): Result<void, PackageError> {
	if (expectedIntegrity == "") return Result.err(PackageError.Integrity);
	const hash = sha256Sync(archiveBytes);
	if (!hash.ok) return Result.err(PackageError.Integrity);
	if ("sha256-" + toBase64(hash.value) != expectedIntegrity) return Result.err(PackageError.Integrity);
	return Result.ok(null);
}

function entryRelativePath(entryName: string): string {
	if (entryName.length > 8 && entryName.slice(0, 8) == "package/") {
		return entryName.slice(8, entryName.length);
	}
	return entryName;
}

function writeEntries(reader: ZipReader, destDir: string): Result<int32, PackageError> {
	const entries = zipEntries(reader);
	let written: int32 = 0;
	for (const entry of entries) {
		if (entry.isDir) continue;
		const entryPath = entryRelativePath(entry.name);
		if (entryPath == "manifest.json") continue;
		if (isAbsoluteEntry(entryPath) || leavesPackage(entryPath)) return Result.err(PackageError.UnsafePath);

		const idx = zipFindByName(reader, entry.name);
		if (idx < 0) return Result.err(PackageError.BadArchive);
		const content = zipExtract(reader, idx);
		if (!content.ok) return Result.err(PackageError.BadArchive);

		const outPath = join(destDir, entryPath);
		if (!ensureDir(dirname(outPath)).ok) return Result.err(PackageError.Write);
		if (!writeFileBytes(outPath, content.value).ok) return Result.err(PackageError.Write);
		if (!chmod(outPath, 292 as int32).ok) return Result.err(PackageError.Write);
		written = written + 1;
	}
	return Result.ok(written);
}

export function extractArchive(archiveBytes: Buffer, destDir: string): Result<int32, PackageError> {
	const zip = openZip(archiveBytes);
	if (!zip.ok) return Result.err(PackageError.BadArchive);
	const result = writeEntries(zip.value, destDir);
	closeZip(zip.value);
	return result;
}

// A staging directory no other download of the same package shares.
function partialDirFor(extractedPath: string): string {
	return extractedPath + ".partial-" + Date.now().toString() + "-" + Math.floor(Math.random() * 1000000000).toString();
}

// Download and verify a package archive from the registry, then extract it.
// The extracted directory appears only after a complete extract.
export function downloadPackage(name: string, version: string, archiveUrl: string, expectedIntegrity: string): Result<void, PackageError> {
	const extractedPath = registrySrcPath(name, version);
	if (extractedPath == "") return Result.err(PackageError.NoCacheDir);
	if (exists(extractedPath)) return Result.ok(null);

	console.log(`  downloading ${name}@${version}...`);
	const resp = fetchSync(archiveUrl, {
		method: "GET",
		body: "",
		headers: createHeaders(),
		timeout: 60000,
		maxRedirects: 5,
	});
	if (!resp.ok) return Result.err(PackageError.Download);
	if (resp.value.status != 200) return Result.err(PackageError.HttpStatus);
	const archiveBytes = resp.value.bytes;

	const _verified = try verifyIntegrity(archiveBytes, expectedIntegrity);

	const dlPath = registryDownloadPath(name, version);
	if (dlPath != "") {
		if (!ensureDir(dirname(dlPath)).ok) return Result.err(PackageError.Write);
		if (!writeFileBytes(dlPath, archiveBytes).ok) return Result.err(PackageError.Write);
	}

	const partialPath = partialDirFor(extractedPath);
	if (!ensureDir(partialPath).ok) return Result.err(PackageError.Write);
	const extracted = extractArchive(archiveBytes, partialPath);
	if (!extracted.ok) {
		removeAll(partialPath);
		return Result.err(extracted.error);
	}
	if (!rename(partialPath, extractedPath).ok) {
		removeAll(partialPath);
		// A concurrent download of the same package published its directory first.
		if (exists(extractedPath)) return Result.ok(null);
		return Result.err(PackageError.Write);
	}
	console.log(`  extracted ${name}@${version} (${extracted.value.toString()} files)`);
	return Result.ok(null);
}

function testArchive(names: string[]): Buffer {
	const made = newZipWriter();
	if (!made.ok) return Buffer.alloc(0);
	for (const n of names) {
		if (!zipAdd(made.value, n, "x").ok) return Buffer.alloc(0);
	}
	const bytes = zipFinalize(made.value);
	closeZipWriter(made.value);
	if (!bytes.ok) return Buffer.alloc(0);
	return bytes.value;
}

function freshDir(label: string): string {
	const dir = join(tmpDir(), "mscDownloadTest-" + label);
	removeAll(dir);
	ensureDir(dir);
	return dir;
}

test "a plain archive extracts with the package prefix stripped" {
	const dir = freshDir("plain");
	const r = extractArchive(testArchive(["package/lib/a.ms", "package/manifest.json"]), dir);
	assert r.ok;
	if (r.ok) assert r.value == 1;
	assert exists(join(dir, "lib/a.ms"));
	assert !exists(join(dir, "manifest.json"));
}

test "an entry with a parent segment is refused and writes nothing outside" {
	const dir = freshDir("dotdot");
	const inner = join(dir, "inner");
	ensureDir(inner);
	const r = extractArchive(testArchive(["package/../../escaped.txt"]), inner);
	assert !r.ok;
	if (!r.ok) assert r.error == PackageError.UnsafePath;
	assert !exists(join(dir, "escaped.txt"));
}

test "an absolute entry is refused" {
	const dir = freshDir("abs");
	const r = extractArchive(testArchive(["package//tmp/mscDownloadTestAbs.txt"]), dir);
	assert !r.ok;
	if (!r.ok) assert r.error == PackageError.UnsafePath;
	assert !exists("/tmp/mscDownloadTestAbs.txt");
}

test "bytes that are not a zip are refused" {
	const r = extractArchive(Buffer.fromString("not a zip", "utf8"), freshDir("bad"));
	assert !r.ok;
	if (!r.ok) assert r.error == PackageError.BadArchive;
}

test "integrity must be present and match" {
	const bytes = testArchive(["package/a.ms"]);
	const good = sha256Sync(bytes);
	assert good.ok;
	if (good.ok) assert verifyIntegrity(bytes, "sha256-" + toBase64(good.value)).ok;
	assert !verifyIntegrity(bytes, "").ok;
	assert !verifyIntegrity(bytes, "sha256-AAAA").ok;
}

test "two downloads of one package stage in different directories" {
	const target = join(tmpDir(), "mscDownloadTest-target");
	assert partialDirFor(target) != partialDirFor(target);
	assert partialDirFor(target).startsWith(target + ".partial-");
}
