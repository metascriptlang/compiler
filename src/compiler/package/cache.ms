// Cache — ~/.metascript/cache path helpers.
// Pure functions for computing cache paths from package identities.
// Filesystem operations (download, extract, flock) land in later phases.
// See docs/PACKAGE.md for the cache layout specification.

import { exists } from "std/fs";
import { platform } from "std/process";
import { join } from "std/fs/path";
import { metascriptHome } from "../../utils/path";

// --- Base path ---

// Returns the cache root: ~/.metascript/cache
export function cacheRoot(): string {
	const home = metascriptHome();
	if (home == "") return "";
	return join(home, "cache");
}

// --- Registry paths ---

// Extracted package path for a registry package.
// Example: registrySrcPath("cool-json", "1.2.3") → "~/.metascript/cache/extracted/cool-json@v1.2.3"
export function registrySrcPath(name: string, version: string): string {
	const root = cacheRoot();
	if (root == "") return "";
	return `${root}/extracted/${name}@${version}`;
}

// Download archive path for a registry package.
export function registryDownloadPath(name: string, version: string): string {
	const root = cacheRoot();
	if (root == "") return "";
	return `${root}/download/registry/${name}/${version}.zip`;
}

// --- Git paths ---

const WINDOWS_FILE_NAME_FORBIDDEN = ["%", ":", "<", ">", "\"", "|", "?", "*"];

export function urlDirsOn(os: string, url: string): string {
	if (os != "windows") return url;
	let dirs = url;
	for (const c of WINDOWS_FILE_NAME_FORBIDDEN) dirs = dirs.replaceAll(c, `%${c.charCodeAt(0).toString(16).toUpperCase()}`);
	return dirs;
}

test "a git URL names cache directories as written, and on Windows with its forbidden characters percent-encoded" {
	assert urlDirsOn("linux", "file:///tmp/a?b") == "file:///tmp/a?b";
	assert urlDirsOn("windows", "file:///C:/tmp/repo") == "file%3A///C%3A/tmp/repo";
	assert urlDirsOn("windows", "https://h/x%3Ay?z") == "https%3A//h/x%253Ay%3Fz";
	assert urlDirsOn("windows", "https://h/x:y") != urlDirsOn("windows", "https://h/x%3Ay");
}

function urlDirs(url: string): string {
	return urlDirsOn(platform, url);
}

// Extracted package path for a git source.
// Example: gitSrcPath("github.com/acme/foo", "abc123def4") → "~/.metascript/cache/extracted/github.com/acme/foo@abc123def4"
export function gitSrcPath(url: string, commit: string): string {
	const root = cacheRoot();
	if (root == "") return "";
	return `${root}/extracted/${urlDirs(url)}@${commit}`;
}

// Download archive path for a git package.
export function gitDownloadPath(url: string, commit: string): string {
	const root = cacheRoot();
	if (root == "") return "";
	return `${root}/download/git/${urlDirs(url)}/${commit}.zip`;
}

// --- Cache check ---

// Check if a package is already extracted in the cache.
export function isCached(srcPath: string): boolean {
	if (srcPath == "") return false;
	return exists(srcPath);
}

// --- Inline tests ---

test "cacheRoot uses HOME" {
	const root = cacheRoot();
	assert root.length > 0;
	assert root.endsWith("/.metascript/cache");
}

test "registrySrcPath format" {
	const p = registrySrcPath("cool-json", "1.2.3");
	assert p.endsWith("/extracted/cool-json@1.2.3");
}

test "gitSrcPath format" {
	const p = gitSrcPath("github.com/acme/foo", "abc123");
	assert p.endsWith("/extracted/github.com/acme/foo@abc123");
}

test "registryDownloadPath format" {
	const p = registryDownloadPath("cool-json", "1.2.3");
	assert p.endsWith("/download/registry/cool-json/1.2.3.zip");
}
