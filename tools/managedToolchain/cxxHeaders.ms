import { ensureDir, isDir, isFile, join, readDirNames } from "std/fs";
import { copyBundleTree } from "./bundleAssembly";
import { copyEngineFile, engineIo } from "./engineFiles";

// Not the bundle's own include/: clang searches that for every target, and a C++ build for macOS then
// stopped at a __config_site of another target.
export const SHARED_CXX_HEADERS = "runtime/include/c++/v1";
export const CXX_SITE_CONFIG = "__config_site";
// libc++ writes one module map a configuration, naming headers beside it; with the headers shared it would name
// another directory's, so a build reads them as text.
const PER_CONFIGURATION: string[] = [CXX_SITE_CONFIG, "module.modulemap"];

export function installSharedCxxHeaders(installed: string, stage: string): Result<void, string> {
	const names = readDirNames(installed);
	if (!names.ok) { return Result.err(names.error.message); }
	if (!names.value.includes(CXX_SITE_CONFIG) && !isFile(join(installed, "__config"))) {
		return Result.err(installed + " holds no libc++ headers");
	}
	const shared = join(stage, SHARED_CXX_HEADERS);
	try engineIo(ensureDir(shared));
	for (const name of names.value) {
		if (PER_CONFIGURATION.includes(name)) { continue; }
		if (isDir(join(installed, name))) {
			try engineIo(ensureDir(join(shared, name)));
			try copyBundleTree(installed, shared, name, []);
			continue;
		}
		try copyEngineFile(join(installed, name), join(shared, name));
	}
	return Result.ok(null);
}

export function installCxxSiteConfig(installed: string, target: string): Result<void, string> {
	const site = join(installed, CXX_SITE_CONFIG);
	if (!isFile(site)) { return Result.err(installed + " holds no " + CXX_SITE_CONFIG); }
	return copyEngineFile(site, join(target, CXX_SITE_CONFIG));
}
