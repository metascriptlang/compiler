// An emcc build writes name.js and name.wasm: both records that judge a build current name every output.
import { writeFile, removeAll, ensureDir, remove } from "std/fs";
import { cwd } from "std/process";
import { writeLinkCache, isLinkCached, writeProjectCache, projectRecordCurrent } from "../../compiler/cache";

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

function linkCurrent(dir: string): boolean {
	return isLinkCached([], [], "-flags", `${dir}/loop.js`, 0, "cc");
}

function projectCurrent(dir: string): boolean {
	return projectRecordCurrent(`${dir}/loop.js`, 0, "cc", 0, "-flags");
}

function recorded(dir: string): void {
	writeLinkCache([], [], "-flags", `${dir}/loop.js`, 0, "cc");
	writeProjectCache([`${dir}/dep.ms`], `${dir}/loop.js`, 0, "cc", 0, "-flags");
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
