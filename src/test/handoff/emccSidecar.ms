// An emcc build writes name.js and name.wasm: both records that judge a build current name every output.
import { writeFile, removeAll, ensureDir, remove } from "std/fs";
import { cwd } from "std/process";
import { emccSidecars, writeLinkCache, isLinkCached, writeProjectCache, projectRecordCurrent } from "../../compiler/cache";
import { BuildCacheState } from "../../compiler/options";

function put(path: string, text: string): void {
	if (!writeFile(path, text).ok) throw new Error(`cannot write ${path}`);
}

function fixture(tag: string): string {
	const dir = `${cwd()}/out/test/emccSidecar${tag}`;
	removeAll(dir);
	ensureDir(dir);
	put(`${dir}/loop.js`, "glue");
	put(`${dir}/loop.wasm`, "emcc module");
	put(`${dir}/dep.ms`, "dep");
	return dir;
}

function cacheOf(dir: string): BuildCacheState {
	const state = new BuildCacheState();
	state.cacheDir = dir;
	return state;
}

function linkCurrent(dir: string): boolean {
	return isLinkCached(cacheOf(dir), [], [], "-flags", `${dir}/loop.js`, 0, "cc");
}

function projectCurrent(dir: string): boolean {
	return projectRecordCurrent(cacheOf(dir), `${dir}/loop.js`, 0, "cc", 0, "-flags");
}

function recorded(dir: string): void {
	const sidecars = emccSidecars(`${dir}/loop.js`);
	writeLinkCache(cacheOf(dir), [], [], "-flags", `${dir}/loop.js`, 0, "cc", "", sidecars);
	writeProjectCache(cacheOf(dir), [`${dir}/dep.ms`], `${dir}/loop.js`, 0, "cc", 0, "-flags", sidecars);
}

test "an emcc output with both files untouched is current" {
	const dir = fixture("Fresh");
	recorded(dir);
	assert linkCurrent(dir);
	assert projectCurrent(dir);
	removeAll(dir);
}

test "an emcc output whose wasm sidecar was overwritten is not current" {
	const dir = fixture("Stale");
	recorded(dir);
	assert writeFile(`${dir}/loop.wasm`, "wasi module").ok;
	assert !linkCurrent(dir);
	assert !projectCurrent(dir);
	removeAll(dir);
}

test "an emcc output whose wasm sidecar is missing is not current" {
	const dir = fixture("Missing");
	recorded(dir);
	assert remove(`${dir}/loop.wasm`).ok;
	assert !linkCurrent(dir);
	assert !projectCurrent(dir);
	removeAll(dir);
}

test "a js output recorded without sidecars stays current with no wasm beside it" {
	const dir = fixture("JsOnly");
	assert remove(`${dir}/loop.wasm`).ok;
	writeLinkCache(cacheOf(dir), [], [], "-flags", `${dir}/loop.js`, 0, "cc");
	writeProjectCache(cacheOf(dir), [`${dir}/dep.ms`], `${dir}/loop.js`, 0, "cc", 0, "-flags");
	assert linkCurrent(dir);
	assert projectCurrent(dir);
	assert linkCurrent(dir);
	removeAll(dir);
}

test "an html output names its js and wasm siblings" {
	assert emccSidecars("a/page.html").join(",") == "a/page.js,a/page.wasm";
	assert emccSidecars("a/prog").length == 0;
}
