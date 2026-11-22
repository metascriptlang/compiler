// git: dependency boundary test: msc add, msc install and an import of a dependency served by a local
// git repository, with the compiler under test run as a child whose HOME is a temp dir.
// Run: msc run --target=raiser src/test/packageGitDeps.ms <msc>
import { argv, cwd, execFileCapture, exit, platform } from "std/process";
import { ensureDir, exists, readFile, removeAll, rename, writeFile } from "std/fs";

if (platform == "windows") {
	console.log("package-git-deps: skipped on windows (env HOME= child)");
	exit(0);
}

interface CaseResult {
	name: string;
	expected: string;
	actual: string;
}

const params = argv.slice(1).filter((a: string): boolean => !a.startsWith("--"));
const compiler = params.length > 0 && params[0].startsWith("/") ? params[0] : `${cwd()}/${params.length > 0 ? params[0] : "msc"}`;

function makeRoot(): string {
	let n = performance.now() as int64;
	while (exists(`/tmp/msc-package-git-${n}`)) n = n + 1;
	const dir = `/tmp/msc-package-git-${n}`;
	ensureDir(dir);
	return dir;
}

const root = makeRoot();
const results: CaseResult[] = [];

function record(name: string, expected: string, actual: string): void {
	results.push({ name, expected, actual });
}

function put(path: string, content: string): void {
	if (writeFile(path, content).ok) return;
	console.log(`package-git-deps: cannot write ${path}`);
	exit(1);
}

function git(dir: string, args: string[]): string {
	const r = execFileCapture("git", ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", "-c", "tag.gpgsign=false"].concat(args), dir);
	if (r.ok) return r.value.trim();
	console.log(`package-git-deps: git ${args.join(" ")} failed: ${r.error.output} ${r.error.errorOutput}`);
	exit(1);
}

interface Ran {
	ok: boolean;
	text: string;
}

function msc(home: string, dir: string, args: string[], path: string = ""): Ran {
	const pre = [`HOME=${home}`].concat(path == "" ? [] : [`PATH=${path}`]);
	const r = execFileCapture("/usr/bin/env", pre.concat([compiler]).concat(args), dir);
	if (r.ok) return { ok: true, text: r.value.trim() };
	return { ok: false, text: (r.error.output + r.error.errorOutput).trim() };
}

function lockOf(project: string): string {
	const r = readFile(`${project}/msc.lock`);
	return r.ok ? r.value : "";
}

function field(lock: string, name: string): string {
	const marker = `"${name}": "`;
	const at = lock.indexOf(marker);
	if (at < 0) return "";
	const from = at + marker.length;
	return lock.slice(from, lock.indexOf("\"", from));
}

const BUILD = "const config = { package: { name: \"app\", version: \"1.0.0\" }, deps: {  }, devDeps: {  } };\nexport default config;\n";
const MAIN = "import { greeting } from \"greeter/index\";\nconsole.log(greeting());\n";

const work = `${root}/work`;
const repo = `${root}/repo.git`;
ensureDir(work);
put(`${work}/index.ms`, "export function greeting(): string { return \"hi from git\"; }\n");
put(`${work}/build.ms`, "const config = { package: { name: \"greeter\", version: \"1.0.0\" } };\nexport default config;\n");
git(work, ["init", "-q"]);
git(work, ["add", "."]);
git(work, ["commit", "-q", "-m", "first"]);
git(work, ["tag", "-a", "-m", "annotated", "v1.0.0"]);
git(work, ["tag", "light"]);
const commit = git(work, ["rev-parse", "HEAD"]);
git(root, ["clone", "-q", "--bare", work, repo]);
const url = `file://${repo}`;

function project(name: string): string {
	const dir = `${root}/${name}`;
	ensureDir(dir);
	put(`${dir}/build.ms`, BUILD);
	put(`${dir}/main.ms`, MAIN);
	return dir;
}

const homeA = `${root}/homeA`;
ensureDir(homeA);
const appTag = project("appTag");
const addTag = msc(homeA, appTag, ["add", `greeter@git:${url}@v1.0.0`]);
const lockTag = lockOf(appTag);
record("add by an annotated tag locks the commit the tag points at", commit, field(lockTag, "commit"));
record("add locks a tree hash", "sha256-", field(lockTag, "integrity").slice(0, 7));
const tagBuild = readFile(`${appTag}/build.ms`);
const tagBuildText = tagBuild.ok ? tagBuild.value : "";
record("add names the dependency in build.ms", "true", tagBuildText.includes(`"greeter": "git:${url}@v1.0.0"`).toString());
record("add fetched the tree into the cache without its history", "true|false", `${exists(`${homeA}/.metascript/cache/extracted/${url}@${commit}/index.ms`)}|${exists(`${homeA}/.metascript/cache/extracted/${url}@${commit}/.git`)}`);
record("a program imports the dependency by name", "hi from git", msc(homeA, appTag, ["run", "--target=raiser", "main.ms"]).text.split("\n").pop());

const homeB = `${root}/homeB`;
ensureDir(homeB);
const appSha = project("appSha");
msc(homeB, appSha, ["add", `greeter@git:${url}@${commit}`]);
const appLight = project("appLight");
msc(homeB, appLight, ["add", `greeter@git:${url}@light`]);
record("a tag and a sha lock to the same commit and the same hash", `${commit} ${field(lockTag, "integrity")}`, `${field(lockOf(appSha), "commit")} ${field(lockOf(appSha), "integrity")}`);
record("a lightweight tag locks the same commit and hash", `${commit} ${field(lockTag, "integrity")}`, `${field(lockOf(appLight), "commit")} ${field(lockOf(appLight), "integrity")}`);

const missingRef = msc(homeB, project("appNoRef"), ["add", `greeter@git:${url}@nope`]);
record("an unknown ref is refused naming it", "false|true", `${missingRef.ok}|${missingRef.text.includes("ref not found: nope")}`);
const noRef = msc(homeB, project("appNoRef2"), ["add", `greeter@git:${url}`]);
record("a git source without a ref is refused", "false|true", `${noRef.ok}|${noRef.text.includes("needs an explicit ref")}`);

rename(repo, `${repo}.away`);
const cached = msc(homeA, appTag, ["install"]);
record("install of a cached entry with the right hash does not fetch", "true|false", `${cached.ok}|${cached.text.includes("fetching")}`);
const homeC = `${root}/homeC`;
ensureDir(homeC);
const unreachable = msc(homeC, appTag, ["install"]);
record("install of a missing entry fetches and fails when the remote is gone", "false|true", `${unreachable.ok}|${unreachable.text.includes("greeter@git:")}`);
rename(`${repo}.away`, repo);
const fetched = msc(homeC, appTag, ["install"]);
record("install fetches a missing entry at its locked commit", "true|true", `${fetched.ok}|${exists(`${homeC}/.metascript/cache/extracted/${url}@${commit}/index.ms`)}`);
const again = msc(homeC, appTag, ["install"]);
record("a second install fetches nothing", "true|false", `${again.ok}|${again.text.includes("fetching")}`);

const lockedHash = field(lockTag, "integrity");
put(`${homeC}/.metascript/cache/extracted/${url}@${commit}/index.ms`, "export function greeting(): string { return \"tampered\"; }\n");
const tampered = msc(homeC, appTag, ["install"]);
const computedHash = tampered.text.split("tree has '").pop().split("'")[0];
record("a tampered cache tree is refused naming the dep and both hashes", "false|true|true|true", `${tampered.ok}|${tampered.text.includes("greeter@git:")}|${tampered.text.includes(`declares '${lockedHash}'`)}|${computedHash.startsWith("sha256-") && computedHash != lockedHash}`);
record("a tampered cache tree is not imported silently by install", "false", tampered.text.includes("all 1 dependencies OK").toString());

const appBadLock = project("appBadLock");
put(`${appBadLock}/build.ms`, tagBuildText);
put(`${appBadLock}/msc.lock`, lockTag.replace(lockedHash, "sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="));
const homeD = `${root}/homeD`;
ensureDir(homeD);
const badLock = msc(homeD, appBadLock, ["install"]);
record("a tampered lock hash is refused naming both hashes", "false|true|true", `${badLock.ok}|${badLock.text.includes("declares 'sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA='")}|${badLock.text.includes(`tree has '${lockedHash}'`)}`);
record("a refused fetch leaves nothing in the cache", "false", exists(`${homeD}/.metascript/cache/extracted/${url}@${commit}`).toString());

const homeE = `${root}/homeE`;
ensureDir(homeE);
const noGit = msc(homeE, appTag, ["install"], "/nonexistent");
record("a missing git is refused naming git", "false|true", `${noGit.ok}|${noGit.text.includes("git is required")}`);

let failures = 0;
console.log(`root ${root}`);
for (const r of results) {
	const pass = r.expected == r.actual;
	if (!pass) failures = failures + 1;
	console.log(`${pass ? "pass" : "FAIL"}  ${r.name}  expected=${r.expected} actual=${r.actual}`);
}
if (failures == 0) removeAll(root);
exit(failures == 0 ? 0 : 1);
