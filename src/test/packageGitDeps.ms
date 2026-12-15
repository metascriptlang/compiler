// git: dependency boundary test: msc add, msc install and an import of a dependency served by a local
// git repository, and the refusal of two roots for one dependency name, with the compiler under test run as a
// child whose HOME is a temp dir.
// Run: msc run --target=raiser src/test/packageGitDeps.ms <msc>
import { argv, cwd, env, execFileCapture, exit, platform } from "std/process";
import { ensureDir, exists, readFile, removeAll, rename, writeFile } from "std/fs";
import { urlDirsOn } from "../compiler/package/cache";

interface CaseResult {
	name: string;
	expected: string;
	actual: string;
}

const params = argv.slice(1).filter((a: string): boolean => !a.startsWith("--"));
const compiler = params.length > 0 && (params[0].startsWith("/") || params[0].charAt(1) == ":") ? params[0] : `${cwd()}/${params.length > 0 ? params[0] : "msc"}`;

// Git for Windows reads a /tmp path in its own tree, not the one the compiler means, so Windows names the drive.
const tmpRoot = platform == "windows" ? `${cwd().slice(0, 2)}/tmp` : "/tmp";

function fileUrl(path: string): string {
	return `file://${path.startsWith("/") ? "" : "/"}${path}`;
}

function urlDirs(url: string): string {
	return urlDirsOn(platform, url);
}

function makeRoot(): string {
	let n = performance.now() as int64;
	while (exists(`${tmpRoot}/msc-package-git-${n}`)) n = n + 1;
	const dir = `${tmpRoot}/msc-package-git-${n}`;
	ensureDir(dir);
	return dir;
}

const root = makeRoot();
const noGitConfig = `${root}/gitconfig`;
put(noGitConfig, "");
env.set("GIT_CONFIG_NOSYSTEM", "1");
env.set("GIT_CONFIG_GLOBAL", noGitConfig);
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
	const saved = ["HOME", "USERPROFILE", "PATH"].map((name: string): string => env.get(name));
	env.set("HOME", home);
	env.set("USERPROFILE", home);
	if (path != "") env.set("PATH", path);
	const r = execFileCapture(compiler, args, dir);
	env.set("HOME", saved[0]);
	env.set("USERPROFILE", saved[1]);
	env.set("PATH", saved[2]);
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
const url = fileUrl(repo);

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
record("add fetched the tree into the cache without its history", "true|false", `${exists(`${homeA}/.metascript/cache/extracted/${urlDirs(url)}@${commit}/index.ms`)}|${exists(`${homeA}/.metascript/cache/extracted/${urlDirs(url)}@${commit}/.git`)}`);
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
const appScheme = project("appScheme");
const scheme = msc(homeB, appScheme, ["add", "greeter@git:https://github.com/acme/greeter@v1"]);
record("a git source naming https:// is refused with the short form and changes nothing", "false|true|true|false", `${scheme.ok}|${scheme.text.includes("greeter@git:https://github.com/acme/greeter@v1") && scheme.text.includes("git:github.com/owner/repo@ref")}|${!scheme.text.includes("fetching")}|${exists(`${appScheme}/msc.lock`)}`);

rename(repo, `${repo}.away`);
const cached = msc(homeA, appTag, ["install"]);
record("install of a cached entry with the right hash does not fetch", "true|false", `${cached.ok}|${cached.text.includes("fetching")}`);
const homeC = `${root}/homeC`;
ensureDir(homeC);
const unreachable = msc(homeC, appTag, ["install"]);
record("install of a missing entry fetches and fails when the remote is gone", "false|true", `${unreachable.ok}|${unreachable.text.includes("greeter@git:")}`);
rename(`${repo}.away`, repo);
const fetched = msc(homeC, appTag, ["install"]);
record("install fetches a missing entry at its locked commit", "true|true", `${fetched.ok}|${exists(`${homeC}/.metascript/cache/extracted/${urlDirs(url)}@${commit}/index.ms`)}`);
const again = msc(homeC, appTag, ["install"]);
record("a second install fetches nothing", "true|false", `${again.ok}|${again.text.includes("fetching")}`);

const lockedHash = field(lockTag, "integrity");
put(`${homeC}/.metascript/cache/extracted/${urlDirs(url)}@${commit}/index.ms`, "export function greeting(): string { return \"tampered\"; }\n");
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
record("a refused fetch leaves nothing in the cache", "false", exists(`${homeD}/.metascript/cache/extracted/${urlDirs(url)}@${commit}`).toString());

const homeE = `${root}/homeE`;
ensureDir(homeE);
const noGit = msc(homeE, appTag, ["install"], "/nonexistent");
record("a missing git is refused naming git", "false|true", `${noGit.ok}|${noGit.text.includes("git is required")}`);

function makeRepo(name: string, deps: string, body: string): string {
	const dir = `${root}/w-${name}`;
	ensureDir(dir);
	put(`${dir}/index.ms`, body);
	put(`${dir}/build.ms`, `const config = { package: { name: "${name}", version: "1.0.0" }, deps: { ${deps} } };\nexport default config;\n`);
	git(dir, ["init", "-q"]);
	git(dir, ["add", "."]);
	git(dir, ["commit", "-q", "-m", "first"]);
	git(dir, ["tag", "v1"]);
	git(root, ["clone", "-q", "--bare", dir, `${root}/${name}.git`]);
	return fileUrl(`${root}/${name}.git`);
}

function secondCommit(name: string): string {
	const dir = `${root}/w-${name}`;
	put(`${dir}/index.ms`, "export function d(): string { return \"d two\"; }\n");
	git(dir, ["commit", "-q", "-a", "-m", "second"]);
	git(dir, ["tag", "v2"]);
	git(dir, ["push", "-q", `${root}/${name}.git`, "v2"]);
	return git(dir, ["rev-parse", "HEAD"]);
}

function entryCount(lock: string): number {
	return lock.split("\"source\": \"git\"").length - 1;
}

function appWith(name: string, main: string): string {
	const dir = project(name);
	put(`${dir}/main.ms`, main);
	return dir;
}

const urlD = makeRepo("d", "", "export function d(): string { return \"d one\"; }\n");
const commitD1 = git(`${root}/w-d`, ["rev-parse", "HEAD"]);
const urlC = makeRepo("c", `"d": "git:${urlD}@v1"`, "import { d } from \"d/index\";\nexport function c(): string { return \"c+\" + d(); }\n");
const urlB = makeRepo("b", `"c": "git:${urlC}@v1"`, "import { c } from \"c/index\";\nexport function b(): string { return \"b+\" + c(); }\n");
const chainMain = "import { b } from \"b/index\";\nconsole.log(b());\n";

const homeF = `${root}/homeF`;
ensureDir(homeF);
const chain = appWith("chain", chainMain);
const chainAdd = msc(homeF, chain, ["add", `b@git:${urlB}@v1`]);
const chainLock = lockOf(chain);
const chainBuild = readFile(`${chain}/build.ms`);
record("add of a package that needs a package that needs a package locks all three", "true|3", `${chainAdd.ok}|${entryCount(chainLock)}`);
record("only the package that was added is named in build.ms", "true|false", `${chainBuild.ok && chainBuild.value.includes('"b": "git:')}|${chainBuild.ok && chainBuild.value.includes('"c": ')}`);
record("the lock pins each transitive package at the commit its ref names", "true|true", `${chainLock.includes(`"d@git:${urlD}@v1": {`)}|${chainLock.includes(`"commit": "${commitD1}"`)}`);
record("a program imports through the chain", "b+c+d one", msc(homeF, chain, ["run", "--target=raiser", "main.ms"]).text.split("\n").pop());
const homeG = `${root}/homeG`;
ensureDir(homeG);
const chainInstall = msc(homeG, chain, ["install"]);
record("install in a fresh home fetches all three and passes", "true|2|true", `${chainInstall.ok}|${chainInstall.text.split("fetching ").length - 1 - 1}|${chainInstall.text.includes("all 3 dependencies OK")}`);
record("the program runs from the fresh home", "b+c+d one", msc(homeG, chain, ["run", "--target=raiser", "main.ms"]).text.split("\n").pop());

const urlB2 = makeRepo("b2", `"d": "git:${urlD}@v1"`, "import { d } from \"d/index\";\nexport function b2(): string { return \"b2+\" + d(); }\n");
const urlC2 = makeRepo("c2", `"d": "git:${urlD}@${commitD1}"`, "import { d } from \"d/index\";\nexport function c2(): string { return \"c2+\" + d(); }\n");
const homeH = `${root}/homeH`;
ensureDir(homeH);
const diamond = appWith("diamond", "import { b2 } from \"b2/index\";\nimport { c2 } from \"c2/index\";\nconsole.log(b2() + \" \" + c2());\n");
msc(homeH, diamond, ["add", `b2@git:${urlB2}@v1`]);
const diamondAdd = msc(homeH, diamond, ["add", `c2@git:${urlC2}@v1`]);
const diamondLock = lockOf(diamond);
record("a package two others need at one commit is locked once and not fetched again (only c2 is), a tag and a sha alike", "true|3|1", `${diamondAdd.ok}|${entryCount(diamondLock)}|${diamondAdd.text.split("fetching ").length - 1}`);
const homeI = `${root}/homeI`;
ensureDir(homeI);
const diamondInstall = msc(homeI, diamond, ["install"]);
record("install fetches the shared package once", "true|3", `${diamondInstall.ok}|${diamondInstall.text.split("fetching ").length - 1}`);
record("both dependents run against the one copy", "b2+d one c2+d one", msc(homeI, diamond, ["run", "--target=raiser", "main.ms"]).text.split("\n").pop());

const commitD2 = secondCommit("d");
const urlE = makeRepo("e", `"d": "git:${urlD}@v2"`, "import { d } from \"d/index\";\nexport function e(): string { return \"e+\" + d(); }\n");
const homeJ = `${root}/homeJ`;
ensureDir(homeJ);
const two = appWith("two", "console.log(\"x\");\n");
msc(homeJ, two, ["add", `b2@git:${urlB2}@v1`]);
const twoLockBefore = lockOf(two);
const twoBuildBefore = readFile(`${two}/build.ms`);
const twoAdd = msc(homeJ, two, ["add", `e@git:${urlE}@v1`]);
const twoBuildAfter = readFile(`${two}/build.ms`);
record("two commits of one name are refused naming the package, both commits and their dependents", "false|true|true|true|true", `${twoAdd.ok}|${twoAdd.text.includes("d has two versions in the graph")}|${twoAdd.text.includes(`@${commitD1} wanted by b2`)}|${twoAdd.text.includes(`@v2 wanted by e`)}|${twoAdd.text.includes("one version of d")}`);
record("a refused add leaves build.ms and msc.lock as they were", "true|true", `${lockOf(two) == twoLockBefore}|${twoBuildAfter.ok && twoBuildBefore.ok && twoBuildAfter.value == twoBuildBefore.value}`);
const rootTwo = appWith("rootTwo", "console.log(\"x\");\n");
msc(homeJ, rootTwo, ["add", `d@git:${urlD}@v2`]);
const rootTwoAdd = msc(homeJ, rootTwo, ["add", `b2@git:${urlB2}@v1`]);
record("the project's own dependency counts as a dependent", "false|true|true", `${rootTwoAdd.ok}|${rootTwoAdd.text.includes("d has two versions in the graph")}|${rootTwoAdd.text.includes("wanted by the project")}`);
record("a refused root conflict names the commit it kept", "true", rootTwoAdd.text.includes(`@${commitD2}`).toString());

const lockedTwo = appWith("lockedTwo", "console.log(\"x\");\n");
msc(homeJ, lockedTwo, ["add", `b2@git:${urlB2}@v1`]);
const lockedTwoAdd = msc(homeJ, lockedTwo, ["add", `d@git:${urlD}@v2`]);
record("add of a package at a version a locked dependent does not name is refused", "false|true|true", `${lockedTwoAdd.ok}|${lockedTwoAdd.text.includes("d has two versions in the graph")}|${lockedTwoAdd.text.includes("wanted by b2")}`);

function entryText(lock: string, key: string): string {
	const at = lock.indexOf(`"${key}": {`);
	return lock.slice(at, lock.indexOf("\n    }", at) + 6);
}
const dKey = `d@git:${urlD}@v1`;
const dV2Key = `d@git:${urlD}@v2`;
const mixed = lockOf(two).replace(entryText(lockOf(two), dKey), entryText(lockOf(rootTwo), dV2Key));
put(`${two}/msc.lock`, mixed);
const mixedInstall = msc(homeJ, two, ["install"]);
record("install refuses a lock whose pin is not the version a dependent names", "false|true|true|true", `${mixedInstall.ok}|${mixedInstall.text.includes("d has two versions in the graph")}|${mixedInstall.text.includes(`@${commitD2} wanted by the lock`)}|${mixedInstall.text.includes("@v1 wanted by b2")}`);

const cycleX = fileUrl(`${root}/x.git`);
const cycleY = fileUrl(`${root}/y.git`);
makeRepo("x", `"y": "git:${cycleY}@v1"`, "export const x = 1;\n");
makeRepo("y", `"x": "git:${cycleX}@v1"`, "export const y = 1;\n");
const cycle = appWith("cycle", "console.log(\"x\");\n");
const cycleAdd = msc(homeJ, cycle, ["add", `x@git:${cycleX}@v1`]);
record("a dependency cycle is refused naming it", "false|true", `${cycleAdd.ok}|${cycleAdd.text.includes("dependency cycle: x -> y -> x")}`);

const cCommit = field(chainLock.slice(Math.max(chainLock.indexOf('"c@git'), 0)), "commit");
const cTree = `${homeG}/.metascript/cache/extracted/${urlDirs(urlC)}@${cCommit}`;
if (cCommit != "" && exists(cTree)) put(`${cTree}/index.ms`, "export function c(): string { return \"tampered\"; }\n");
const tamperedChain = msc(homeG, chain, ["install"]);
record("a tampered transitive package fails install naming it", "false|true|true", `${tamperedChain.ok}|${tamperedChain.text.includes("c@git:")}|${tamperedChain.text.includes("hash mismatch")}`);

const WINGS_USE = "import { WHICH } from \"wings/index\";\nexport function which(): string { return WHICH; }\n";
for (const which of ["A", "B"]) {
	ensureDir(`${root}/wings${which}`);
	put(`${root}/wings${which}/index.ms`, `export const WHICH = "${which}";\n`);
}
const urlWings = makeRepo("wingsG", "", "export const WHICH = \"G\";\n");
const lib = `${root}/lib`;
ensureDir(lib);
put(`${lib}/build.ms`, "const config = { deps: { wings: \"file:../wingsA\" } };\nexport default config;\n");
put(`${lib}/runtime.ms`, WINGS_USE);
const ROOTS_MAIN = "import { WHICH } from \"wings/index\";\nimport { which } from \"lib/runtime\";\nconsole.log(`${which()} ${WHICH}`);\n";

function rootsApp(name: string, deps: string): string {
	const dir = appWith(name, ROOTS_MAIN);
	put(`${dir}/build.ms`, `const config = { deps: { ${deps} } };\nexport default config;\n`);
	return dir;
}

function namesBothRoots(ran: Ran, projectSpec: string, projectRoot: string): string {
	return `${ran.ok}|${ran.text.includes("wings has two roots in the graph")}|${ran.text.includes("file:../wingsA (") && ran.text.includes("/wingsA) wanted by lib")}|${ran.text.includes(projectSpec) && ran.text.includes(`${projectRoot} wanted by the project`)}`;
}

const homeK = `${root}/homeK`;
ensureDir(homeK);
const projectFirst = msc(homeK, rootsApp("rootsProjectFirst", "wings: \"file:../wingsB\", lib: \"file:../lib\""), ["run", "--target=raiser", "main.ms"]);
record("a library's file: root and the project's other file: root of one name are refused naming both and who declared each", "false|true|true|true", namesBothRoots(projectFirst, "file:../wingsB (", "/wingsB)"));
const libraryFirst = msc(homeK, rootsApp("rootsLibraryFirst", "lib: \"file:../lib\", wings: \"file:../wingsB\""), ["run", "--target=raiser", "main.ms"]);
record("the same two roots declared in the other key order are refused the same way", "false|true|true|true", namesBothRoots(libraryFirst, "file:../wingsB (", "/wingsB)"));
const pinned = rootsApp("rootsPinned", "lib: \"file:../lib\"");
const pinAdd = msc(homeK, pinned, ["add", `wings@git:${urlWings}@v1`]);
const pinCommit = field(lockOf(pinned), "commit");
const pinRun = msc(homeK, pinned, ["run", "--target=raiser", "main.ms"]);
record("a library's file: root does not override the project's locked git pin of one name", "true|false|true|true|true", `${pinAdd.ok}|${namesBothRoots(pinRun, `git:${urlWings}@${pinCommit}`, `git:${urlWings}@${pinCommit}`)}`);
record("one root a library and the project both declare builds", "A A", msc(homeK, rootsApp("rootsShared", "wings: \"file:../wingsA\", lib: \"file:../lib\""), ["run", "--target=raiser", "main.ms"]).text.split("\n").pop());
record("one root spelled by an absolute path and by a relative one builds", "A A", msc(homeK, rootsApp("rootsSpelled", `lib: "file:../lib", wings: "file:${root}/wingsA/"`), ["run", "--target=raiser", "main.ms"]).text.split("\n").pop());
const switched = rootsApp("rootsSwitched", "");
msc(homeK, switched, ["add", `wings@git:${urlWings}@v1`]);
msc(homeK, switched, ["add", "wings@file:../wingsB"]);
put(`${switched}/main.ms`, "import { WHICH } from \"wings/index\";\nconsole.log(WHICH);\n");
record("a lock entry left after the project names the name by file: yields to that root", "B", msc(homeK, switched, ["run", "--target=raiser", "main.ms"]).text.split("\n").pop());

let failures = 0;
console.log(`root ${root}`);
for (const [label, text] of [["two roots", projectFirst.text], ["pinned root", pinRun.text], ["chain add", chainAdd.text], ["two versions", twoAdd.text], ["cycle", cycleAdd.text], ["lock mismatch install", mixedInstall.text], ["tampered install", tamperedChain.text]]) {
	console.log(`note  ${label}: ${text.split("\n").filter((l: string): boolean => !l.includes("fetching")).join(" | ")}`);
}
for (const r of results) {
	const pass = r.expected == r.actual;
	if (!pass) failures = failures + 1;
	console.log(`${pass ? "pass" : "FAIL"}  ${r.name}  expected=${r.expected} actual=${r.actual}`);
}
if (failures == 0) removeAll(root);
exit(failures == 0 ? 0 : 1);
