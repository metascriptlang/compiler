// Global Imports — auto-imported system modules available in every user module.
//
// User code runs in a child Module scope, so prelude names can be shadowed.
// See docs/LANG-PRELUDE.md for full design.
//
// checkProgram() reads globalImports from disk, parses + checks in Global scope.
// Later: concat with globalImports from build.ms (user-configurable).

import { Symbol } from "../ast/node";


// Default global imports. Returns array (module-level const string[] hits DRC bug).
export function defaultGlobalImports(): string[] {
	return ["std/core/system", "std/core/array", "std/core/string", "std/core/bigint", "std/core/json", "std/core/value", "std/core/typed", "std/core/buffer", "std/core/promise", "std/core/struct", "std/core/fetch", "std/core/date", "std/core/performance", "std/core/websocket", "std/core/math", "std/core/number", "std/core/boolean", "std/core/object", "std/core/proxy"];
}

export enum ModulePassState { Unbound, Bound, Broken }

export interface ModulePass {
	entry: string;
	macro: string;
	modulePath: string;
	state: ModulePassState;
	sym: Symbol | null;
}

export interface ProjectConfig {
	globalImports: string[];
	globalImportOrigins: string[];
	modulePasses: ModulePass[];
	exempt: HashSet<string>;
	stdPath: string;
}

export function newProjectConfig(): ProjectConfig {
	return { globalImports: [], globalImportOrigins: [], modulePasses: [], exempt: new HashSet<string>(), stdPath: "" };
}

export function addGlobalImport(config: ProjectConfig, entry: string, origin: string): void {
	config.globalImports.push(entry);
	config.globalImportOrigins.push(origin);
}

export function hasModulePass(config: ProjectConfig, entry: string, macro: string): boolean {
	for (const pass of config.modulePasses) if (pass.entry == entry && pass.macro == macro) return true;
	return false;
}

export function addModulePass(config: ProjectConfig, entry: string, macro: string): void {
	config.modulePasses.push({ entry, macro, modulePath: "", state: ModulePassState.Unbound, sym: null });
}

export function unboundProjectConfig(config: ProjectConfig): ProjectConfig {
	const out = newProjectConfig();
	for (let i = 0; i < config.globalImports.length; i += 1) addGlobalImport(out, config.globalImports[i], config.globalImportOrigins[i]);
	for (const pass of config.modulePasses) addModulePass(out, pass.entry, pass.macro);
	return out;
}

let _project: ProjectConfig = newProjectConfig();

export function installedProjectConfig(): ProjectConfig {
	return _project;
}

export function installProjectConfig(config: ProjectConfig): void {
	_project = config;
}

export function setExtraGlobalImports(paths: string[], buildFile: string = ""): void {
	_project.globalImports = [];
	_project.globalImportOrigins = [];
	for (const path of paths) addGlobalImport(_project, path, buildFile);
}

export function extraGlobalImports(): string[] {
	return _project.globalImports;
}

export function extraGlobalImportOrigin(entry: string): string {
	const at = _project.globalImports.indexOf(entry);
	return at >= 0 ? _project.globalImportOrigins[at] : "";
}

export function setModulePasses(entries: string[], macros: string[]): void {
	_project.modulePasses = [];
	for (let i = 0; i < entries.length; i += 1) addModulePass(_project, entries[i], macros[i]);
	_project.exempt = new HashSet<string>();
	_project.stdPath = "";
}

export function modulePasses(): ModulePass[] {
	return _project.modulePasses;
}

export function modulePassIdentity(): string {
	let out = "";
	for (const pass of _project.modulePasses) out = out + ` modulePass=${pass.entry}#${pass.macro}`;
	return out;
}

export function setModulePassExempt(paths: HashSet<string>, stdPath: string): void {
	_project.exempt = paths;
	_project.stdPath = stdPath;
}

export function modulePassExempt(path: string): boolean {
	if (_project.exempt.has(path)) return true;
	return _project.stdPath != "" && path.startsWith(_project.stdPath);
}

export function isGlobalImport(path: string): boolean {
	for (const entry of defaultGlobalImports()) {
		if (path == entry) return true;
	}
	return false;
}

export function hasExtraGlobalImports(): boolean {
	return _project.globalImports.length > 0;
}

// ===== Tests =====
test "setExtraGlobalImports keeps build.ms entries apart from the std defaults" {
	const base = defaultGlobalImports().length;
	setExtraGlobalImports(["/abs/neon/src/converters"]);
	assert hasExtraGlobalImports();
	assert extraGlobalImports().length == 1;
	assert extraGlobalImports()[0] == "/abs/neon/src/converters";
	assert defaultGlobalImports().length == base;
	setExtraGlobalImports([]);
	assert !hasExtraGlobalImports();
}

test "setExtraGlobalImports replaces previous extras" {
	setExtraGlobalImports(["/a"]);
	setExtraGlobalImports(["/b"]);
	assert extraGlobalImports().length == 1;
	assert extraGlobalImports()[0] == "/b";
	setExtraGlobalImports([]);
}

test "isGlobalImport is the std prelude only; an extra takes the ordinary import path" {
	setExtraGlobalImports(["/abs/neon/converters"]);
	assert !isGlobalImport("/abs/neon/converters");
	setExtraGlobalImports([]);
}

test "globalImports has system, string, array, bigint, json, value, typed, buffer, promise, struct, fetch, date, performance, websocket, math, number, boolean, object, proxy" {
	const imports = defaultGlobalImports();
	assert imports.length == 19;
	assert imports[0] == "std/core/system";
	assert imports[1] == "std/core/array";
	assert imports[2] == "std/core/string";
	assert imports[3] == "std/core/bigint";
	assert imports[4] == "std/core/json";
	assert imports[5] == "std/core/value";
	assert imports[6] == "std/core/typed";
	assert imports[7] == "std/core/buffer";
	assert imports[8] == "std/core/promise";
	assert imports[9] == "std/core/struct";
	assert imports[10] == "std/core/fetch";
	assert imports[11] == "std/core/date";
	assert imports[12] == "std/core/performance";
	assert imports[13] == "std/core/websocket";
	assert imports[14] == "std/core/math";
	assert imports[15] == "std/core/number";
	assert imports[16] == "std/core/boolean";
	assert imports[17] == "std/core/object";
	assert imports[18] == "std/core/proxy";
}

test "module passes enter the build identity, and none leave it empty" {
	setModulePasses([], []);
	assert modulePassIdentity() == "";
	setModulePasses(["/p/src/refresh"], ["refreshModule"]);
	assert modulePassIdentity() == " modulePass=/p/src/refresh#refreshModule";
	setModulePasses(["/p/src/refresh"], ["other"]);
	assert modulePassIdentity() != " modulePass=/p/src/refresh#refreshModule";
	setModulePasses([], []);
}

test "a module pass skips std and the globalImports closure, and nothing else" {
	setModulePasses(["/p/src/refresh"], ["refreshModule"]);
	const closure = new HashSet<string>();
	closure.add("/p/src/refresh.ms");
	closure.add("/p/src/render.ms");
	setModulePassExempt(closure, "/std/");
	assert modulePassExempt("/p/src/render.ms");
	assert modulePassExempt("/std/core/array.ms");
	assert !modulePassExempt("/p/src/app.ms");
	setModulePasses([], []);
	assert !modulePassExempt("/p/src/render.ms");
}

test "isGlobalImport matches" {
	assert isGlobalImport("std/core/system");
	assert isGlobalImport("std/core/string");
	assert isGlobalImport("std/core/array");
	assert isGlobalImport("std/core/struct");
}

test "isGlobalImport rejects non-global" {
	assert !isGlobalImport("std/testing");
	assert !isGlobalImport("./foo");
}

