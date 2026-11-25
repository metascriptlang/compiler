// Git sources — resolve a ref to a commit, fetch the tree into the cache, hash it.
//
// A `git:` spec is `git:<host>/<path>@<tag|sha>`; the remote is `https://<host>/<path>`.
// `git:file:///<abs path>@<ref>` names a local repository and is what the tests serve.
// The system `git` does the fetching: one commit, depth 1, no history kept in the cache.
//
// The tree hash is a SHA-256 over the files sorted by relative path; each file contributes
// SHA-256(path, 0, 0, content). Directories, `.git` and the file mode are not hashed.

import { exists, ensureDir, removeAll, rename, readDir, readFileBytes, writeFile, isLinkLike } from "std/fs";
import { join, dirname } from "std/fs/path";
import { execFileCapture, findOnPath, env, ProcessError } from "std/process";
import { Hasher, toBase64 } from "std/crypto";
import { Buffer } from "std/core/buffer";
import { tmpDir } from "../../utils/path";
import { gitSrcPath } from "./cache";

export interface GitSpec {
	url: string;
	ref: string;
}

export interface GitFetch {
	commit: string;
	hash: string;
}

export function isGitDep(spec: string): boolean {
	return spec.length > 4 && spec.startsWith("git:");
}

export function parseGitSpec(spec: string): Result<GitSpec, string> {
	if (!isGitDep(spec)) return Result.err(`'${spec}' is not a git: source`);
	const body = spec.slice(4, spec.length);
	const at = body.lastIndexOf("@");
	if (at <= 0 || at == body.length - 1) {
		return Result.err(`git source '${spec}' needs an explicit ref: git:<host>/<path>@<tag|sha>`);
	}
	const url = body.slice(0, at);
	if (url.startsWith("https://") || url.startsWith("http://")) {
		return Result.err(`git source '${spec}' names a scheme; write git:<host>/<path>@<tag|sha> (https is implied), e.g. git:github.com/owner/repo@ref`);
	}
	return Result.ok({ url, ref: body.slice(at + 1, body.length) });
}

export function remoteOf(url: string): string {
	return url.startsWith("file://") ? url : "https://" + url;
}

export function isCommitSha(ref: string): boolean {
	if (ref.length != 40) return false;
	for (let i = 0; i < ref.length; i++) {
		const c = ref.charAt(i);
		const hex = (c >= "0" && c <= "9") || (c >= "a" && c <= "f") || (c >= "A" && c <= "F");
		if (!hex) return false;
	}
	return true;
}

function gitFailure(what: string, error: ProcessError): string {
	const detail = (error.errorOutput + error.output).trim();
	return `git ${what} failed: ${detail != "" ? detail : error.message}`;
}

// Every git call runs non-interactive: a remote that wants credentials fails instead of prompting on the terminal.
export function runGit(args: string[], cwd: string = ""): Result<string, ProcessError> {
	env.set("GIT_TERMINAL_PROMPT", "0");
	return execFileCapture("git", args, cwd);
}

function requireGit(): Result<void, string> {
	if (findOnPath("git") == "") {
		return Result.err("git is required for git: dependencies but was not found on PATH");
	}
	return Result.ok(null);
}

// A tag's commit is the peeled one for an annotated tag; a tag wins over a branch of the same name.
export function resolveRef(url: string, ref: string): Result<string, string> {
	if (isCommitSha(ref)) return Result.ok(ref.toLowerCase());
	const _git = try requireGit();
	const tag = "refs/tags/" + ref;
	const listed = runGit(["ls-remote", remoteOf(url), tag, tag + "^{}", "refs/heads/" + ref]);
	if (!listed.ok) return Result.err(gitFailure("ls-remote " + remoteOf(url), listed.error));
	let peeled = "";
	let plain = "";
	let branch = "";
	for (const line of listed.value.split("\n")) {
		const cols = line.trim().split("\t");
		if (cols.length != 2) continue;
		if (cols[1] == tag + "^{}") peeled = cols[0];
		else if (cols[1] == tag) plain = cols[0];
		else if (cols[1] == "refs/heads/" + ref) branch = cols[0];
	}
	const found = peeled != "" ? peeled : (plain != "" ? plain : branch);
	if (found == "") return Result.err(`ref not found: ${ref} in ${remoteOf(url)}`);
	return Result.ok(found);
}

function collectFiles(root: string): Result<string[], string> {
	const files: string[] = [];
	const stack: string[] = [""];
	while (stack.length > 0) {
		const rel = stack.pop();
		const names = readDir(rel == "" ? root : join(root, rel));
		for (const raw of names) {
			const isDirEntry = raw.endsWith("/");
			const name = isDirEntry ? raw.slice(0, raw.length - 1) : raw;
			const childRel = rel == "" ? name : rel + "/" + name;
			const link = isLinkLike(join(root, childRel));
			if (link.ok && link.value) {
				return Result.err(`package contains the symlink '${childRel}', which a git: dependency cannot hold`);
			}
			if (isDirEntry) stack.push(childRel);
			else files.push(childRel);
		}
	}
	files.sort();
	return Result.ok(files);
}

export function treeHash(root: string): Result<string, string> {
	const files = try collectFiles(root);
	const total = Hasher.create("sha256");
	const zeros = new Buffer(2);
	for (const rel of files) {
		const content = readFileBytes(join(root, rel));
		if (!content.ok) return Result.err(`unable to hash '${rel}'`);
		const one = Hasher.create("sha256");
		one.update(rel);
		one.update(zeros);
		one.update(content.value);
		total.update(one.digest());
	}
	return Result.ok("sha256-" + toBase64(total.digest()));
}

function stagingDirFor(target: string): string {
	return target + ".partial-" + Date.now().toString() + "-" + Math.floor(Math.random() * 1000000000).toString();
}

function fetchTree(remote: string, commit: string, stage: string): Result<void, string> {
	const git = (what: string, args: string[]): Result<void, string> => {
		const r = runGit(args);
		if (!r.ok) return Result.err(gitFailure(what, r.error));
		return Result.ok(null);
	};
	const _init = try git("init", ["init", "-q", stage]);
	const _fetch = try git("fetch " + commit, ["-C", stage, "fetch", "-q", "--depth", "1", remote, commit]);
	const _checkout = try git("checkout " + commit, ["-C", stage, "-c", "core.autocrlf=false", "checkout", "-q", "--detach", "FETCH_HEAD"]);
	const head = runGit(["-C", stage, "rev-parse", "HEAD"]);
	if (!head.ok) return Result.err(gitFailure("rev-parse", head.error));
	if (head.value.trim() != commit) return Result.err(`fetched ${head.value.trim()} where ${commit} was asked for`);
	removeAll(join(stage, ".git"));
	return Result.ok(null);
}

// Publish `<cache>/extracted/<url>@<commit>/` after a complete fetch. `expectedHash` is "" when the
// tree is being locked for the first time. An existing cache directory is checked, not fetched again.
export function fetchGit(url: string, commit: string, expectedHash: string): Result<GitFetch, string> {
	const target = gitSrcPath(url, commit);
	if (target == "") return Result.err("HOME not set, cannot resolve cache path");
	if (exists(target)) {
		const present = try treeHash(target);
		if (expectedHash != "" && present != expectedHash) return Result.err(hashMismatch(url, commit, expectedHash, present));
		return Result.ok({ commit, hash: present });
	}
	const _git = try requireGit();
	console.log(`  fetching ${url}@${commit}...`);
	if (!ensureDir(dirname(target)).ok) return Result.err(`could not create ${dirname(target)}`);
	const stage = stagingDirFor(target);
	const fetched = fetchTree(remoteOf(url), commit, stage);
	if (!fetched.ok) {
		removeAll(stage);
		return Result.err(fetched.error);
	}
	const hash = treeHash(stage);
	if (!hash.ok) {
		removeAll(stage);
		return Result.err(hash.error);
	}
	if (expectedHash != "" && hash.value != expectedHash) {
		removeAll(stage);
		return Result.err(hashMismatch(url, commit, expectedHash, hash.value));
	}
	if (!rename(stage, target).ok) {
		removeAll(stage);
		if (!exists(target)) return Result.err(`could not publish ${target}`);
	}
	return Result.ok({ commit, hash: hash.value });
}

export function hashMismatch(url: string, commit: string, declared: string, computed: string): string {
	return `hash mismatch for ${url}@${commit}: msc.lock declares '${declared}' but the tree has '${computed}'`;
}

function freshDir(label: string): string {
	const dir = join(tmpDir(), "mscGitTest-" + label);
	removeAll(dir);
	ensureDir(dir);
	return dir;
}

test "a git spec splits on its last @ and needs a ref" {
	const spec = parseGitSpec("git:github.com/acme/foo@v1.2.3");
	assert spec.ok;
	if (spec.ok) assert spec.value.url == "github.com/acme/foo" && spec.value.ref == "v1.2.3";
	assert !parseGitSpec("git:github.com/acme/foo").ok;
	assert !parseGitSpec("git:github.com/acme/foo@").ok;
	assert !parseGitSpec("git:@v1").ok;
}

test "a git source that names a scheme is refused with the short form to write" {
	const refused = parseGitSpec("git:https://github.com/acme/foo@v1");
	assert !refused.ok;
	if (!refused.ok) assert refused.error.includes("git:https://github.com/acme/foo@v1") && refused.error.includes("git:github.com/owner/repo@ref");
	assert !parseGitSpec("git:http://github.com/acme/foo@v1").ok;
	const local = parseGitSpec("git:file:///tmp/foo.git@v1");
	assert local.ok;
	if (local.ok) assert local.value.url == "file:///tmp/foo.git";
}

test "every git call runs with terminal prompts off" {
	env.set("GIT_TERMINAL_PROMPT", "1");
	const seen = runGit(["-c", "alias.promptprobe=!echo $GIT_TERMINAL_PROMPT", "promptprobe"]);
	assert seen.ok;
	if (seen.ok) assert seen.value.trim() == "0";
}

test "a remote is https unless it names a file:// repository" {
	assert remoteOf("github.com/acme/foo") == "https://github.com/acme/foo";
	assert remoteOf("file:///tmp/foo.git") == "file:///tmp/foo.git";
}

test "only forty hex digits are a commit" {
	assert isCommitSha("0123456789abcdef0123456789abcdef01234567");
	assert !isCommitSha("v1.2.3");
	assert !isCommitSha("0123456789abcdef0123456789abcdef0123456");
}

test "the tree hash follows content and path, not creation order" {
	const a = freshDir("hashA");
	const b = freshDir("hashB");
	writeFile(join(a, "one.txt"), "1");
	ensureDir(join(a, "d"));
	writeFile(join(a, "d/two.txt"), "2");
	ensureDir(join(b, "d"));
	writeFile(join(b, "d/two.txt"), "2");
	writeFile(join(b, "one.txt"), "1");
	const ha = treeHash(a);
	const hb = treeHash(b);
	assert ha.ok && hb.ok;
	if (ha.ok && hb.ok) assert ha.value == hb.value;
	writeFile(join(b, "one.txt"), "x");
	const changed = treeHash(b);
	assert changed.ok;
	if (ha.ok && changed.ok) assert ha.value != changed.value;
}
