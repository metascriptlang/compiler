// Pipeline boundary test: unlike c/*.ms, this must span candidate compiler processes to observe persistent native caches.
import { argv, cwd, env, execFileCapture, exit, platform } from "std/process";
import {
	appendFile, changeStamp, chmod, copyFile, ensureDir, exists, readDir, readFile,
	realpath, remove, removeAll, writeFile,
} from "std/fs";
import { dirname } from "std/fs/path";

const windows = platform == "windows";

interface CaseResult {
	name: string;
	expected: string;
	actual: string;
}

interface Ran {
	code: number;
	stdout: string;
}

function scriptArgs(): string[] {
	return argv.slice(1).filter((a: string): boolean => !a.startsWith("--"));
}

function absolute(path: string): string {
	if (path.startsWith("/") || (path.length > 1 && path.charAt(1) == ":")) return path;
	return `${cwd()}/${path}`;
}

const params = scriptArgs();
const compiler = absolute(params.length > 0 ? params[0] : "msc");
const group = params.length > 1 ? params[1] : "all";
const cacheRootPathGroups = [
	"cache-roots-default", "cache-roots-manifest", "cache-roots-env", "cache-roots-empty-env",
	"cache-roots-cli-equals", "cache-roots-cli-separate",
];
const cacheRootSharingGroups = [
	"cache-roots-sharing-off", "cache-roots-sharing-on", "cache-roots-sharing-cli-off",
	"cache-roots-hard-disable",
];
const cacheRootGroups = [
	...cacheRootPathGroups, ...cacheRootSharingGroups, "cache-roots-refuse-args",
	"cache-roots-refuse-config", "cache-roots-refuse-hidden", "cache-local-preservation",
	"cache-roots-native-build", "cache-roots-native-test", "cache-symlink", "cache-shared-source",
];
if (!cacheRootGroups.includes(group) && group != "cache-preservation" &&
	group != "argv" && group != "compile-cache" && group != "link-cache" && group != "link-store" && group != "audit" && group != "run-cache" && group != "manual-cross-module-throw" && group != "comptime-cache" && group != "object-store" && group != "project-cache" && group != "directive-paths" && group != "spawn-drain" && group != "upcast-cast" && group != "byte-order" && group != "emcc-argv-fs" && group != "emcc-watch-process" && group != "emcc-jspi" && group != "module-names" && group != "wasi-platform" && group != "ios-process" && group != "flows" && group != "test-scope" && group != "test-dynamic-import" && group != "support-alias" && group != "reproducible-link" && group != "test-timing" && group != "test-report" && group != "windows-cross" && group != "all") {
	console.log("group must be argv, compile-cache, link-cache, link-store, run-cache, manual-cross-module-throw, audit, comptime-cache, object-store, project-cache, directive-paths, spawn-drain, upcast-cast, byte-order, emcc-argv-fs, emcc-watch-process, emcc-jspi, module-names, wasi-platform, ios-process, flows, test-scope, test-dynamic-import, support-alias, reproducible-link, test-timing, test-report, windows-cross, or all");
	console.log(`cache-preservation and ${cacheRootGroups.join(", ")} are also supported`);
	exit(2);
}

function makeRoot(): string {
	const base = windows ? "C:/tmp" : "/tmp";
	ensureDir(base);
	let n = performance.now() as int64;
	while (exists(`${base}/msc-native-boundary-${n}`)) n = n + 1;
	const dir = `${base}/msc-native-boundary-${n}`;
	ensureDir(dir);
	return dir;
}

const root = makeRoot();
const results: CaseResult[] = [];

function need(ok: boolean, what: string): void {
	if (ok) return;
	console.log(`boundary: setup step failed: ${what} (root ${root})`);
	exit(1);
}

function put(path: string, content: string): void {
	need(writeFile(path, content).ok, `write ${path}`);
}

function command(dir: string, label: string, exe: string, args: string[]): Ran {
	const r = execFileCapture(exe, args, dir);
	if (r.ok) {
		put(`${dir}/${label}.log`, r.value);
		return { code: 0, stdout: r.value };
	}
	put(`${dir}/${label}.log`, r.error.output + r.error.errorOutput + r.error.message);
	return { code: r.error.exitCode != 0 ? r.error.exitCode as number : -1, stdout: r.error.output };
}

function fixture(name: string, directives: string, native: string, header: string = "", nativeName: string = "native.c"): string {
	const dir = `${root}/${name}`;
	ensureDir(dir);
	put(`${dir}/build.ms`, "const config = {};\nexport default config;\n");
	put(`${dir}/api.h`, "int probeValue(void);\n");
	put(`${dir}/main.ms`, `@include("./api.h");\n${directives}\nextern function probeValue(): int32;\nconsole.log(probeValue());\n`);
	put(`${dir}/${nativeName}`, native);
	put(`${dir}/value.h`, header);
	return dir;
}

function includedFixture(name: string, header: string): string {
	const dir = `${root}/${name}`;
	ensureDir(dir);
	put(`${dir}/build.ms`, "const config = {};\nexport default config;\n");
	put(`${dir}/main.ms`, "@include(\"./value.h\");\nextern function probeValue(): int32;\nconsole.log(probeValue());\n");
	put(`${dir}/value.h`, header);
	return dir;
}

function waitForNextSecond(): void {
	const until = performance.now() + 2000;
	while (performance.now() < until) execFileCapture(compiler, ["--version"]);
}

function build(dir: string, label: string, output: string = "probe", flags: string[] = [], cc: string = "", exe: string = compiler): number {
	const args: string[] = ["build", "main.ms"];
	if (cc != "") {
		args.push(`--cc=${cc}`);
	} else if (!windows) {
		args.push("--cc=clang");
	}
	args.push(`--output=${output}`);
	for (const f of flags) args.push(f);
	return command(dir, label, exe, args).code;
}

function twinCompiler(): string {
	const stem = compiler.endsWith(".exe") ? compiler.slice(0, compiler.length - 4) : compiler;
	const twin = windows ? `${stem}Twin.exe` : `${stem}Twin`;
	need(copyFile(compiler, twin).ok, `copy ${compiler} to ${twin}`);
	need(appendFile(twin, "\n").ok, `append to ${twin}`);
	if (!windows) need(chmod(twin, 493).ok, `chmod ${twin}`);
	return twin;
}

function recompiledObjects(dir: string, label: string): string {
	const log = readFile(`${dir}/${label}.log`);
	if (!log.ok) return "no log";
	let n = 0;
	for (const line of log.value.split("\n")) {
		const compileLine = line.indexOf("  cc ", 0) >= 0 || line.indexOf("  @compile ", 0) >= 0;
		const reused = line.indexOf("cached", 0) >= 0 || line.indexOf("(stored)", 0) >= 0;
		if (compileLine && line.indexOf(" → ", 0) >= 0 && !reused) n = n + 1;
	}
	return `${n}`;
}

function value(dir: string, output: string = "probe"): string {
	const r = execFileCapture(`${dir}/${output}`, []);
	if (!r.ok) {
		need(false, `run ${dir}/${output}`);
		return "";
	}
	return r.value.trim();
}

function record(name: string, expected: string, actual: string): void {
	results.push({ name, expected, actual });
}

function recordTrue(name: string, actual: boolean): void {
	record(name, "true", actual ? "true" : "false");
}

function runCachePreservation(): void {
	const names = ["HOME", "USERPROFILE", "MSC_GLOBAL_CACHE_DIR", "MSC_NO_GLOBAL_CACHE"];
	const saved: string[] = [];
	for (const name of names) saved.push(env.get(name));
	try {
		for (const enabled of [true, false]) {
			const label = enabled ? "enabled" : "disabled";
			const dir = `${root}/cache-preservation-${label}`;
			const home = `${dir}/home`;
			const cache = `${home}/.metascript/cache`;
			need(ensureDir(dir).ok, "preservation cwd");
			put(`${dir}/build.ms`, "const config = {}; export default config;\n");
			for (const bucket of ["objects", "store", "headers", "outside"]) {
				need(ensureDir(`${cache}/${bucket}`).ok, "preservation bucket");
				const old = `${cache}/${bucket}/old.user-data`;
				put(old, "old foreign bytes");
				put(`${cache}/${bucket}/young.user-data`, "young foreign bytes");
				age(dir, old);
			}
			env.set("HOME", home);
			env.set("USERPROFILE", home);
			env.delete("MSC_GLOBAL_CACHE_DIR");
			if (enabled) env.delete("MSC_NO_GLOBAL_CACHE");
			else env.set("MSC_NO_GLOBAL_CACHE", "1");
			const ran = command(dir, "version", compiler, ["version"]);
			record(`version preserves user files with global cache ${label}`, "0", `${ran.code}`);
			for (const bucket of ["objects", "store", "headers", "outside"]) {
				for (const age of ["old", "young"]) {
					const body = try readFile(`${cache}/${bucket}/${age}.user-data`) catch "missing";
					record(`${label} ${bucket} ${age} foreign file`, `${age} foreign bytes`, body);
				}
			}
		}
	} finally {
		for (let i: int32 = 0; i < names.length; i += 1) {
			if (saved[i] == "") env.delete(names[i]);
			else env.set(names[i], saved[i]);
		}
	}
}

function withCacheRootFixture(name: string, run: (dir: string) => void): void {
	const names = [
		"HOME", "USERPROFILE", "MSC_CACHE_DIR", "MSC_GLOBAL_CACHE_DIR", "MSC_NO_GLOBAL_CACHE",
		"MSC_NO_PRELUDE_PACK", "MSC_NO_UPDATE_CHECK", "MSC_NATIVE_TOOLCHAIN",
	];
	const saved: string[] = [];
	for (const name of names) saved.push(env.get(name));
	const toolchain = windows ? bundleRoot() : env.get("MSC_NATIVE_TOOLCHAIN");
	const dir = `${root}/${name}`;
	need(ensureDir(`${dir}/home`).ok, "isolated cache HOME");
	try {
		for (const name of names) env.delete(name);
		if (toolchain != "") env.set("MSC_NATIVE_TOOLCHAIN", toolchain);
		env.set("HOME", `${dir}/home`);
		env.set("USERPROFILE", `${dir}/home`);
		env.set("MSC_NO_UPDATE_CHECK", "1");
		run(dir);
	} finally {
		for (let i: int32 = 0; i < names.length; i += 1) {
			if (saved[i] == "") env.delete(names[i]);
			else env.set(names[i], saved[i]);
		}
	}
}

function cacheRootProject(dir: string, config: string): string {
	const project = `${dir}/project`;
	need(ensureDir(`${project}/app`).ok, "cache root project");
	need(ensureDir(`${dir}/caller`).ok, "cache root caller");
	put(`${project}/build.ms`, config);
	put(`${project}/app/main.ms`, "console.log(73);\n");
	waitForNextSecond();
	return project;
}

function age(dir: string, path: string): void {
	const aged = windows
		? command(dir, "age", "powershell", [
			"-NoProfile", "-NonInteractive", "-Command",
			`(Get-Item -LiteralPath '${path}').LastWriteTimeUtc = [DateTime]::UtcNow.AddDays(-90)`,
		])
		: command(dir, "age", "touch", ["-t", "200001010000", path]);
	if (aged.code != 0) throw new Error(`cannot age ${path}`);
}

function cacheRootConfig(sharing: boolean = true): string {
	return "const config = { build: { cacheDir: './manifest/../manifest-local', " +
		"globalCacheDir: './manifest/../manifest-shared', " +
		`globalCache: ${sharing} } }; export default config;\n`;
}

function emitCacheRoot(dir: string, flags: string[] = []): Ran {
	const args = ["build", "../project/app/main.ms", "--emit=c", "--cc=clang"];
	for (const flag of flags) args.push(flag);
	return command(`${dir}/caller`, "emit", compiler, args);
}

function hasCacheFile(dir: string, prefix: string, suffix: string): boolean {
	for (const name of readDir(dir)) {
		if (name.startsWith(prefix) && name.endsWith(suffix)) return true;
	}
	return false;
}

function recordRootRouting(
	dir: string,
	local: string,
	shared: string,
	ran: Ran,
	sharing: boolean = true,
): void {
	record("root consumer exits successfully", "0", `${ran.code}`);
	recordTrue("local schema initialized at selected root", exists(`${local}/.schema-fpkey`));
	if (sharing) {
		let snapshot = false;
		for (const stamp of readDir(`${shared}/headers`)) {
			if (hasCacheFile(`${shared}/headers/${stamp.replace("/", "")}`, "", ".hi")) snapshot = true;
		}
		recordTrue("prelude consumer writes std import records in selected shared root", snapshot);
		recordTrue("stamp consumer writes selected shared root",
			readDir(`${shared}/stamps`).length > 0);
	} else {
		recordTrue("disabled sharing does not create explicit shared root", !exists(shared));
	}
	for (const unselected of [
		`${dir}/caller/out/debug/.cache`, `${dir}/project/out/debug/.cache`,
		`${dir}/home/.metascript/cache`, `${dir}/project/manifest-local`,
		`${dir}/project/manifest-shared`, `${dir}/caller/env-local`, `${dir}/caller/env-shared`,
	]) {
		if (unselected != local && unselected != shared) {
			recordTrue(`unselected root remains absent ${unselected}`, !exists(unselected));
		}
	}
}

function runCacheRootPaths(mode: string): void {
	withCacheRootFixture(mode, (dir: string): void => {
		const defaults = mode == "cache-roots-default";
		const project = cacheRootProject(
			dir, defaults ? "const config = {}; export default config;\n" : cacheRootConfig(),
		);
		let local = `${project}/manifest-local`;
		let shared = `${project}/manifest-shared`;
		const flags: string[] = [];
		if (defaults) {
			local = `${dir}/caller/out/debug/.cache`;
			shared = `${dir}/home/.metascript/cache`;
		} else if (mode == "cache-roots-empty-env") {
			env.set("MSC_CACHE_DIR", "");
			env.set("MSC_GLOBAL_CACHE_DIR", "");
		} else if (mode != "cache-roots-manifest") {
			env.set("MSC_CACHE_DIR", "./environment/../env-local");
			env.set("MSC_GLOBAL_CACHE_DIR", "./environment/../env-shared");
			local = `${dir}/caller/env-local`;
			shared = `${dir}/caller/env-shared`;
			if (mode != "cache-roots-env") {
				local = `${dir}/caller/cli-local`;
				shared = `${dir}/caller/cli-shared`;
				if (mode == "cache-roots-cli-equals") {
					flags.push("--cache-dir=./command/../cli-local");
					flags.push("--global-cache-dir=./command/../cli-shared");
				} else {
					flags.push("--cache-dir");
					flags.push("./command/../cli-local");
					flags.push("--global-cache-dir");
					flags.push("./command/../cli-shared");
				}
			}
		}
		recordRootRouting(dir, local, shared, emitCacheRoot(dir, flags));
	});
}

function runCacheRootSharing(mode: string): void {
	withCacheRootFixture(mode, (dir: string): void => {
		const enabled = mode == "cache-roots-sharing-on";
		const manifestEnabled = mode == "cache-roots-sharing-cli-off" ||
			mode == "cache-roots-hard-disable";
		cacheRootProject(dir, cacheRootConfig(manifestEnabled));
		env.set("MSC_CACHE_DIR", "local");
		env.set("MSC_GLOBAL_CACHE_DIR", "shared");
		const flags: string[] = ["--global-cache-dir=shared"];
		if (enabled) {
			flags.push("--no-global-cache");
			flags.push("--global-cache");
		}
		if (mode == "cache-roots-sharing-cli-off") {
			flags.push("--global-cache");
			flags.push("--no-global-cache");
		}
		if (mode == "cache-roots-hard-disable") {
			flags.push("--global-cache");
			env.set("MSC_NO_GLOBAL_CACHE", "1");
		}
		recordRootRouting(
			dir, `${dir}/caller/local`, `${dir}/caller/shared`, emitCacheRoot(dir, flags), enabled,
		);
	});
}

function recordCacheRefusal(
	dir: string,
	label: string,
	args: string[],
	diagnostic: string,
): void {
	const ran = command(`${dir}/caller`, label, compiler, args);
	const log = try readFile(`${dir}/caller/${label}.log`) catch "";
	recordTrue(`${label} is refused`, ran.code != 0);
	recordTrue(`${label} diagnostic names ${diagnostic}`, log.indexOf(diagnostic, 0) >= 0);
}

function runCacheRootArgumentRefusals(): void {
	withCacheRootFixture("cache-roots-refuse-args", (dir: string): void => {
		cacheRootProject(dir, "const config = {}; export default config;\n");
		env.set("MSC_NO_GLOBAL_CACHE", "1");
		for (const flag of ["--cache-dir", "--global-cache-dir"]) {
			const base = ["build", "../project/app/main.ms", "--emit=c", "--cc=clang"];
			recordCacheRefusal(dir, `${flag}-missing`, [...base, flag], flag);
			recordCacheRefusal(dir, `${flag}-empty-equals`, [...base, `${flag}=`], flag);
			recordCacheRefusal(dir, `${flag}-empty-separate`, [...base, flag, ""], flag);
			recordCacheRefusal(dir, `${flag}-next-option`, [...base, flag, "--release"], flag);
		}
	});
}

struct CacheConfigRefusal {
	name: string;
	source: string;
}

function runCacheRootConfigRefusals(hidden: boolean): void {
	withCacheRootFixture(
		hidden ? "cache-roots-refuse-hidden" : "cache-roots-refuse-config",
		(dir: string): void => {
			const project = cacheRootProject(dir, "");
			env.set("MSC_CACHE_DIR", "env-local");
			env.set("MSC_GLOBAL_CACHE_DIR", "env-shared");
			const configs: CacheConfigRefusal[] = hidden ? [
				{ name: "empty-file", source: "" },
				{
					name: "unextractable",
					source: "const config = makeConfig(); export default config;",
				},
				{
					name: "hidden-export-with-decoy",
					source: "const visible = {}; const config = makeConfig(); " +
						"export default config;",
				},
				{
					name: "root-spread",
					source: "const config = { ...base }; export default config;",
				},
				{
					name: "root-computed",
					source: "const key = 'build'; const config = { [key]: {} }; export default config;",
				},
				{
					name: "build-spread",
					source: "const config = { build: { ...base } }; export default config;",
				},
				{
					name: "build-computed",
					source: "const key = 'cacheDir'; const config = { build: { [key]: 'hidden' } }; " +
						"export default config;",
				},
				{
					name: "hidden-build",
					source: "const config = { build: hidden }; export default config;",
				},
			] : [
				{
					name: "empty-local",
					source: "const config = { build: { cacheDir: '' } }; export default config;",
				},
				{
					name: "empty-shared",
					source: "const config = { build: { globalCacheDir: '' } }; " +
						"export default config;",
				},
				{
					name: "numeric-local",
					source: "const config = { build: { cacheDir: 3 } }; export default config;",
				},
				{
					name: "nonliteral-shared",
					source: "const config = { build: { globalCacheDir: path } }; " +
						"export default config;",
				},
				{
					name: "string-sharing",
					source: "const config = { build: { globalCache: 'false' } }; " +
						"export default config;",
				},
				{
					name: "nonliteral-sharing",
					source: "const config = { build: { globalCache: enabled } }; " +
						"export default config;",
				},
				{
					name: "control-line-local",
					source: "const config = { build: { cacheDir: 'line\\nroot' } }; " +
						"export default config;",
				},
			];
			for (const config of configs) {
				put(`${project}/build.ms`, config.source);
				const base = ["build", "../project/app/main.ms", "--emit=c", "--cc=clang"];
				recordCacheRefusal(dir, `${config.name}-env-override`, base, "build.ms");
				recordCacheRefusal(dir, `${config.name}-cli-override`, [
					...base, "--cache-dir=cli-local", "--global-cache-dir=cli-shared", "--global-cache",
				], "build.ms");
			}
			for (const name of ["env-local", "env-shared", "cli-local", "cli-shared"]) {
				recordTrue(`invalid config creates no ${name}`, !exists(`${dir}/caller/${name}`));
			}
		},
	);
}

function runCacheLocalPreservation(): void {
	withCacheRootFixture("cache-local-preservation", (dir: string): void => {
		cacheRootProject(dir, "const config = {}; export default config;\n");
		env.set("MSC_NO_GLOBAL_CACHE", "1");
		for (const marker of ["absent", "legacy", "foreign"]) {
			const local = `${dir}/local-${marker}`;
			need(ensureDir(`${local}/nested`).ok, "local preservation root");
			const names = [
				"foreign.o", "foreign.fp", "foreign.c", "foreign.link", "notes.txt",
				"project.cache", "nested/foreign.o",
			];
			for (const name of names) put(`${local}/${name}`, `user bytes ${name}`);
			const schema = marker == "legacy" ? "v1" : "foreign marker bytes";
			if (marker != "absent") put(`${local}/.schema-fpkey`, schema);
			env.set("MSC_CACHE_DIR", local);
			const ran = emitCacheRoot(dir);
			record(`local ${marker} consumer exit`, "0", `${ran.code}`);
			for (const name of names) {
				record(`local ${marker} preserves ${name}`, `user bytes ${name}`,
					try readFile(`${local}/${name}`) catch "missing");
			}
			if (marker != "absent") {
				record(`local ${marker} preserves existing marker`, schema,
					try readFile(`${local}/.schema-fpkey`) catch "missing");
			}
		}
	});
}

function runCacheSharedSource(): void {
	if (windows) return;
	withCacheRootFixture("cache-shared-source", (dir: string): void => {
		env.set("MSC_NO_GLOBAL_CACHE", "1");
		put(`${dir}/build.ms`, "const config = {};\nexport default config;\n");
		put(`${dir}/main.ms`, "import { label } from \"./lib\";\nconsole.log(label());\n");
		put(`${dir}/lib.ms`, "export function label(): string {\n\tlet s = \"base\";\n\twhen (alt) {\n\t\ts = s + \" alt\";\n\t}\n\treturn s;\n}\n");
		need(build(dir, "alt-first", "first", ["-d:alt"]) == 0, "first alt build");
		const ageCache = ["out/debug/.cache", "-type", "f", "-exec", "touch", "-t", "200001010000", "{}", "+"];
		need(command(dir, "age", "find", ageCache).code == 0, "age the local cache");
		const holdCc = `${dir}/hold-cc`;
		put(holdCc, "#!/bin/sh\n"
			+ "case \"$*\" in *_lib_x_ms.*.c*)\n"
			+ `\t[ -e "${dir}/settled" ] || { (cd "${dir}" && "${compiler}" build main.ms --cc=clang --output=plain > "${dir}/settle.log" 2>&1); echo $? > "${dir}/settled"; } ;;\n`
			+ "esac\n"
			+ "exec clang \"$@\"\n");
		need(chmod(holdCc, 493).ok, "chmod hold-cc");
		const held = build(dir, "alt-held", "held", ["-d:alt"], holdCc);
		record("a build that settles another version of a module mid-compile exits", "0", (try readFile(`${dir}/settled`) catch "missing").trim());
		record("a build whose shared C file was reused while stale still finds it", "0", `${held}`);
	});
}

function runCacheSymlink(): void {
	if (windows) {
		console.log("UNSUPPORTED cache-symlink: requires POSIX ln, touch and test -L");
		if (group == "cache-symlink") exit(2);
		return;
	}
	for (const mode of ["old-directory", "old-child"]) {
		withCacheRootFixture(`cache-symlink-${mode}`, (dir: string): void => {
			const bucket = `${dir}/home/.metascript/cache/objects`;
			const target = `${dir}/outside-cache`;
			const link = `${bucket}/foreign-directory`;
			need(ensureDir(bucket).ok && ensureDir(target).ok, "symlink preservation fixture");
			put(`${target}/victim`, "external victim bytes");
			put(`${dir}/unrelated-control`, "unrelated external bytes");
			const linked = command(dir, "link", "ln", ["-s", target, link]);
			const agedPath = mode == "old-directory" ? target : `${target}/victim`;
			const aged = command(dir, "age-target", "touch", ["-t", "200001010000", agedPath]);
			const checked = command(dir, "check-link", "test", ["-L", link]);
			if (linked.code != 0 || aged.code != 0 || checked.code != 0) {
				console.log(`UNSUPPORTED cache-symlink: POSIX fixture tools failed; root ${root}`);
				exit(2);
			}
			const ran = command(dir, "version", compiler, ["version"]);
			record(`${mode}: version with foreign directory symlink exits successfully`, "0", `${ran.code}`);
			record(`${mode}: collector preserves bytes outside cache through symlink`, "external victim bytes",
				try readFile(`${target}/victim`) catch "missing");
			record(`${mode}: collector preserves unrelated external control`, "unrelated external bytes",
				try readFile(`${dir}/unrelated-control`) catch "missing");
			recordTrue(`${mode}: collector leaves foreign directory symlink intact`,
				command(dir, "check-link-after", "test", ["-L", link]).code == 0);
		});
	}
}

function runCacheRootNative(tests: boolean): void {
	withCacheRootFixture(
		tests ? "cache-roots-native-test" : "cache-roots-native-build",
		(dir: string): void => {
			const project = cacheRootProject(dir, cacheRootConfig());
			if (tests) {
				put(`${project}/app/main.ms`, "test 'root routing' { assert 73 == 73; }\n");
				waitForNextSecond();
			}
			const args = [tests ? "test" : "build", "../project/app/main.ms"];
			if (!windows) args.push("--cc=clang");
			if (tests) args.push("--tests-in-dir");
			else args.push("--output=probe");
			const ran = command(`${dir}/caller`, "native", compiler, args);
			const local = `${project}/manifest-local`;
			const shared = `${project}/manifest-shared`;
			recordRootRouting(dir, local, shared, ran);
			recordTrue("native consumer places objects in selected local root",
				hasCacheFile(local, "", ".o"));
			let stored = false;
			for (const key of readDir(`${shared}/store`)) {
				const entry = `${shared}/store/${key}`;
				if (hasCacheFile(entry, "", ".o") && hasCacheFile(entry, "", ".m")) stored = true;
			}
			recordTrue("native consumer publishes shared store objects and manifests", stored);
			if (!tests) {
				recordTrue("build places project record in selected local root",
					hasCacheFile(local, "project.", ".cache"));
				if (ran.code == 0) {
					record("native build retains output", "73", value(`${dir}/caller`));
				}
			}
		},
	);
}

function runCompileCache(): void {
	const source = fixture("source", "@compile(\"./native.c\");", "int probeValue(void) { return 11; }\n");
	need(build(source, "baseline") == 0, "source baseline");
	need(value(source) == "11", "source baseline value");
	put(`${source}/native.c`, "int probeValue(void) { return 22; }\n");
	need(build(source, "source-change") == 0, "source change");
	record("native source edit", "22", value(source));

	const header = fixture("header", "@compile(\"./native.c\");", "#include \"value.h\"\nint probeValue(void) { return VALUE; }\n", "#define VALUE 11\n");
	need(build(header, "baseline") == 0, "header baseline");
	need(value(header) == "11", "header baseline value");
	put(`${header}/value.h`, "#define VALUE 22\n");
	need(build(header, "header-change") == 0, "header change");
	record("native header edit", "22", value(header));
	need(build(header, "new-output", "probe2") == 0, "header new output");
	record("header edit bypassing project cache", "22", value(header, "probe2"));
	need(build(header, "force", "probe2", ["--force"]) == 0, "header force");
	record("header edit with force and global cache", "22", value(header, "probe2"));
	env.set("MSC_NO_GLOBAL_CACHE", "1");
	const uncached = build(header, "uncached-control", "probe2", ["--force"]);
	env.delete("MSC_NO_GLOBAL_CACHE");
	need(uncached == 0, "uncached control");
	record("uncached diagnostic control", "22", value(header, "probe2"));

	const included = includedFixture("included", "#define VALUE 11\nstatic inline int probeValue(void) { return VALUE; }\n");
	waitForNextSecond();
	need(build(included, "baseline") == 0, "included baseline");
	need(value(included) == "11", "included baseline value");
	put(`${included}/value.h`, "#define VALUE 22\nstatic inline int probeValue(void) { return VALUE; }\n");
	need(build(included, "header-change") == 0, "included header change");
	record("module-included header edit", "22", value(included));
	need(build(included, "new-output", "probe2") == 0, "included new output");
	record("module-included header edit bypassing project cache", "22", value(included, "probe2"));

	const nested = includedFixture("nested", "#include \"deep.h\"\nstatic inline int probeValue(void) { return DEEP; }\n");
	put(`${nested}/deep.h`, "#define DEEP 11\n");
	waitForNextSecond();
	need(build(nested, "baseline") == 0, "nested baseline");
	need(value(nested) == "11", "nested baseline value");
	put(`${nested}/deep.h`, "#define DEEP 33\n");
	need(build(nested, "header-change", "probe2") == 0, "nested header change");
	record("transitively included header edit", "33", value(nested, "probe2"));

	const twinned = includedFixture("twin", "static inline int probeValue(void) { return 44; }\n");
	waitForNextSecond();
	need(build(twinned, "first") == 0, "twin first build");
	const twin = twinCompiler();
	const twinBuilt = build(twinned, "twin", "probe2", ["--verbose"], "", twin);
	remove(twin);
	need(twinBuilt == 0, "twin build");
	record("a compiler one byte apart reuses every object", "0", recompiledObjects(twinned, "twin"));
	record("twin build output", "44", value(twinned, "probe2"));

	const appeared = fixture("appeared", "@compile(\"./native.c\");", lateQuery("\"late.h\""));
	waitForNextSecond();
	need(build(appeared, "baseline") == 0, "appeared baseline");
	need(value(appeared) == "11", "appeared baseline value");
	need(build(appeared, "settled", "probe2", ["--verbose"]) == 0, "appeared settled");
	record("an absent queried header keeps the object cached", "0", recompiledObjects(appeared, "settled"));
	put(`${appeared}/late.h`, "#define VALUE 22\n");
	record("a native header that appears after the build", "22", builtValue(appeared, build(appeared, "appeared")));

	for (const name of ["late.h", "sub/late.h"]) {
		const remembered = fixture(`remembered ${name}`, "@compile(\"./native.c\");", lateQuery(`"${name}"`));
		waitForNextSecond();
		need(build(remembered, "baseline") == 0, `remembered ${name} baseline`);
		need(value(remembered) == "11", `remembered ${name} baseline value`);
		waitForNextSecond();
		waitForNextSecond();
		need(build(remembered, "settled", "probe", ["--verbose"]) == 0, `remembered ${name} settled`);
		record(`a settled absent ${name} keeps the object cached`, "0", recompiledObjects(remembered, "settled"));
		if (name.includes("/")) ensureDir(`${remembered}/sub`);
		put(`${remembered}/${name}`, "#define VALUE 22\n");
		record(`a ${name} that appears after its absence settled`, "22", builtValue(remembered, build(remembered, "appeared")));
	}

	runSearchChanges("local");

	const shadowed = fixture("relative include dirs", "@compile(\"./native.c\");", "#include \"shadow.h\"\nint probeValue(void) { return VALUE; }\n");
	ensureDir(`${shadowed}/inc1`);
	ensureDir(`${shadowed}/inc2`);
	put(`${shadowed}/inc2/shadow.h`, "#define VALUE 11\n");
	const searched = ["--passC=-Iinc1 -Iinc2"];
	waitForNextSecond();
	need(build(shadowed, "baseline", "probe", searched) == 0, "relative include dirs baseline");
	need(value(shadowed) == "11", "relative include dirs baseline value");
	put(`${shadowed}/inc1/shadow.h`, "#define VALUE 33\n");
	record("a header that appears in an earlier relative include dir", "33", builtValue(shadowed, build(shadowed, "shadow", "probe", searched)));

	const relative = fixture("appeared relative", "@compile(\"./src/native.c\");", "", "", "unused.c");
	ensureDir(`${relative}/src`);
	put(`${relative}/src/native.c`, lateQuery("\"../late/late.h\""));
	waitForNextSecond();
	need(build(relative, "baseline") == 0, "appeared relative baseline");
	need(value(relative) == "11", "appeared relative baseline value");
	ensureDir(`${relative}/late`);
	put(`${relative}/late/late.h`, "#define VALUE 22\n");
	record("a header named by a relative path that appears after the build", "22", builtValue(relative, build(relative, "appeared")));

	const computed = fixture("appeared macro", "@compile(\"./native.c\");", `#define LATE "late.h"\n${lateQuery("LATE")}`);
	waitForNextSecond();
	need(build(computed, "baseline") == 0, "appeared macro baseline");
	need(value(computed) == "11", "appeared macro baseline value");
	put(`${computed}/late.h`, "#define VALUE 22\n");
	record("a header queried through a macro that appears after the build", "22", builtValue(computed, build(computed, "appeared")));

	const moduleAppeared = includedFixture("appeared module", lateQuery("\"sub/late.h\"").replace("int probeValue", "static inline int probeValue"));
	waitForNextSecond();
	need(build(moduleAppeared, "baseline") == 0, "appeared module baseline");
	need(value(moduleAppeared) == "11", "appeared module baseline value");
	ensureDir(`${moduleAppeared}/sub`);
	put(`${moduleAppeared}/sub/late.h`, "#define VALUE 22\n");
	record("a header a module include queries that appears after the build", "22", builtValue(moduleAppeared, build(moduleAppeared, "appeared")));
}

function searchChange(layer: string, name: string, native: string, before: (dir: string) => void, change: (dir: string) => string, unchangedRebuilds: string = "0"): void {
	const dir = fixture(`${layer} ${name}`, "@compile(\"./native.c\");", native);
	before(dir);
	waitForNextSecond();
	need(build(dir, "baseline") == 0, `${layer} ${name} baseline`);
	need(value(dir) == "11", `${layer} ${name} baseline value`);
	waitForNextSecond();
	waitForNextSecond();
	if (layer == "store") removeAll(`${dir}/out`);
	need(build(dir, "settled", "probe", ["--verbose"]) == 0, `${layer} ${name} settled`);
	record(`${layer}: ${name}, unchanged, rebuilds ${unchangedRebuilds}`, unchangedRebuilds, recompiledObjects(dir, "settled"));
	if (layer == "store") removeAll(`${dir}/out`);
	const expected = change(dir);
	record(`${layer}: ${name}`, expected, builtValue(dir, build(dir, "changed")));
	env.delete("C_INCLUDE_PATH");
}

function runSearchChanges(layer: string): void {
	searchChange(layer, "a header that appears in a C_INCLUDE_PATH dir", lateQuery("<late.h>"), (dir) => {
		ensureDir(`${dir}/envinc`);
		env.set("C_INCLUDE_PATH", `${dir}/envinc`);
	}, (dir) => {
		put(`${dir}/envinc/late.h`, "#define VALUE 22\n");
		return "22";
	});
	searchChange(layer, "C_INCLUDE_PATH switched to a dir with another header", "#include <switched.h>\nint probeValue(void) { return VALUE; }\n", (dir) => {
		ensureDir(`${dir}/a`);
		ensureDir(`${dir}/b`);
		put(`${dir}/a/switched.h`, "#define VALUE 11\n");
		put(`${dir}/b/switched.h`, "#define VALUE 22\n");
		env.set("C_INCLUDE_PATH", `${dir}/a`);
	}, (dir) => {
		env.set("C_INCLUDE_PATH", `${dir}/b`);
		return "22";
	});
	searchChange(layer, "a header that appears spelled in another case", lateQuery("\"late.h\""), (dir) => {}, (dir) => {
		put(`${dir}/Late.h`, "#define VALUE 22\n");
		return exists(`${dir}/late.h`) ? "22" : "11";
	});
	searchChange(layer, "a header that appears in another Unicode normal form", lateQuery("\"\u00e9.h\""), (dir) => {}, (dir) => {
		put(`${dir}/e\u0301.h`, "#define VALUE 22\n");
		return exists(`${dir}/\u00e9.h`) ? "22" : "11";
	}, "1");
}

function lateQuery(name: string): string {
	return `#if __has_include(${name})\n#include ${name}\n#else\n#define VALUE 11\n#endif\nint probeValue(void) { return VALUE; }\n`;
}

function runLinkCache(): void {
	const archive = fixture("archive", "@link(\"./libnative.a\");", "int probeValue(void) { return 17; }\n");
	for (const label of ["initial", "changed"]) {
		if (label == "changed") put(`${archive}/native.c`, "int probeValue(void) { return 29; }\n");
		need(command(archive, `cc-${label}`, "clang", ["-c", "native.c", "-o", "native.o"]).code == 0, `cc ${label}`);
		need(command(archive, `ar-${label}`, "ar", ["rcs", "libnative.a", "native.o"]).code == 0, `ar ${label}`);
		need(build(archive, label) == 0, `archive ${label}`);
		if (label == "initial") need(value(archive) == "17", "archive initial value");
	}
	record("linked archive replacement", "29", value(archive));

	put(`${archive}/native.c`, "int otherValue(void) { return 31; }\n");
	need(command(archive, "cc-broken", "clang", ["-c", "native.c", "-o", "native.o"]).code == 0, "cc broken");
	need(command(archive, "ar-broken", "ar", ["rcs", "libnative.a", "native.o"]).code == 0, "ar broken");
	const firstFailure = build(archive, "link-failure");
	const secondFailure = build(archive, "link-failure-retry");
	recordTrue("failed link rejects stale output", firstFailure != 0);
	recordTrue("failed link remains invalidated", secondFailure != 0);

	const cliArchive = fixture("cli-archive", "", "int probeValue(void) { return 17; }\n");
	for (const label of ["initial", "changed"]) {
		if (label == "changed") put(`${cliArchive}/native.c`, "int probeValue(void) { return 29; }\n");
		need(command(cliArchive, `cc-${label}`, "clang", ["-c", "native.c", "-o", "native.o"]).code == 0, `cc cli ${label}`);
		need(command(cliArchive, `ar-${label}`, "ar", ["rcs", "libnative.a", "native.o"]).code == 0, `ar cli ${label}`);
		need(build(cliArchive, label, "probe", ["--link=libnative.a"]) == 0, `cli archive ${label}`);
		if (label == "initial") need(value(cliArchive) == "17", "cli archive initial value");
	}
	record("archive given by --link replaced", "29", value(cliArchive));

	const cliObject = fixture("cli-object", "", "int probeValue(void) { return 5; }\n");
	need(command(cliObject, "cc-object", "clang", ["-c", "native.c", "-o", "native.o"]).code == 0, "cc cli object");
	put(`${cliObject}/extra.c`, "int extraValue(void) { return 40; }\n");
	need(command(cliObject, "cc-extra", "clang", ["-c", "extra.c", "-o", "extra.o"]).code == 0, "cc cli extra");
	need(command(cliObject, "ar-extra", "ar", ["rcs", "libextra.a", "extra.o"]).code == 0, "ar cli extra");
	put(`${cliObject}/build.ms`, "const config = { cc: { linkFlags: [\"libextra.a\"] }, globalImports: [\"./g\"] };\nexport default config;\n");
	put(`${cliObject}/g.ms`, "export const offset = 100;\n");
	put(`${cliObject}/api.h`, "int probeValue(void);\nint extraValue(void);\n");
	put(`${cliObject}/main.ms`, "@include(\"./api.h\");\nextern function probeValue(): int32;\nextern function extraValue(): int32;\nconsole.log(probeValue() + extraValue() + offset);\n");
	need(build(cliObject, "cli-object", "probe", ["--link=native.o"]) == 0, "cli object with build.ms");
	record("object given by --link keeps build.ms linkFlags and globalImports", "145", value(cliObject));

	if (windows) {
		const resource = fixture("cli-resource", "@compile(\"./native.c\");", "int probeValue(void) { return 1; }\n");
		for (const name of ["AlphaOne", "BravoTwo"]) {
			put(`${resource}/version.rc`, `1 VERSIONINFO\nFILEVERSION 1,2,3,4\nBEGIN\n  BLOCK "StringFileInfo"\n  BEGIN\n    BLOCK "040904B0"\n    BEGIN\n      VALUE "ProductName", "${name}"\n    END\n  END\n  BLOCK "VarFileInfo"\n  BEGIN\n    VALUE "Translation", 0x409, 1200\n  END\nEND\n`);
			need(command(resource, `rc-${name}`, `${bundleRoot()}/bin/llvm-rc.exe`, ["/fo", "version.res", "version.rc"]).code == 0, `llvm-rc ${name}`);
			need(build(resource, name, "probe", ["--link=version.res"]) == 0, `cli resource ${name}`);
			if (name == "AlphaOne") need(holdsUtf16(`${resource}/probe.exe`, "AlphaOne"), "cli resource initial product name");
		}
		recordTrue("resource given by --link replaced", holdsUtf16(`${resource}/probe.exe`, "BravoTwo") && !holdsUtf16(`${resource}/probe.exe`, "AlphaOne"));
		const linked = changeStamp(`${resource}/probe.exe`);
		waitForNextSecond();
		need(build(resource, "unchanged", "probe", ["--link=version.res"]) == 0, "cli resource unchanged rebuild");
		record("an unchanged build named without an extension keeps its .exe", linked, changeStamp(`${resource}/probe.exe`));
	}
	if (!windows) runLinkOrder();
}

function holdsUtf16(path: string, text: string): boolean {
	const content = readFile(path);
	if (!content.ok) return false;
	let wide = "";
	for (let i = 0; i < text.length; i++) wide = wide + text.charAt(i) + "\u0000";
	return content.value.byteIndexOf(wide, 0) >= 0;
}

function firstLinkedWeakProbeWins(result: int32, edit: string): string {
	return `__attribute__((weak)) int probeValue(void) { return ${result}; }\n// ${edit}\n`;
}

function runLinkOrder(): void {
	const order = fixture("link-order", "@compile(\"./first.c\");\n@compile(\"./second.c\");\n@compile(\"./third.c\");", firstLinkedWeakProbeWins(1, "initial"), "", "first.c");
	put(`${order}/second.c`, firstLinkedWeakProbeWins(2, "initial"));
	put(`${order}/third.c`, firstLinkedWeakProbeWins(3, "initial"));
	need(build(order, "order-initial") == 0, "link order initial");
	need(value(order) == "1", "link order initial value");
	put(`${order}/first.c`, firstLinkedWeakProbeWins(1, "first edited"));
	need(build(order, "order-first-edited") == 0, "link order first edited");
	record("an edited first native source keeps its place in the link", "1", value(order));
	put(`${order}/first.c`, firstLinkedWeakProbeWins(1, "first and second edited"));
	put(`${order}/second.c`, firstLinkedWeakProbeWins(2, "first and second edited"));
	need(build(order, "order-two-edited") == 0, "link order two edited");
	record("two edited native sources before a cached one keep their place in the link", "1", value(order));
}

function makeArchive(dir: string, name: string, result: int32): string {
	put(`${dir}/${name}.c`, `int probeValue(void) { return ${result}; }\n`);
	need(command(dir, `cc-${name}`, "clang", ["-c", `${name}.c`, "-o", `${name}.o`]).code == 0, `cc ${name}`);
	need(command(dir, `ar-${name}`, "ar", ["rcs", `${name}.a`, `${name}.o`]).code == 0, `ar ${name}`);
	return `${dir}/${name}.a`;
}

// The prepared bundle msc builds Windows with when no --cc is given, asked of msc, as the words that drive its clang.
function bundleRoot(): string {
	const asked = execFileCapture(compiler, ["cc", "-print-resource-dir"]);
	if (!asked.ok) {
		need(false, "the prepared bundle msc selects: msc cc -print-resource-dir failed");
		return "";
	}
	const resource = asked.value.trim().replaceAll("\\", "/");
	return resource.slice(0, resource.lastIndexOf("/lib/clang/"));
}

function bundleClangWords(): string[] {
	const root = bundleRoot();
	return [`${root}/bin/clang.exe`, "--no-default-config", `--config=${root}/runtime/windows/x86_64-windows-gnu.cfg`];
}

function spawnArgsC(words: string[]): string {
	let lines = `  args[0] = quoteArgument("${words[0]}");\n`;
	for (let i = 1; i < words.length; i++) lines = lines + `  args[${i}] = quoteArgument("${words[i]}");\n`;
	return lines;
}

function windowsDriverQuoter(): string {
	return `
static char* quoteArgument(const char* arg) {
  int special = arg[0] == 0;
  for (const char* s = arg; *s; s++) {
    if (*s == ' ' || *s == '\\t' || *s == '"') special = 1;
  }
  if (!special) return (char*)arg;
  char* buffer = (char*)malloc(strlen(arg) * 2 + 3);
  if (!buffer) abort();
  char* out = buffer;
  *out++ = '"';
  for (const char* s = arg; *s; s++) {
    if (*s == '\\\\') {
      int count = 0;
      while (*s == '\\\\') { count++; s++; }
      if (*s == 0) {
        for (int i = 0; i < count * 2; i++) *out++ = '\\\\';
        break;
      }
      if (*s == '"') {
        for (int i = 0; i < count * 2 + 1; i++) *out++ = '\\\\';
      } else {
        for (int i = 0; i < count; i++) *out++ = '\\\\';
      }
      *out++ = *s;
    } else {
      if (*s == '"') *out++ = '\\\\';
      *out++ = *s;
    }
  }
  *out++ = '"';
  *out = 0;
  return buffer;
}
`;
}

function writeWrapper(dir: string, toolValue: int32): string {
	if (windows) {
		const wrapper = `${dir}/cc-wrapper.exe`;
		const source = `${dir}/cc-wrapper.c`;
		const words = [...bundleClangWords(), `-DTOOL_VALUE=${toolValue}`];
		const n = words.length;
		put(source,
			"#include <process.h>\n#include <stdlib.h>\n#include <string.h>\n"
			+ windowsDriverQuoter()
			+ "int main(int argc, char **argv) {\n"
			+ `  char **args = malloc(sizeof(char *) * (argc + ${n}));\n`
			+ spawnArgsC(words)
			+ `  for (int i = 1; i < argc; i++) args[i + ${n - 1}] = quoteArgument(argv[i]);\n`
			+ `  args[argc + ${n - 1}] = NULL;\n`
			+ `  return (int)_spawnv(_P_WAIT, "${words[0]}", (const char * const *)args);\n`
			+ "}\n");
		need(command(dir, `wrapper-${toolValue}`, "gcc", [source, "-o", wrapper]).code == 0, "compile cc wrapper");
		return wrapper;
	}
	const wrapper = `${dir}/cc-wrapper`;
	put(wrapper, `#!/bin/sh\nexec clang -DTOOL_VALUE=${toolValue} "$@"\n`);
	need(chmod(wrapper, 493).ok, "chmod cc wrapper");
	return wrapper;
}

function projectDriver(dir: string): string {
	if (windows) {
		const wrapper = `${dir}/project-cc.exe`;
		const source = `${dir}/project-cc.c`;
		const words = bundleClangWords();
		const n = words.length;
		put(source,
			"#include <process.h>\n#include <stdio.h>\n#include <stdlib.h>\n#include <string.h>\n"
			+ windowsDriverQuoter()
			+ "int main(int argc, char **argv) {\n"
			+ "  const char *log = getenv(\"MSC_BOUNDARY_CC_LOG\");\n"
			+ "  if (log) { FILE *f = fopen(log, \"a\"); if (f) { fprintf(f, \"%s\\n\", argc > 1 ? argv[1] : \"\"); fclose(f); } }\n"
			+ "  if (getenv(\"MSC_BOUNDARY_REJECT_DISPATCH\")) {\n"
			+ "    int compile = 0;\n"
			+ "    for (int i = 1; i < argc; i++) if (strcmp(argv[i], \"-c\") == 0) compile = 1;\n"
			+ "    if (compile) for (int i = 1; i < argc; i++) if (strstr(argv[i], \"_dispatch.\")) return 98;\n"
			+ "  }\n"
			+ `  char **args = malloc(sizeof(char *) * (argc + ${n}));\n`
			+ spawnArgsC(words)
			+ `  for (int i = 1; i < argc; i++) args[i + ${n - 1}] = quoteArgument(argv[i]);\n`
			+ `  args[argc + ${n - 1}] = NULL;\n`
			+ `  return (int)_spawnv(_P_WAIT, "${words[0]}", (const char * const *)args);\n`
			+ "}\n");
		need(command(dir, "project-driver", "gcc", [source, "-o", wrapper]).code == 0, "compile project driver");
		return wrapper;
	}
	const wrapper = `${dir}/project-cc`;
	put(wrapper, "#!/bin/sh\n"
		+ "[ -n \"$MSC_BOUNDARY_CC_LOG\" ] && echo \"$1\" >> \"$MSC_BOUNDARY_CC_LOG\"\n"
		+ "compile=\nfor a in \"$@\"; do [ \"$a\" = -c ] && compile=1; done\n"
		+ "if [ -n \"$compile\" ] && [ -n \"$MSC_BOUNDARY_REJECT_DISPATCH\" ]; then\n"
		+ "  for a in \"$@\"; do case \"$a\" in *_dispatch.*) exit 98 ;; esac; done\n"
		+ "fi\n"
		+ "exec clang \"$@\"\n");
	need(chmod(wrapper, 493).ok, "chmod project driver");
	return wrapper;
}

function compilerCalls(dir: string, label: string, output: string, flags: string[], driver: string): string {
	const log = `${dir}/${label}.cc.log`;
	env.set("MSC_BOUNDARY_CC_LOG", log);
	need(build(dir, label, output, flags, driver) == 0, `${label} build`);
	env.delete("MSC_BOUNDARY_CC_LOG");
	const calls = readFile(log);
	return calls.ok ? calls.value.split("\n").map((line: string): string => line.trim()).filter((line: string): boolean => line != "").join(" ") : "";
}

function runProjectCache(): void {
	const savedCache = env.get("MSC_CACHE_DIR");
	const savedReject = env.get("MSC_BOUNDARY_REJECT_DISPATCH");
	const savedDisabled = env.get("MSC_NO_GLOBAL_CACHE");
	const driver = projectDriver(root);
	env.delete("MSC_BOUNDARY_REJECT_DISPATCH");
	env.set("MSC_NO_GLOBAL_CACHE", "1");
	for (const name of ["project outputs", "project outputs with spaces"]) {
		const dir = fixture(name, "@compile(\"./native.c\");",
			"#ifdef __OPTIMIZE__\nint probeValue(void) { return 163; }\n#else\nint probeValue(void) { return 157; }\n#endif\n");
		env.set("MSC_CACHE_DIR", `${dir}/local`);
		need(build(dir, "debug-a", "probe", [], driver) == 0, "project debug output");
		need(value(dir) == "157", "project debug value");
		need(build(dir, "debug-a-settled", "probe", [], driver) == 0, "project debug settled");
		need(build(dir, "release-b", "probe-b", ["--release"], driver) == 0, "project release output");
		need(value(dir, "probe-b") == "163", "project release value");
		need(build(dir, "release-b-settled", "probe-b", ["--release"], driver) == 0, "project release settled");
		const cacheBefore = changeStamp(`${dir}/local`);
		record(`an unchanged debug project runs only the compiler identity check ${name}`, "--version", compilerCalls(dir, "debug-a-unchanged", "probe", [], driver));
		record(`an unchanged project leaves its cache directory unchanged ${name}`, cacheBefore, changeStamp(`${dir}/local`));
		record(`an unchanged release project runs only the compiler identity check ${name}`, "--version", compilerCalls(dir, "release-b-unchanged", "probe-b", ["--release"], driver));
		env.set("MSC_BOUNDARY_REJECT_DISPATCH", "1");
		const returned = build(dir, "return-debug-a", "probe", [], driver);
		env.delete("MSC_BOUNDARY_REJECT_DISPATCH");
		recordTrue(`independent output and configuration skips dispatcher ${name}`, returned == 0);
		if (returned == 0) record(`independent output preserves debug behavior ${name}`, "157", value(dir));
		put(`${dir}/native.c`, "int probeValue(void) { return 167; }\n");
		need(build(dir, "debug-source-changed", "probe", [], driver) == 0, "project changed source debug");
		record(`retained debug record invalidates changed native source ${name}`, "167", value(dir));
		need(build(dir, "release-source-changed", "probe-b", ["--release"], driver) == 0, "project changed source release");
		record(`retained release record invalidates changed native source ${name}`, "167", value(dir, "probe-b"));
	}
	if (savedCache == "") env.delete("MSC_CACHE_DIR"); else env.set("MSC_CACHE_DIR", savedCache);
	if (savedReject == "") env.delete("MSC_BOUNDARY_REJECT_DISPATCH"); else env.set("MSC_BOUNDARY_REJECT_DISPATCH", savedReject);
	if (savedDisabled == "") env.delete("MSC_NO_GLOBAL_CACHE"); else env.set("MSC_NO_GLOBAL_CACHE", savedDisabled);
}

function loadedGraph(dir: string, label: string, flags: string[]): string {
	const args: string[] = ["--verbose"];
	for (const f of flags) args.push(f);
	need(build(dir, label, "probe", args) == 0, `${label} build`);
	const log = readFile(`${dir}/${label}.log`);
	need(log.ok, `${label} log`);
	return log.ok && log.value.indexOf("loading module graph", 0) >= 0 ? "loaded" : "skipped";
}

function runRecordSkip(): void {
	const dir = `${root}/record skip`;
	ensureDir(dir);
	put(`${dir}/build.ms`, "const config = {};\nexport default config;\n");
	put(`${dir}/lib.ms`, "export function probeValue(): int32 { return 71; }\n");
	put(`${dir}/main.ms`, "import { probeValue } from \"./lib\";\nconsole.log(probeValue());\n");
	waitForNextSecond();
	need(build(dir, "record-first") == 0, "record first build");
	record("an unchanged project answers before loading its module graph", "skipped", loadedGraph(dir, "record-unchanged", []));
	put(`${dir}/lib.ms`, "export function probeValue(): int32 { return 73; }\n");
	record("an edited imported module loads the module graph", "loaded", loadedGraph(dir, "record-imported-edit", []));
	record("an edited imported module rebuilds", "73", value(dir));
	waitForNextSecond();
	need(build(dir, "record-settled") == 0, "record settled build");
	record("a define absent from the record loads the module graph", "loaded", loadedGraph(dir, "record-define", ["-d:recordProbe"]));
	record("a memory mode absent from the record loads the module graph", "loaded", loadedGraph(dir, "record-mm", ["--mm=manual"]));
}

function runManualCrossModuleThrow(): void {
	const dir = `${root}/manual cross module throw`;
	ensureDir(dir);
	put(`${dir}/build.ms`, "const config = {};\nexport default config;\n");
	put(`${dir}/deep.ms`, "export function boom(): int32 { throw new Error(\"deep\"); }\n");
	put(`${dir}/mid.ms`, [
		"import { boom } from \"./deep\";",
		"export function through(): int32 { return boom() + 1; }",
		"export function rethrown(): int32 {",
		"\ttry { return boom(); } catch (e) { throw e; }",
		"}",
		"",
	].join("\n"));
	put(`${dir}/main.ms`, [
		"import { boom } from \"./deep\";",
		"import { through, rethrown } from \"./mid\";",
		"function probe(name: string, f: () => int32): void {",
		"\ttry { f(); console.log(`${name} no throw`); } catch (e) { console.log(`${name} caught`); }",
		"}",
		"probe(\"direct\", boom);",
		"probe(\"through\", through);",
		"probe(\"rethrown\", rethrown);",
		"",
	].join("\n"));
	const expected = "direct caught\nthrough caught\nrethrown caught";
	need(build(dir, "manual-throw", "probe", ["--mm=manual"]) == 0, "manual cross-module build");
	record("a throw in another module is caught under --mm=manual", expected, value(dir));
	need(build(dir, "drc-throw", "probeDrc") == 0, "default cross-module build");
	record("a throw in another module is caught under the default memory mode", expected, value(dir, "probeDrc"));
}

function runManualHostedRuntime(): void {
	const dir = `${root}/manual hosted runtime`;
	ensureDir(dir);
	put(`${dir}/build.ms`, "const config = {};\nexport default config;\n");
	put(`${dir}/main.ms`, [
		"class Animal { name: string = \"x\"; }",
		"class Dog extends Animal { bark(): string { return \"woof\"; } }",
		"function asDog(a: Animal): Dog { return a as Dog; }",
		"function at(xs: int32[], k: int32): int32 { return xs[k]; }",
		"const pet: Animal = new Dog();",
		"console.log(`${pet instanceof Dog} ${asDog(pet).bark()}`);",
		"console.log(`${at([1, 2, 3], 7)}`);",
		"",
	].join("\n"));
	need(build(dir, "manual-hosted", "probe", ["--mm=manual"]) == 0, "manual hosted runtime build");
	const ran = command(dir, "manual-hosted-run", `${dir}/probe`, []);
	record("a hosted --mm=manual program checks instanceof and a down conversion", "true woof", ran.stdout.trim());
	record("a hosted --mm=manual program that throws exits 1", "1", `${ran.code}`);
	const log = readFile(`${dir}/manual-hosted-run.log`);
	record("a hosted --mm=manual program that throws prints the error, as under the default memory mode", "true", log.ok && log.value.indexOf("Error: index 7 out of bounds (length 3)", 0) >= 0 ? "true" : "false");
}

function runManualReadonlyArrayConst(): void {
	const dir = `${root}/manual readonly array const`;
	ensureDir(dir);
	put(`${dir}/build.ms`, "const config = {};\nexport default config;\n");
	put(`${dir}/main.ms`, [
		"const NUMBERS: Readonly<int32[]> = [1, 2, 3];",
		"const NAMES: Readonly<string[]> = [\"a\", \"b\"];",
		"console.log(`${NUMBERS[1]} ${NAMES[1]} ${NUMBERS.length + NAMES.length}`);",
		"",
	].join("\n"));
	need(build(dir, "manual-const", "probe", ["--mm=manual"]) == 0, "manual readonly array const build");
	record("a module-level Readonly array const builds and reads under --mm=manual", "2 b 5", value(dir));
}

function runManualClosureEquality(): void {
	const dir = `${root}/manual closure equality`;
	ensureDir(dir);
	put(`${dir}/build.ms`, "const config = {};\nexport default config;\n");
	put(`${dir}/main.ms`, [
		"const f = (x: int32): int32 => x + 1;",
		"const g = f;",
		"const h = (x: int32): int32 => x + 2;",
		"console.log(`${f == g} ${f == h}`);",
		"",
	].join("\n"));
	need(build(dir, "manual-closure", "probe", ["--mm=manual"]) == 0, "manual closure equality build");
	record("two closure values compare under --mm=manual as under the default memory mode", "true false", value(dir));
}

function ranLoadedGraph(dir: string, label: string): string {
	const r = command(dir, label, compiler, ["run", "--verbose", "main.ms"]);
	need(r.code == 0, `${label} run`);
	const log = readFile(`${dir}/${label}.log`);
	need(log.ok, `${label} log`);
	const loaded = log.ok && log.value.indexOf("loading module graph", 0) >= 0 ? "loaded" : "skipped";
	return `${loaded} ${r.stdout.trim().split("\n").pop()}`;
}

function runRunCache(): void {
	const dir = `${root}/run cache`;
	ensureDir(dir);
	put(`${dir}/build.ms`, "const config = {};\nexport default config;\n");
	put(`${dir}/lib.ms`, "export function probeValue(): int32 { return 71; }\n");
	put(`${dir}/main.ms`, "import { probeValue } from \"./lib\";\nconsole.log(probeValue());\n");
	waitForNextSecond();
	record("a first run builds", "loaded 71", ranLoadedGraph(dir, "run-first"));
	record("a rerun of an unchanged program reuses the build", "skipped 71", ranLoadedGraph(dir, "run-unchanged"));
	put(`${dir}/lib.ms`, "export function probeValue(): int32 { return 73; }\n");
	record("a run after editing an imported module rebuilds", "loaded 73", ranLoadedGraph(dir, "run-edited"));
	waitForNextSecond();
	ranLoadedGraph(dir, "run-settled");
	record("a rerun after the rebuild reuses it", "skipped 73", ranLoadedGraph(dir, "run-edited-again"));
}

function runAudit(): void {
	const linkOptions = fixture("link options", "", "");
	const firstArchive = makeArchive(linkOptions, "first", 41);
	const secondArchive = makeArchive(linkOptions, "second", 43);
	need(build(linkOptions, "first-link-option", "probe", [`--passL="${firstArchive}"`]) == 0, "first link option");
	need(value(linkOptions) == "41", "first link option value");
	need(build(linkOptions, "second-link-option", "probe", [`--passL="${secondArchive}"`]) == 0, "second link option");
	record("link option change", "43", value(linkOptions));

	const configured = fixture("configured options", "@compile(\"./native.c\");",
		"int probeValue(void) { return TARGET_ARCH + SDK_VERSION + DEPLOYMENT_TARGET; }\n");
	put(`${configured}/build.ms`,
		"const config = { cc: { flags: [\"-DTARGET_ARCH=2\", \"-DSDK_VERSION=17\", \"-DDEPLOYMENT_TARGET=14\"] } };\nexport default config;\n");
	need(build(configured, "first-config") == 0, "first config");
	need(value(configured) == "33", "first config value");
	put(`${configured}/build.ms`,
		"const config = { cc: { flags: [\"-DTARGET_ARCH=4\", \"-DSDK_VERSION=18\", \"-DDEPLOYMENT_TARGET=15\"] } };\nexport default config;\n");
	need(build(configured, "second-config") == 0, "second config");
	record("configured arch SDK and deployment options", "37", value(configured));

	const toolchain = fixture("toolchain", "@compile(\"./native.c\");", "int probeValue(void) { return TOOL_VALUE; }\n");
	const firstWrapper = writeWrapper(toolchain, 47);
	need(build(toolchain, "first-toolchain", "probe", [], firstWrapper) == 0, "first toolchain");
	need(value(toolchain) == "47", "first toolchain value");
	const secondWrapper = writeWrapper(toolchain, 49);
	need(build(toolchain, "second-toolchain", "probe", [], secondWrapper) == 0, "second toolchain");
	record("compiler binary replacement", "49", value(toolchain));

	const mode = fixture("mode", "@compile(\"./native.c\");",
		"#ifdef __OPTIMIZE__\nint probeValue(void) { return 53; }\n#else\nint probeValue(void) { return 51; }\n#endif\n");
	need(build(mode, "debug") == 0, "debug build");
	need(value(mode) == "51", "debug value");
	need(build(mode, "release", "probe", ["--release"]) == 0, "release build");
	record("debug release isolation", "53", value(mode));

	const moved = fixture("moved source", "@compile(\"./native.c\");", "int probeValue(void) { return 59; }\n");
	need(build(moved, "before-remove") == 0, "before remove");
	need(remove(`${moved}/native.c`).ok, "remove native.c");
	recordTrue("removed native source rejects stale output", build(moved, "removed") != 0);
	put(`${moved}/renamed.c`, "int probeValue(void) { return 61; }\n");
	put(`${moved}/main.ms`, "@include(\"./api.h\");\n@compile(\"./renamed.c\");\nextern function probeValue(): int32;\nconsole.log(probeValue());\n");
	need(build(moved, "renamed") == 0, "renamed build");
	record("renamed native source", "61", value(moved));

	const failed = fixture("failed compile", "@compile(\"./native.c\");", "int probeValue(void) { return 67; }\n");
	need(build(failed, "before-failure") == 0, "before failure");
	put(`${failed}/native.c`, "int probeValue(void) { this is not C; }\n");
	const firstFailure = build(failed, "compile-failure");
	const secondFailure = build(failed, "compile-failure-retry");
	recordTrue("failed compile rejects stale output", firstFailure != 0);
	recordTrue("failed compile remains invalidated", secondFailure != 0);
}

function runArgv(): void {
	const spaces = fixture("spaces", "@compile(\"./native.c\");", "int probeValue(void) { return 31; }\n");
	record("executable output path with spaces", "0", `${build(spaces, "output-spaces", "products with spaces/probe")}`);
	const archiveOutput = "products with spaces/libProbe.a";
	const archiveResult = build(spaces, "archive-output-spaces", archiveOutput, ["--app=staticlib"]);
	record("static archive output path with spaces", "0", `${archiveResult}`);
	if (archiveResult == 0) {
		const members = command(spaces, "archive-members", "ar", ["t", archiveOutput]);
		record("static archive retains spaced object path", "0", `${members.code}`);
	}

	const source = fixture("source path", "@compile(\"./native source.c\");", "int probeValue(void) { return 37; }\n", "", "native source.c");
	const sourceResult = build(source, "source-path");
	record("native source path with spaces", "0", `${sourceResult}`);
	if (sourceResult == 0) record("native source path executable", "37", value(source));

	const include = fixture("include path", "@compile(\"./native.c\");\n@passC(\"-I\\\"headers with spaces\\\"\");",
		"#include <value.h>\nint probeValue(void) { return VALUE; }\n");
	ensureDir(`${include}/headers with spaces`);
	put(`${include}/headers with spaces/value.h`, "#define VALUE 41\n");
	const includeResult = build(include, "include-path");
	record("native include path with spaces", "0", `${includeResult}`);
	if (includeResult == 0) record("native include path executable", "41", value(include));

	const quoted = fixture("quoted flag", "@compile(\"./native.c\");\n@passC(\"-DLABEL='\\\"a b\\\"'\");",
		"int probeValue(void) { return sizeof(LABEL); }\n");
	const quotedResult = build(quoted, "quoted-flag");
	record("quoted flag value", "0", `${quotedResult}`);
	if (quotedResult == 0) record("quoted flag value executable", "4", value(quoted));

	const leading = fixture("compiler words", "@compile(\"./native.c\");", "int probeValue(void) { return TOOL_VALUE; }\n");
	const ccWords = windows ? bundleClangWords().join(" ") : "clang";
	const firstWords = build(leading, "compiler-words", "probe", [], `${ccWords} -DTOOL_VALUE=71`);
	record("compiler command with leading arguments", "0", `${firstWords}`);
	if (firstWords == 0) record("compiler command leading argument reaches cc", "71", value(leading));
	const secondWords = build(leading, "compiler-words-changed", "probe", [], `${ccWords} -DTOOL_VALUE=73`);
	record("changed leading argument rebuilds", "0", `${secondWords}`);
	if (secondWords == 0) record("changed leading argument executable", "73", value(leading));
	const libWords = build(leading, "compiler-words-lib", "products/probeLib", ["--app=lib"], `${ccWords} -DTOOL_VALUE=79`);
	record("shared library with leading compiler arguments", "0", `${libWords}`);

	const response = fixture("response file", "@compile(\"./native.c\");", "int probeValue(void) { return 47; }\n");
	const flagPrefix = windows ? "--passL=-LC:/tmp/native-boundary-" : "--passL=-L/tmp/native-boundary-";
	const flagCount: int32 = windows ? 820 : 900;
	const longFlags: string[] = [];
	for (let i: int32 = 0; i < flagCount; i++) longFlags.push(flagPrefix + `${i}`.padStart(4, "0"));
	const responseResult = build(response, "response-file", "products with spaces/response probe", longFlags);
	record("response file preserves arguments", "0", `${responseResult}`);
	if (responseResult == 0) record("response file executable", "47", value(response, "products with spaces/response probe"));
}

function builtValue(dir: string, code: number): string {
	return code == 0 ? value(dir) : "build failed";
}

function comptimeRead(exported: string, name: string, file: string): string {
	return `import { readFile } from "std/fs";\n\n${exported}const ${name}: string = @comptime {\n\tconst r = readFile("${file}");\n\tif (!r.ok) return "missing";\n\treturn r.value;\n};\n`;
}

function comptimeFixture(dir: string): void {
	ensureDir(dir);
	put(`${dir}/build.ms`, "const config = {};\nexport default config;\n");
	put(`${dir}/lib.ms`, comptimeRead("export ", "SECOND", "second.txt"));
	put(`${dir}/main.ms`, `${comptimeRead("", "FIRST", "first.txt")}import { SECOND } from "./lib";\n\nconsole.log(FIRST + SECOND);\n`);
}

function runComptimeCache(): void {
	const reads = `${root}/comptime`;
	comptimeFixture(reads);
	put(`${reads}/first.txt`, "a");
	put(`${reads}/second.txt`, "b");
	need(build(reads, "baseline") == 0, "comptime baseline");
	need(value(reads) == "ab", "comptime baseline value");
	put(`${reads}/first.txt`, "c");
	record("compile-time read edit in the entry module", "cb", builtValue(reads, build(reads, "entry-read-change")));
	put(`${reads}/second.txt`, "d");
	record("compile-time read edit in an imported module", "cd", builtValue(reads, build(reads, "imported-read-change")));
	need(remove(`${reads}/first.txt`).ok, "remove first.txt");
	record("compile-time read of a removed file", "missingd", builtValue(reads, build(reads, "read-removed")));
	waitForNextSecond();
	need(build(reads, "read-removed-settled") == 0, "compile-time read of a removed file, settled build");
	record("compile-time read of a removed file with nothing changed answers before loading its module graph", "skipped", loadedGraph(reads, "read-removed-unchanged", []));
	put(`${reads}/first.txt`, "");
	record("compile-time read of a file created empty", "d", builtValue(reads, build(reads, "read-created-empty")));

	const meta = `${root}/comptime-meta`;
	ensureDir(meta);
	put(`${meta}/build.ms`, "const config = {};\nexport default config;\n");
	put(`${meta}/lib.ms`, "import { Node, NodeKind, readFile } from \"std/meta\";\n\nexport macro third(): Node {\n\treturn { kind: NodeKind.StringLiteral, line: 1, column: 1, value: readFile(\"third.txt\") };\n}\n");
	put(`${meta}/main.ms`, "import { readFile } from \"std/meta\";\nimport { third } from \"./lib\";\n\nconst FIRST: string = @comptime { return readFile(\"first.txt\"); };\n\nconsole.log(FIRST + third());\n");
	put(`${meta}/first.txt`, "a");
	put(`${meta}/third.txt`, "b");
	need(build(meta, "meta-baseline") == 0, "std/meta baseline");
	need(build(meta, "meta-unchanged") == 0, "std/meta unchanged rebuild");
	need(value(meta) == "ab", "std/meta baseline value");
	put(`${meta}/first.txt`, "c");
	record("std/meta readFile edit read by a compile-time block", "cb", builtValue(meta, build(meta, "meta-block-change")));
	put(`${meta}/third.txt`, "d");
	record("std/meta readFile edit read by a macro declared in another module", "cd", builtValue(meta, build(meta, "meta-macro-change")));

	const outside = `${root}/comptime-outside`;
	comptimeFixture(`${outside}/app`);
	put(`${outside}/first.txt`, "a");
	put(`${outside}/second.txt`, "b");
	const outsideArgs: string[] = ["build", "app/main.ms", `--output=probe`];
	if (!windows) outsideArgs.push("--cc=clang");
	need(command(outside, "outside-baseline", compiler, outsideArgs).code == 0, "outside baseline");
	need(value(outside) == "ab", "outside baseline value");
	put(`${outside}/first.txt`, "e");
	record("compile-time read edit with the build run outside the source directory", "eb", builtValue(outside, command(outside, "outside-change", compiler, outsideArgs).code));

	const host = `${root}/expansion`;
	ensureDir(`${host}/tool`);
	ensureDir(`${host}/pkg/src`);
	ensureDir(`${host}/app`);
	put(`${host}/app/build.ms`, "const config = {};\nexport default config;\n");
	put(`${host}/tool/text.ms`, "import { Node, NodeKind, stringValue, expansionFile } from \"std/meta\";\nimport { readFile } from \"std/fs\";\nimport { dirname, join } from \"std/fs/path\";\n\nexport macro includeText(p: Node): Node {\n\tconst r = readFile(join(dirname(expansionFile()), stringValue(p)));\n\treturn { kind: NodeKind.StringLiteral, line: p.line, column: p.column, value: r.ok ? r.value : \"missing\" };\n}\n");
	put(`${host}/pkg/src/greet.ms`, "import { includeText } from \"../../tool/text\";\n\nexport const GREETING: string = includeText(\"./greeting.txt\");\n");
	put(`${host}/pkg/src/greeting.txt`, "hi");
	put(`${host}/app/main.ms`, "import { expansionFile } from \"std/meta\";\nimport { GREETING } from \"../pkg/src/greet\";\n\nconst SELF: string = @comptime { return expansionFile(); };\nconsole.log(GREETING + \":\" + (SELF.endsWith(\"/app/main.ms\") ? \"self\" : SELF));\n");
	record("macro reads a file beside its expansion site", "hi:self", builtValue(`${host}/app`, build(`${host}/app`, "expansion-first")));
	put(`${host}/pkg/src/greeting.txt`, "yo");
	record("macro read beside its expansion site after an edit", "yo:self", builtValue(`${host}/app`, build(`${host}/app`, "expansion-change")));

	const proc = `${root}/comptime-process`;
	ensureDir(proc);
	put(`${proc}/build.ms`, "const config = {};\nexport default config;\n");
	put(`${proc}/main.ms`, "import { exec, platform } from \"std/process\";\n\nconst RAN: string = @comptime { const r = exec(platform == \"win32\" ? \"type ran.txt\" : \"cat ran.txt\"); if (r.ok) return r.value.trim(); return \"failed\"; };\nconsole.log(RAN);\n");
	put(`${proc}/ran.txt`, "a");
	need(build(proc, "process-baseline") == 0, "compile-time process baseline");
	need(value(proc) == "a", "compile-time process baseline value");
	put(`${proc}/ran.txt`, "b");
	record("compile-time process output after the file it reads changed", "b", builtValue(proc, build(proc, "process-change")));

	const vars = `${root}/comptime-env`;
	ensureDir(vars);
	put(`${vars}/build.ms`, "const config = {};\nexport default config;\n");
	put(`${vars}/main.ms`, "import { env } from \"std/process\";\n\nconst VAR: string = @comptime { return env.get(\"MSC_BOUNDARY_PROBE\"); };\nconsole.log(VAR);\n");
	need(env.set("MSC_BOUNDARY_PROBE", "x"), "set MSC_BOUNDARY_PROBE");
	record("compile-time env read", "x", builtValue(vars, build(vars, "env-first")));
	const builtStamp = changeStamp(`${vars}/probe`);
	need(build(vars, "env-unchanged") == 0, "compile-time env unchanged rebuild");
	record("compile-time env read with the value unchanged keeps the binary", builtStamp, changeStamp(`${vars}/probe`));
	need(env.set("MSC_BOUNDARY_PROBE", "y"), "reset MSC_BOUNDARY_PROBE");
	record("compile-time env read after the variable changed", "y", builtValue(vars, build(vars, "env-change")));
	need(env.delete("MSC_BOUNDARY_PROBE"), "unset MSC_BOUNDARY_PROBE");

	const branch = `${root}/define-branch`;
	ensureDir(branch);
	put(`${branch}/build.ms`, "const config = {};\nexport default config;\n");
	put(`${branch}/main.ms`, "when (tier == 2) {\n\tconsole.log(\"two\");\n} else {\n\tconsole.log(\"other\");\n}\n");
	need(build(branch, "branch-first", "probe", ["-d:tier=1"]) == 0, "define branch baseline");
	need(value(branch) == "other", "define branch baseline value");
	record("when branch after a -d: value change", "two", builtValue(branch, build(branch, "branch-change", "probe", ["-d:tier=2"])));

	const defines = `${root}/defines`;
	ensureDir(defines);
	put(`${defines}/build.ms`, "const config = {};\nexport default config;\n");
	put(`${defines}/main.ms`, "import { define } from \"std/meta\";\n\nconst OUT: string = @comptime { return define(\"probeOut\"); };\nwhen (tier == 2) {\n\tconsole.log(\"two:\" + OUT);\n} else {\n\tconsole.log(\"other:\" + OUT);\n}\n");
	record("build with -d:tier=1 -d:probeOut=x", "other:x", builtValue(defines, build(defines, "define-first", "probe", ["-d:tier=1", "-d:probeOut=x"])));
	record("build with -d:tier=2 -d:probeOut=x", "two:x", builtValue(defines, build(defines, "define-when-change", "probe", ["-d:tier=2", "-d:probeOut=x"])));
	record("build with -d:tier=2 -d:probeOut=y", "two:y", builtValue(defines, build(defines, "define-value-change", "probe", ["-d:tier=2", "-d:probeOut=y"])));
	record("build with -d:tier=2", "two:", builtValue(defines, build(defines, "define-removed", "probe", ["-d:tier=2"])));
}

function runLinkStore(): void {
	if (windows) return;
	const linked = fixture("link store", "@compile(\"./native.c\");", "int probeValue(void) { return 61; }\n");
	need(build(linked, "first") == 0, "link store first build");
	removeAll(`${linked}/out`);
	remove(`${linked}/probe`);
	const rebuilt = command(linked, "restored", "sh", ["-c", `"$0" build main.ms --cc=clang --output=probe --colors=off 2>&1`, compiler]);
	need(rebuilt.code == 0, "link store rebuild");
	recordTrue("a tree whose out/ is gone restores its linked image", rebuilt.stdout.includes("(link restored)"));
	record("the restored image runs", "61", value(linked));

	const named = fixture("link store flags", "", "int probeValue(void) { return 7; }\n");
	put(`${named}/build.ms`, "const config = { cc: { linkFlags: [\"libnative.a\"] } };\nexport default config;\n");
	for (const label of ["seven", "eight"]) {
		if (label == "eight") put(`${named}/native.c`, "int probeValue(void) { return 8; }\n");
		need(command(named, `cc-${label}`, "clang", ["-c", "native.c", "-o", "native.o"]).code == 0, `cc ${label}`);
		need(command(named, `ar-${label}`, "ar", ["rcs", "libnative.a", "native.o"]).code == 0, `ar ${label}`);
		removeAll(`${named}/out`);
		remove(`${named}/probe`);
		need(build(named, label) == 0, `link store flags ${label}`);
	}
	record("an archive named in linkFlags is part of the stored link", "8", value(named));
}

function runObjectStore(): void {
	const first = includedFixture("store first", "static inline int probeValue(void) { return 55; }\n");
	const second = includedFixture("store second", "static inline int probeValue(void) { return 55; }\n");
	waitForNextSecond();
	need(build(first, "first", "probe", ["--release"]) == 0, "store first build");
	need(build(second, "second", "probe", ["--release", "--verbose"]) == 0, "store second build");
	record("a fresh directory compiles only its own module in a release build", "1", recompiledObjects(second, "second"));
	record("a fresh directory build output", "55", value(second));
	need(build(first, "debug-first") == 0, "store debug first build");
	need(build(second, "debug-second", "probe", ["--verbose"]) == 0, "store debug second build");
	recordTrue("a fresh directory's debug build compiles the objects whose debug info names its directory", recompiledObjects(second, "debug-second") != "1");
	record("a fresh directory debug build output", "55", value(second));

	const edited = fixture("store header", "@compile(\"./native.c\");", "#include \"value.h\"\nint probeValue(void) { return VALUE; }\n", "#define VALUE 11\n");
	waitForNextSecond();
	need(build(edited, "baseline") == 0, "store header baseline");
	need(value(edited) == "11", "store header baseline value");
	removeAll(`${edited}/out`);
	need(build(edited, "stored", "probe", ["--verbose"]) == 0, "store header reuse");
	record("a stored object rebuilds nothing in its own directory", "0", recompiledObjects(edited, "stored"));
	removeAll(`${edited}/out`);
	put(`${edited}/value.h`, "#define VALUE 22\n");
	record("a stored object after its header changed", "22", builtValue(edited, build(edited, "header-change")));

	const shadowed = `${root}/store shadow`;
	ensureDir(`${shadowed}/inc1`);
	ensureDir(`${shadowed}/inc2`);
	put(`${shadowed}/build.ms`, "const config = {};\nexport default config;\n");
	put(`${shadowed}/api.h`, "int probeValue(void);\n");
	put(`${shadowed}/main.ms`, "@include(\"./api.h\");\n@compile(\"./native.c\");\nextern function probeValue(): int32;\nconsole.log(probeValue());\n");
	put(`${shadowed}/native.c`, "#include \"value.h\"\nint probeValue(void) { return VALUE; }\n");
	put(`${shadowed}/inc2/value.h`, "#define VALUE 11\n");
	const searched = ["--passC=-Iinc1 -Iinc2"];
	waitForNextSecond();
	need(build(shadowed, "baseline", "probe", searched) == 0, "store shadow baseline");
	need(value(shadowed) == "11", "store shadow baseline value");
	removeAll(`${shadowed}/out`);
	put(`${shadowed}/inc1/value.h`, "#define VALUE 33\n");
	record("a stored object after an earlier include dir gained its header", "33", builtValue(shadowed, build(shadowed, "shadow", "probe", searched)));

	const late = fixture("store appeared", "@compile(\"./native.c\");\n@passC(\"-I./inc\");", lateQuery("<late.h>"));
	ensureDir(`${late}/inc`);
	waitForNextSecond();
	need(build(late, "baseline") == 0, "store appeared baseline");
	need(value(late) == "11", "store appeared baseline value");
	removeAll(`${late}/out`);
	need(build(late, "stored", "probe", ["--verbose"]) == 0, "store appeared reuse");
	record("a stored object with an absent queried header rebuilds nothing", "0", recompiledObjects(late, "stored"));
	removeAll(`${late}/out`);
	put(`${late}/inc/late.h`, "#define VALUE 22\n");
		record("a stored object after a queried header appeared", "22", builtValue(late, build(late, "appeared")));
	runSearchChanges("store");

	const tool = fixture("store-toolchain", "@compile(\"./native.c\");", "int probeValue(void) { return TOOL_VALUE; }\n");
	const firstTool = writeWrapper(tool, 57);
	waitForNextSecond();
	need(build(tool, "first-toolchain", "probe", [], firstTool) == 0, "store first toolchain");
	need(value(tool) == "57", "store first toolchain value");
	removeAll(`${tool}/out`);
	const secondTool = writeWrapper(tool, 59);
	record("a stored object after the C compiler changed", "59", builtValue(tool, build(tool, "second-toolchain", "probe", [], secondTool)));
}

function pinnedRun(dir: string, exe: string): string {
	if (windows) {
		const script = `$p = Start-Process '${dir}/${exe}' -PassThru -NoNewWindow -RedirectStandardOutput '${dir}/pinned.out'; $p.ProcessorAffinity = 1; $null = $p.Handle; if (-not $p.WaitForExit(30000)) { $p.Kill(); 'TIMEOUT' } else { 'exit=' + $p.ExitCode }`;
		const r = execFileCapture("powershell", ["-NoProfile", "-Command", script]);
		const out = readFile(`${dir}/pinned.out`);
		return `${r.ok ? r.value.trim() : "powershell failed"} ${out.ok ? out.value.trim() : ""}`;
	}
	const r = execFileCapture("taskset", ["-c", "0", `${dir}/${exe}`]);
	return r.ok ? `exit=0 ${r.value.trim()}` : `exit=${r.error.exitCode} ${r.error.output.trim()}`;
}

function runSpawnDrain(): void {
	if (platform == "darwin") {
		console.log("skip spawn-drain: macOS has no CPU affinity to pin the run to one core");
		return;
	}
	const dir = `${root}/spawn-drain`;
	ensureDir(dir);
	put(`${dir}/build.ms`, "const config = {};\nexport default config;\n");
	put(`${dir}/main.ms`, "class A { name() { return \"A\"; } }\nclass B extends A { name() { return \"B\"; } }\nasync function main() {\n\tconsole.log(\"pre\");\n\tconst f = spawn(() => { return true ? new B() : new A(); });\n\tconst g: A = await f;\n\tconst x = spawn(() => 1);\n\tconst y = spawn(() => 2);\n\tconst s = (await x) + (await y);\n\tconst k = spawn(() => new B());\n\tconst h: A = await k;\n\tconsole.log(`post ${g.name()} ${s} ${h.name()}`);\n}\nmain();\n");
	need(build(dir, "spawn-drain", "probe.exe") == 0, "spawn-drain build");
	let complete = 0;
	let firstBad = "none";
	for (let i = 0; i < 10; i++) {
		const run = pinnedRun(dir, "probe.exe");
		if (run.startsWith("exit=0") && run.contains("post B 3 B")) complete = complete + 1;
		else if (firstBad == "none") firstBad = `run ${i}: ${run}`;
	}
	record(`pinned to one CPU, the exit drain waits for every spawned task (first bad: ${firstBad})`, "10", `${complete}`);
}

function runDirectivePaths(): void {
	const dup = `${root}/dedupe-directive`;
	ensureDir(dup);
	put(`${dup}/build.ms`, "const config = {};\nexport default config;\n");
	put(`${dup}/api.h`, "int probeValue(void);\n");
	put(`${dup}/api.c`, "int probeValue(void) { return 53; }\n");
	put(`${dup}/main.ms`, "@compile(\"./api.c\");\nimport { probeValue } from \"./api.h\";\nconsole.log(probeValue());\n");
	need(build(dup, "dedupe") == 0, "dedupe directive build");
	record("explicit @compile dedupes with header companion", "53", value(dup));

	const nested = `${root}/dedupe-nested`;
	ensureDir(`${nested}/sub`);
	put(`${nested}/build.ms`, "const config = {};\nexport default config;\n");
	put(`${nested}/sub/x.h`, "extern int xValue;\n");
	put(`${nested}/sub/x.c`, "int xValue = 59;\n");
	put(`${nested}/sub/lib.ms`, "export function readX(): number { return 0; }\n@compile(\"./x.c\");\n");
	put(`${nested}/main.ms`, "import { readX } from \"./sub/lib.ms\";\nimport { xValue } from \"./sub/x.h\";\nconsole.log(xValue);\n");
	need(build(nested, "dedupe-nested") == 0, "dedupe nested build");
	record("subdir module @compile dedupes with header companion", "59", value(nested));

	const abs = `${root}/link-absolute`;
	ensureDir(abs);
	put(`${abs}/build.ms`, "const config = {};\nexport default config;\n");
	put(`${abs}/api.h`, "int probeValue(void);\n");
	put(`${abs}/native.c`, "int probeValue(void) { return 61; }\n");
	need(command(abs, "cc-abs", "clang", ["-c", "native.c", "-o", "native.o"]).code == 0, "cc abs");
	need(command(abs, "ar-abs", "ar", ["rcs", "libnative.a", "native.o"]).code == 0, "ar abs");
	put(`${abs}/main.ms`, "import { probeValue } from \"./api.h\";\n@link(\"" + abs + "/libnative.a\");\nconsole.log(probeValue());\n");
	need(build(abs, "link-absolute") == 0, "link absolute build");
	record("@link with absolute archive path", "61", value(abs));

	const bare = fixture("user-bare-compile", "@compile(\"native.c\");", "int probeValue(void) { return 71; }\n");
	need(build(bare, "user-bare-compile") == 0, "user bare @compile build");
	record("a user module's bare @compile path still resolves in its project", "71", value(bare));

	supportTreeOverDecoy("std @compile", "runtime/core/system.c", "console.log(\"ab\".includes(\"b\"));\n", "true");
	supportTreeOverDecoy("platform runtime list", "runtime/promise/awaitGroup.c", "console.log(\"ab\".includes(\"b\"));\n", "true");
	supportTreeOverDecoy("std @passC -I", "vendor/mbedtls/tf-psa-crypto/drivers/builtin/include/mbedtls/private/bignum.h", "console.log((12345678901234567890n * 3n).toString());\n", "37037036703703703670");
}

function supportTreeOverDecoy(site: string, decoy: string, program: string, expected: string): void {
	const dir = `${root}/decoy-${decoy.split("/").join("-")}`;
	const slash = decoy.lastIndexOf("/");
	ensureDir(`${dir}/${decoy.slice(0, slash)}`);
	put(`${dir}/${decoy}`, "#error the cwd checkout's support tree was compiled\n");
	put(`${dir}/build.ms`, "const config = {};\nexport default config;\n");
	put(`${dir}/main.ms`, program);
	const code = build(dir, "decoy", "probe", ["--passC=-DMSC_SUPPORT_DECOY"]);
	record(`a ${site} path reads the support tree beside the compiler, not the cwd's ${decoy}`, expected, code == 0 ? value(dir) : `build exit ${code}`);
}

function runByteOrder(): void {
	const dir = `${root}/byte-order`;
	ensureDir(dir);
	put(`${dir}/probe.c`, "#include \"runtime/types.h\"\nint probe;\n");
	const support = cwd();
	const byTarget = (target: string): string => {
		const ran = command(dir, target, "clang", [`--target=${target}`, "-ffreestanding", "-fsyntax-only", `-I${support}`, "probe.c"]);
		const log = readFile(`${dir}/${target}.log`);
		const named = log.ok && log.value.indexOf("little-endian CPUs only", 0) >= 0;
		return ran.code == 0 ? "builds" : named ? "refused" : `exit ${ran.code}`;
	};
	record("a big-endian target is refused by the runtime with an error that names the byte order", "refused refused", `${byTarget("s390x-linux-gnu")} ${byTarget("powerpc64-linux-gnu")}`);
	record("little-endian targets build the runtime header", "builds builds builds", `${byTarget("x86_64-linux-gnu")} ${byTarget("aarch64-linux-gnu")} ${byTarget("wasm32-unknown-unknown")}`);
}

function runUpcastCast(): void {
	const dir = `${root}/upcast-cast`;
	ensureDir(dir);
	put(`${dir}/build.ms`, "const config = {};\nexport default config;\n");
	put(`${dir}/main.ms`, [
		"interface A { a: int32; }",
		"interface B extends A { b: int32; }",
		"interface C extends B { c: int32; }",
		"interface P { a: int32; }",
		"interface Q { a: int32; q: int32; }",
		"class Animal { legs: int32 = 4; legCount(): int32 { return this.legs; } }",
		"class Dog extends Animal { name: string = \"d\"; }",
		"function readA(x: A): int32 { return x.a; }",
		"function readMaybe(x: A | null): int32 { return x === null ? 0 : x.a; }",
		"function readP(p: P): int32 { return p.a; }",
		"function countLegs(x: Animal): int32 { return x.legs; }",
		"function deep(x: C): int32 { return readA(x); }",
		"function maybe(x: B): int32 { return readMaybe(x); }",
		"const c: C = { a: 1, b: 2, c: 3 };",
		"const q: Q = { a: 5, q: 6 };",
		"const dog = new Dog();",
		"function total(xs: Readonly<Span<uint64>>): uint64 { let t: uint64 = 0; for (let i = 0; i < xs.length; i++) t += xs[i]; return t; }",
		"function totalBytes(xs: Readonly<Span<uint8>>): uint64 { let t: uint64 = 0; for (let i = 0; i < xs.length; i++) t += xs[i]; return t; }",
		"function sumOf(p: Readonly<Ptr<uint64>>, n: int32): uint64 { return total(p[0..n]); }",
		"function sumBytes(p: Readonly<Ptr<uint8>>, n: int32): uint64 { return totalBytes(p[0..n]); }",
		"function slices(): string {",
		"\tconst words: uint64[] = [1, 2, 3];",
		"\tconst bytes: uint8[] = [1, 2, 3];",
		"\tconst wordsAt = (words as Span<uint64>) as Ptr<uint64>;",
		"\tconst bytesAt = (bytes as Span<uint8>) as Ptr<uint8>;",
		"\treturn `${sumOf(wordsAt as Readonly<Ptr<uint64>>, 3)} ${sumBytes(bytesAt as Readonly<Ptr<uint8>>, 3)}`;",
		"}",
		"console.log(`${deep(c)} ${maybe(c)} ${readP(q)} ${countLegs(dog)} ${dog.legCount()} ${slices()}`);",
		"",
	].join("\n"));
	need(build(dir, "upcast-cast", "probe", ["--passC=-Werror=incompatible-pointer-types"]) == 0, "upcast-cast build under -Werror=incompatible-pointer-types");
	record("a derived interface, a structural match and a class reach their base as a cast pointer, and a slice of a read-only pointer reaches its span as a cast pointer", "1 1 5 4 4 6 6", value(dir));
}

function runUnionCodecCast(): void {
	const dir = `${root}/union-codec-cast`;
	ensureDir(dir);
	put(`${dir}/build.ms`, "const config = {};\nexport default config;\n");
	put(`${dir}/main.ms`, [
		"enum Kind { Click, Key }",
		"interface Click { kind: Kind.Click; x: int32; }",
		"interface Key { kind: Kind.Key; code: int32; }",
		"type Event = Click | Key;",
		"interface Circle { shape: \"circle\"; r: int32; }",
		"interface Square { shape: \"square\"; side: int32; }",
		"type Shape = Circle | Square;",
		"function pick(n: int32): Event {",
		"\tconst v: Event = match (n) {",
		"\t\t1 => ({ kind: Kind.Click, x: n }),",
		"\t\t_ => ({ kind: Kind.Key, code: n }),",
		"\t};",
		"\treturn v;",
		"}",
		"function anon(n: int32): Click | Key {",
		"\tif (n > 0) return { kind: Kind.Click, x: n };",
		"\treturn { kind: Kind.Key, code: n };",
		"}",
		"function viaReturn(n: int32): Event { return anon(n); }",
		"function viaParam(e: Event): int32 { return e.kind == Kind.Key ? 1 : 0; }",
		"const fromCall: Event = anon(-1);",
		"const pushed: Event[] = [];",
		"pushed.push(anon(1));",
		"console.log(`${fromCall.kind == Kind.Key} ${viaReturn(1).kind == Kind.Click} ${viaParam(anon(-1))} ${pushed.length}`);",
		"const e = JSON.parse<Event>(JSON.stringify(pick(2)));",
		"const s = JSON.parse<Shape>(`{\"shape\":\"square\",\"side\":3}`);",
		"console.log(`${e.ok && e.value.kind == Kind.Key} ${s.ok && s.value.shape == \"square\"}`);",
		"",
	].join("\n"));
	need(build(dir, "union-codec-cast", "probe", ["--passC=-Werror=incompatible-pointer-types"]) == 0, "union-codec-cast build under -Werror=incompatible-pointer-types");
	record("a match, the JSON codec and an anonymous union store into a declared union alias through its own struct", "true true 1 1\ntrue true", value(dir));
}

function runPromiseOwnedResultCast(): void {
	const dir = `${root}/promise-owned-result-cast`;
	ensureDir(dir);
	put(`${dir}/build.ms`, "const config = {};\nexport default config;\n");
	put(`${dir}/main.ms`, [
		"interface Pt { x: int32; name: string; }",
		"const s = new Promise<string>((resolve) => { resolve(\"x\"); });",
		"const p = new Promise<Pt>((resolve) => { resolve({ x: 3, name: \"pt\" }); });",
		"const n = new Promise<int64>((resolve) => { resolve(41 as int64); });",
		"async function main(): Promise<void> {",
		"\tconst a = await s;",
		"\tconst b = await p;",
		"\tconst c = await n;",
		"\tconsole.log(`${a} ${b.x} ${b.name} ${c}`);",
		"}",
		"main();",
		"",
	].join("\n"));
	need(build(dir, "promise-owned-result-cast", "probe", ["--passC=-Werror=incompatible-pointer-types"]) == 0, "promise-owned-result-cast build under -Werror=incompatible-pointer-types");
	record("a string, a struct and an int64 promise complete through the owned-result helper without a pointer cast", "x 3 pt 41", value(dir));
}

function moduleNamesTree(parent: string): string {
	const app = `${parent}/app`;
	ensureDir(`${app}/sub`);
	ensureDir(`${parent}/shared`);
	put(`${app}/build.ms`, "const config = {};\nexport default config;\n");
	put(`${app}/lib.ms`, "export class Point {\n\tx: number = 1;\n}\nexport function make(): Point { return new Point(); }\n");
	put(`${app}/sub/lib.ms`, "export class Point {\n\tx: number = 2;\n}\nexport function make(): Point { return new Point(); }\n");
	put(`${parent}/shared/lib.ms`, "export function shared(): string { return \"three\"; }\n");
	put(`${app}/main.ms`, [
		"import { make } from \"./lib\";",
		"import { make as makeSub } from \"./sub/lib\";",
		"import { shared } from \"../shared/lib\";",
		"console.log(`${make().x.toString()} ${makeSub().x.toString()} ${shared()}`);",
		"",
	].join("\n"));
	return app;
}

function builtText(path: string): string {
	const r = readFile(path);
	need(r.ok, `read ${path}`);
	return r.ok ? r.value : "";
}

function runModuleNames(): void {
	const short = moduleNamesTree(`${root}/a`);
	const long = moduleNamesTree(`${root}/a-much-longer-directory-name`);
	need(command(short, "js-short", compiler, ["build", "--target=js", "--output=out.js", "main.ms"]).code == 0, "module-names short js build");
	need(command(long, "js-long", compiler, ["build", "--target=js", "--output=out.js", "main.ms"]).code == 0, "module-names long js build");
	const shortJs = builtText(`${short}/out.js`);
	recordTrue("one program builds to the same JS bytes in directories of different lengths", shortJs == builtText(`${long}/out.js`));
	recordTrue("the JS bundle names no directory of the build machine", shortJs.indexOf("msc45native45boundary", 0) < 0 && shortJs.indexOf("msc-native-boundary", 0) < 0);
	const ran = command(short, "js-run", "node", ["out.js"]);
	record("same-basename modules and a module outside the project keep their own names on JS", "1 2 three", ran.code == 0 ? ran.stdout.trim() : `exit ${ran.code}`);
	need(build(long, "c-long") == 0, "module-names c build");
	recordTrue("the C binary's symbols name no directory of the build machine", builtText(`${long}/${windows ? "probe.exe" : "probe"}`).indexOf("msc45native45boundary", 0) < 0);
	record("same-basename modules and a module outside the project keep their own names on C", "1 2 three", value(long));
	runGenericModuleNames();
}

function genericNamesTree(parent: string): string {
	const app = `${parent}/app`;
	ensureDir(app);
	put(`${app}/build.ms`, "const config = {};\nexport default config;\n");
	put(`${app}/lib.ms`, [
		"export class Box<T> {",
		"\titem: T;",
		"\tconstructor(item: T) { this.item = item; }",
		"\tget(): T { return this.item; }",
		"}",
		"export function first<T>(xs: T[]): T { return xs[0]; }",
		"",
	].join("\n"));
	put(`${app}/main.ms`, [
		"import { HashMap } from \"std/core/struct\";",
		"import { Box, first } from \"./lib\";",
		"class Node { v: number = 1; }",
		"const nodes: Node[] = [new Node(), new Node()];",
		"const popped = nodes.pop()!;",
		"const boxed = new Box<Node>(new Node());",
		"const head = first<Node>(nodes);",
		"const byName = new HashMap<string, Node>();",
		"byName.set(\"a\", head);",
		"console.log(`${popped.v} ${boxed.get().v} ${head.v} ${byName.size}`);",
		"",
	].join("\n"));
	return app;
}

function supportRootOf(binary: string): string {
	let dir = dirname(binary);
	for (let up = 0; up < 6; up += 1) {
		if (exists(`${dir}/std/core/system/index.ms`)) return dir;
		if (dirname(dir) == dir) break;
		dir = dirname(dir);
	}
	need(false, `find std above ${binary}`);
	return "";
}

function installedCompiler(at: string): string {
	ensureDir(at);
	const support = supportRootOf(compiler);
	need(command(at, "install-msc", "cp", [compiler, `${at}/msc`]).code == 0, `copy ${compiler} to ${at}`);
	need(command(at, "install-support", "cp", ["-R", `${support}/std`, `${support}/runtime`, at]).code == 0, `copy std and runtime to ${at}`);
	if (exists(`${support}/vendor`)) need(command(at, "install-vendor", "ln", ["-s", `${support}/vendor`, `${at}/vendor`]).code == 0, `link vendor in ${at}`);
	return `${at}/msc`;
}

function emittedC(app: string): string[] {
	const files = readDir(`${app}/out/debug`).filter((f: string): boolean => f.endsWith(".c"));
	files.sort();
	return files;
}

function runGenericModuleNames(): void {
	if (windows) {
		console.log("skip module-names install roots: the install copies use POSIX cp and ln");
		return;
	}
	const near = genericNamesTree(`${root}/g`);
	const far = genericNamesTree(`${root}/g-much-longer-work-directory/inner`);
	const nearMsc = installedCompiler(`${root}/install-a`);
	const farMsc = installedCompiler(`${root}/install-a-much-longer-name/inner`);
	for (const [app, msc] of [[near, nearMsc], [far, farMsc]]) {
		need(command(app, "generic-js", msc, ["build", "--target=js", "--output=out.js", "main.ms"]).code == 0, `module-names generic js build in ${app}`);
		need(command(app, "generic-c", msc, ["build", "main.ms", "--emit=c", "--trimpath"]).code == 0, `module-names generic c emit in ${app}`);
	}
	const nearJs = builtText(`${near}/out.js`);
	recordTrue("generic instances get the same JS names from two install and work roots", nearJs == builtText(`${far}/out.js`));
	const files = emittedC(near);
	record("both install and work roots emit the same C modules", files.join(","), emittedC(far).join(","));
	const differing = files.filter((f: string): boolean => builtText(`${near}/out/debug/${f}`) != builtText(`${far}/out/debug/${f}`));
	record("generic instances get the same C names from two install and work roots (differing modules)", "", differing.join(","));
	const mainC = files.filter((f: string): boolean => f.contains("mainOms")).map((f: string): string => builtText(`${near}/out/debug/${f}`)).join("");
	recordTrue("the C names a std, a user class and a user routine generic instance", mainC.contains("HashMap_") && mainC.contains("Box_") && mainC.contains("first_"));
	const ran = command(near, "generic-js-run", "node", ["out.js"]);
	record("the generic program runs on JS", "1 1 1 1", ran.code == 0 ? ran.stdout.trim() : `exit ${ran.code}`);
}

function toolPresent(exe: string): boolean {
	return execFileCapture(exe, ["--version"]).ok;
}

function runWasiPlatform(): void {
	if (!toolPresent("node")) {
		need(group != "wasi-platform", "wasi-platform requires node on PATH");
		console.log("skip wasi-platform: node is required on PATH");
		return;
	}
	const dir = `${root}/wasi-platform`;
	const fixtures = absolute("src/test/fixtures/wasiPlatform");
	ensureDir(dir);
	put(`${dir}/build.ms`, "const config = {};\nexport default config;\n");
	for (const name of [
		"minimal.ms",
		"console.ms",
		"hostCall.ms",
		"hostCall.h",
		"clock.ms",
		"bigint.ms",
		"run.cjs",
	]) {
		need(copyFile(`${fixtures}/${name}`, `${dir}/${name}`).ok, `copy WASI fixture ${name}`);
	}
	for (const name of ["minimal", "console", "hostCall", "clock", "bigint"]) {
		const built = command(dir, `build-${name}`, compiler, [
			"build",
			`${name}.ms`,
			"--os=wasm",
			`--output=${name}.wasm`,
		]);
		need(built.code == 0, `WASI ${name} build`);
	}
	const names = ["minimal", "console", "hostCall", "clock", "bigint"];
	const modes = ["plain", "plain", "host", "plain", "plain"];
	const expected = [
		"", "7", "host=7", "true true 59999997",
		"90741852963074185296 1aaaa884afcfef652f0f1b9694f6539850 919505\n4294967296 -2147483649 -9223372036854775808 1000000000000000000000 5\nMaximum BigInt size exceeded Maximum BigInt size exceeded",
	];
	for (let i = 0; i < names.length; i++) {
		const label = `run-${names[i]}-${modes[i]}`;
		const ran = command(dir, label, "node", ["run.cjs", `${names[i]}.wasm`, modes[i]]);
		record(`${label} exit`, "0", `${ran.code}`);
		record(label, expected[i], ran.stdout.trim());
	}
	if (toolPresent("emcc")) {
		const built = command(dir, "build-clock-emcc", compiler, ["build", "clock.ms", "--os=emcc", "--output=clockEmcc.js"]);
		need(built.code == 0, "emcc clock build");
		record("run-clock-emcc", "true true 59999997", command(dir, "run-clock-emcc", "node", ["clockEmcc.js"]).stdout.trim());
	}
}

function runEmccArgvFs(): void {
	if (!toolPresent("emcc") || !toolPresent("node")) {
		console.log("skip emcc-argv-fs: emcc and node are both required on PATH");
		return;
	}
	const dir = `${root}/emcc-argv-fs`;
	ensureDir(dir);
	put(`${dir}/build.ms`, "const config = {};\nexport default config;\n");
	put(`${dir}/main.ms`, [
		"import { readFile, writeFile, mkdir, exists, readDir, remove } from \"std/fs\";",
		"import { argv } from \"std/process\";",
		"const parts: string[] = [`argc=${argv.length - 1}`];",
		"for (let i = 1; i < argv.length; i++) parts.push(argv[i]);",
		"writeFile(\"note.txt\", \"kept\");",
		"const back = readFile(\"note.txt\");",
		"parts.push(back.ok ? back.value : \"read failed\");",
		"mkdir(\"sub\");",
		"writeFile(\"sub/inner.txt\", \"x\");",
		"parts.push(readDir(\"sub\").join(\",\"));",
		"remove(\"sub/inner.txt\");",
		"parts.push(`${exists(\"sub/inner.txt\")} ${exists(\"note.txt\")}`);",
		"console.log(parts.join(\"|\"));",
		"",
	].join("\n"));
	const built = command(dir, "emcc-argv-fs", compiler, ["build", "main.ms", "--os=emcc", "--passL=-sNODERAWFS=1", "--output=probe.js"]);
	need(built.code == 0, "emcc-argv-fs build");
	const none = command(dir, "emcc-argv-fs-none", "node", ["probe.js"]);
	record("an emcc program reads no arguments and uses the file system", "argc=0|kept|inner.txt|false true", none.stdout.trim());
	const two = command(dir, "emcc-argv-fs-two", "node", ["probe.js", "one", "two words"]);
	record("an emcc program receives its arguments in order", "argc=2|one|two words|kept|inner.txt|false true", two.stdout.trim());
}

function runEmccJspi(): void {
	if (!toolPresent("emcc") || !toolPresent("node")) {
		console.log("skip emcc-jspi: emcc and node are both required on PATH");
		return;
	}
	const dir = `${root}/emcc-jspi`;
	ensureDir(dir);
	put(`${dir}/build.ms`, "const config = {};\nexport default config;\n");
	put(`${dir}/spawnOnly.ms`, [
		"function sq(n: int32): int32 { return n * n; }",
		"async function settled(): Promise<int32> {",
		"\treturn await new Promise<int32>((resolve) => resolve(await spawn(() => sq(7))));",
		"}",
		"console.log(`${await settled()}`);",
		"",
	].join("\n"));
	put(`${dir}/timer.ms`, [
		"function waitSync(n: int32): int32 {",
		"\treturn await new Promise<int32>((resolve) => setTimeout(() => resolve(n), 5));",
		"}",
		"let total = 0;",
		"for (let i = 1; i <= 6; i++) total += waitSync(i);",
		"console.log(`total=${total}`);",
		"",
	].join("\n"));
	const plain = command(dir, "emcc-jspi-spawn", compiler, ["build", "spawnOnly.ms", "--os=emcc", "--output=spawnOnly.js"]);
	need(plain.code == 0, "emcc-jspi spawn-only build");
	const plainJs = readFile(`${dir}/spawnOnly.js`);
	recordTrue("an emcc program with no timer links no stack suspension", plainJs.ok && plainJs.value.indexOf("Suspending") < 0 && plainJs.value.indexOf("asyncify") < 0);
	record("an emcc program with no timer awaits a promise and a spawn", "49", command(dir, "emcc-jspi-spawn-run", "node", ["spawnOnly.js"]).stdout.trim());
	const timed = command(dir, "emcc-jspi-timer", compiler, ["build", "timer.ms", "--os=emcc", "--output=timer.js"]);
	need(timed.code == 0, "emcc-jspi timer build");
	const timedJs = readFile(`${dir}/timer.js`);
	recordTrue("an emcc program with a timer links JSPI", timedJs.ok && timedJs.value.indexOf("WebAssembly.Suspending") >= 0 && timedJs.value.indexOf("asyncify_start_unwind") < 0);
	const jspiByDefault = execFileCapture("node", ["-e", "process.exit(typeof WebAssembly.Suspending == 'function' ? 0 : 1)"]).ok;
	const nodeArgs = jspiByDefault ? ["timer.js"] : ["--experimental-wasm-jspi", "timer.js"];
	record("an emcc program waits on a timer from sync code", "total=21", command(dir, "emcc-jspi-timer-run", "node", nodeArgs).stdout.trim());
	put(`${dir}/rawSleep.ms`, "extern function msSleepMs(ms: int32): void;\nmsSleepMs(5);\nconsole.log(\"slept\");\n");
	const raw = command(dir, "emcc-jspi-raw", compiler, ["build", "rawSleep.ms", "--os=emcc", "--output=rawSleep.js"]);
	need(raw.code == 0, "emcc-jspi raw sleep build");
	const rawJs = readFile(`${dir}/rawSleep.js`);
	recordTrue("an emcc program that sleeps through a runtime extern links JSPI", rawJs.ok && rawJs.value.indexOf("WebAssembly.Suspending") >= 0);
	const rawArgs = jspiByDefault ? ["rawSleep.js"] : ["--experimental-wasm-jspi", "rawSleep.js"];
	record("an emcc program sleeps through a runtime extern", "slept", command(dir, "emcc-jspi-raw-run", "node", rawArgs).stdout.trim());
}

function runEmccWatchProcess(): void {
	if (!toolPresent("emcc") || !toolPresent("node")) {
		console.log("skip emcc-watch-process: emcc and node are both required on PATH");
		return;
	}
	const dir = `${root}/emcc-watch-process`;
	ensureDir(dir);
	put(`${dir}/build.ms`, "const config = {};\nexport default config;\n");
	put(`${dir}/main.ms`, [
		"import { watch } from \"std/fs/watch\";",
		"import { exec, execFileCapture } from \"std/process\";",
		"const w = watch(\".\", false);",
		"const e = exec(\"echo hi\");",
		"const f = execFileCapture(\"echo\", [\"hi\"]);",
		"console.log([",
		"\tw.ok ? \"watch ok\" : w.error.message,",
		"\te.ok ? `exec ${e.value.trim()}` : e.error.message,",
		"\tf.ok ? `execFile ${f.value.trim()}` : f.error.message,",
		"].join(\"|\"));",
		"",
	].join("\n"));
	const built = command(dir, "emcc-watch-process", compiler, ["build", "main.ms", "--os=emcc", "--passL=-sNODERAWFS=1", "--output=probe.js"]);
	need(built.code == 0, "emcc-watch-process build");
	const browser = command(dir, "emcc-watch-process-run", "node", ["probe.js"]);
	record(
		"an emcc program links watch and process spawn and each reports it is unsupported",
		"file watching has no backend for this platform yet|spawn failed: ENOSYS: process spawning is not supported on this target|spawnSync echo ENOSYS: process spawning is not supported on this target",
		browser.stdout.trim(),
	);
	const native = command(dir, "emcc-watch-process-native", compiler, ["build", "main.ms", "--output=native"]);
	need(native.code == 0, "emcc-watch-process native build");
	const ran = command(dir, "emcc-watch-process-native-run", `${dir}/native`, []);
	record("the same program on the host watches and spawns", "watch ok|exec hi|execFile hi", ran.stdout.trim());
}

function sdkPath(sdk: string): string {
	const r = execFileCapture("xcrun", ["--sdk", sdk, "--show-sdk-path"]);
	return r.ok ? r.value.trim() : "";
}

function bootedSimulator(): string {
	const r = execFileCapture("xcrun", ["simctl", "list", "devices", "booted"]);
	if (!r.ok) return "";
	for (const line of r.value.split("\n")) {
		const state = line.indexOf(" (Booted)");
		if (state < 0) continue;
		const open = line.lastIndexOf("(", state - 1);
		if (open >= 0) return line.slice(open + 1, state - 1);
	}
	return "";
}

function iosBuild(dir: string, label: string, target: string, sdk: string, output: string): number {
	const clang = execFileCapture("xcrun", ["--find", "clang"]);
	if (!clang.ok) {
		need(false, "xcrun --find clang");
		return -1;
	}
	const flags = `-target ${target} -isysroot ${sdk}`;
	return command(dir, label, compiler, ["build", "main.ms", "--os=ios", "--cpu=arm64", `--cc=${clang.value.trim()}`, `--passC=${flags}`, `--passL=${flags} ${dir}/host.c`, `--output=${output}`]).code;
}

const IOS_PROCESS_EXPECTED = "echo hi|path echo hi|cwd ok|path cwd ok|missing program not started 2|missing cwd not started 2|missing program without cwd not started 2|spawn cwd ok 0|spawnSync /bin/echo ENOENT|exec hi|true true";

function runIosProcess(): void {
	const device = platform == "darwin" ? sdkPath("iphoneos") : "";
	const simulator = platform == "darwin" ? sdkPath("iphonesimulator") : "";
	if (device == "" || simulator == "") {
		console.log("skip ios-process: xcrun with the iphoneos and iphonesimulator SDKs is required");
		return;
	}
	const dir = `${root}/ios-process`;
	ensureDir(dir);
	put(`${dir}/build.ms`, "const config = {};\nexport default config;\n");
	put(`${dir}/host.c`, "void MsMain(void);\nvoid msDrainUntilIdle(void);\nint main(void) { MsMain(); msDrainUntilIdle(); return 0; }\n");
	put(`${dir}/main.ms`, [
		"import { argv, cwd, env, exec, execFileResult, spawn, ChildStream, ExecFileResult } from \"std/process\";",
		"const here = argv[argv.length - 1];",
		"env.set(\"PATH\", \"/usr/bin:/bin\");",
		"function ran(label: string, r: ExecFileResult): string {",
		"\treturn r.started ? `${label} ${r.output.trim()}` : `${label} not started ${r.startErrno}`;",
		"}",
		"function inHere(label: string, r: ExecFileResult): string {",
		"\treturn r.started && r.output.trim().endsWith(\"/ios-process\") ? `${label} ok` : ran(label, r);",
		"}",
		"const child = spawn(\"/bin/pwd\", [\"-P\"], { cwd: here });",
		"let childText = \"\";",
		"if (child.ok) {",
		"\tconst out = child.value.read(ChildStream.Stdout, 5000);",
		"\tconst done = child.value.wait(5000);",
		"\tchildText = `spawn cwd ${out.ok && out.value.data.trim().endsWith(\"/ios-process\") ? \"ok\" : \"elsewhere\"} ${done.ok ? done.value.code : -1}`;",
		"} else childText = child.error.message;",
		"const childMissing = spawn(\"/bin/echo\", [\"hi\"], { cwd: `${here}/no-such-dir` });",
		"const shell = exec(\"echo hi\");",
		"console.log([",
		"\tran(\"echo\", execFileResult(\"/bin/echo\", [\"hi\"])),",
		"\tran(\"path echo\", execFileResult(\"echo\", [\"hi\"])),",
		"\tinHere(\"cwd\", execFileResult(\"/bin/pwd\", [\"-P\"], here)),",
		"\tinHere(\"path cwd\", execFileResult(\"pwd\", [\"-P\"], here)),",
		"\tran(\"missing program\", execFileResult(\"/no/such/program\", [], here)),",
		"\tran(\"missing cwd\", execFileResult(\"/bin/echo\", [\"hi\"], `${here}/no-such-dir`)),",
		"\tran(\"missing program without cwd\", execFileResult(\"/no/such/program\", [])),",
		"\tchildText,",
		"\tchildMissing.ok ? \"spawn missing cwd started\" : childMissing.error.message,",
		"\tshell.ok ? `exec ${shell.value.trim()}` : shell.error.message,",
		"\t`${cwd() != \"\"} ${env.get(\"HOME\") != \"\"}`,",
		"].join(\"|\"));",
		"",
	].join("\n"));
	record("an iOS device program that spawns, with and without a cwd, builds", "0", `${iosBuild(dir, "ios-device", "arm64-apple-ios15.0", device, "device")}`);
	record("the same program builds for the iOS simulator", "0", `${iosBuild(dir, "ios-simulator", "arm64-apple-ios15.0-simulator", simulator, "simulator")}`);
	const booted = bootedSimulator();
	if (booted == "") {
		console.log("skip ios-process simulator run: no booted simulator (xcrun simctl boot <device>)");
	} else {
		const ran = command(dir, "ios-simulator-run", "xcrun", ["simctl", "spawn", booted, `${dir}/simulator`, dir]);
		record("on the iOS simulator a spawn runs in its cwd and a missing program or cwd reports its errno", IOS_PROCESS_EXPECTED, ran.stdout.trim());
	}
	need(command(dir, "ios-process-native", compiler, ["build", "main.ms", "--cc=clang", "--output=native"]).code == 0, "ios-process native build");
	record("the same program on macOS through posix_spawn", IOS_PROCESS_EXPECTED, command(dir, "ios-process-native-run", `${dir}/native`, [dir]).stdout.trim());
	need(command(dir, "ios-process-fork", compiler, ["build", "main.ms", "--cc=clang", "-d:testSpawnFork", "--output=fork"]).code == 0, "ios-process fork-shim build");
	record("the same program on macOS through the fork shim iOS uses for a cwd", IOS_PROCESS_EXPECTED, command(dir, "ios-process-fork-run", `${dir}/fork`, [dir]).stdout.trim());
}

function flowRow(rows: string, flow: string, metric: string): number {
	for (const line of rows.split("\n")) {
		const cols = line.split("\t");
		if (cols.length == 4 && cols[0] == "msc" && cols[1] == flow && cols[2] == metric) return parseFloat(cols[3]);
	}
	return -1;
}

function runFlows(): void {
	const dir = `${root}/flows`;
	ensureDir(dir);
	put(`${dir}/main.ms`, "console.log(1 + 2);\n");
	const rowsFile = `${dir}/flows.tsv`;
	env.set("MSC_FLOWS", rowsFile);
	const built = command(dir, "flows-build", compiler, ["build", "main.ms", "--emit=c", "--output=out"]);
	env.delete("MSC_FLOWS");
	need(built.code == 0, "flows build");
	const read = readFile(rowsFile);
	const rows = read.ok ? read.value : "";
	let passMs: number = 0;
	for (const line of rows.split("\n")) {
		const cols = line.split("\t");
		if (cols.length == 4 && cols[1].startsWith("pass.") && cols[2] == "ms") passMs = passMs + parseFloat(cols[3]);
	}
	recordTrue("MSC_FLOWS writes the total, setup, phase A and emit rows of a build", flowRow(rows, "total", "ms") > 0 && flowRow(rows, "phase.setup", "ms") > 0 && flowRow(rows, "phase.A", "ms") > 0 && flowRow(rows, "emit.module", "ms") > 0);
	recordTrue("the pass rows of a build fit inside its phase A", passMs > 0 && passMs <= flowRow(rows, "phase.A", "ms"));
	record("a build lowers each module once under a2.xform", "true", `${flowRow(rows, "a2.xform", "count") > 0}`);
	put(`${dir}/check.ms`, "test \"sum\" { assert 1 + 2 == 3; }\n");
	const testRowsFile = `${dir}/test-flows.tsv`;
	env.set("MSC_FLOWS", testRowsFile);
	const tested = command(dir, "flows-test", compiler, ["test", "check.ms"]);
	env.delete("MSC_FLOWS");
	need(tested.code == 0, "flows test");
	const testRead = readFile(testRowsFile);
	const testRows = testRead.ok ? testRead.value : "";
	recordTrue("MSC_FLOWS splits a test run into graph, phase A, cc, link and the run of the test binary", flowRow(testRows, "phase.graph", "ms") > 0 && flowRow(testRows, "phase.A", "ms") > 0 && flowRow(testRows, "cc", "count") > 0 && flowRow(testRows, "phase.link", "ms") > 0 && flowRow(testRows, "test.run", "ms") > 0 && flowRow(testRows, "total", "ms") >= flowRow(testRows, "test.run", "ms"));
}

function runTestReport(): void {
	const dir = `${root}/test-report`;
	ensureDir(dir);
	put(
		`${dir}/report.ms`,
		"test \"message\" { const text = \"m\".repeat(1500) + \"END\"; assert 1 == 2, text; }\n",
	);
	const ran = command(dir, "report", compiler, ["test", "--tests-in-dir", "report.ms"]);
	recordTrue(
		"a failed test shows its whole message",
		ran.code == 1 && ran.stdout.includes(`AssertionError: ${"m".repeat(1500)}END`),
	);
}

function runTestTiming(): void {
	const dir = `${root}/test-timing`;
	ensureDir(dir);
	put(
		`${dir}/timing.ms`,
		"import { argv } from \"std/process\";\n" +
		"import { writeStderr } from \"std/io\";\n" +
		"test \"a\\tline\\n\\u00e9" + "x".repeat(8192) + "\" { assert argv.length == 1; }\n" +
		"test \"\" { writeStderr(\"ct 42\\n\"); assert true; }\n" +
		"test \"failure stays named\" { assert false; }\n",
	);
	const plain = command(
		dir,
		"plain",
		compiler,
		["test", "--tests-in-dir", "timing.ms"],
	);
	const timed = command(
		dir,
		"timed",
		"sh",
		[
			"-c", "exec \"$@\" 2>&1", "test-timing", compiler,
			"test", "--tests-in-dir", "--time", "timing.ms",
		],
	);
	recordTrue(
		"plain tests keep results without timing records",
		plain.code == 1 && plain.stdout.includes("2 passed") &&
		plain.stdout.includes("1 failed") && plain.stdout.includes("failure stays named") &&
		!plain.stdout.includes("TESTTIME\t"),
	);
	recordTrue(
		"timed tests keep argv, counts and named failures",
		timed.code == 1 && timed.stdout.includes("2 passed") &&
		timed.stdout.includes("1 failed") && timed.stdout.includes("failure stays named"),
	);
	const rows = timed.stdout.split("\n")
		.filter((line: string): boolean => line.startsWith("TESTTIME\t"));
	record("--time records every native test case", "3", `${rows.length}`);
	let valid = true;
	let escaped = false;
	let empty = false;
	for (let i = 0; i < rows.length; i++) {
		const cols = rows[i].split("\t");
		if (cols.length != 5) {
			valid = false;
			continue;
		}
		valid = valid && parseFloat(cols[1]) >= 0 && cols[2] == `${i}` &&
			cols[3].endsWith("74696d696e672e6d73") && !rows[i].includes("timing.ms");
		if (cols[2] == "0") escaped = cols[4] == "61096c696e650ac3a9" + "78".repeat(8192);
		if (cols[2] == "1") empty = cols[4] == "";
	}
	recordTrue(
		"long timing records survive later stderr with escaped and empty identities",
		valid && escaped && empty,
	);
}

function runTestScope(): void {
	const dir = `${root}/test-scope`;
	ensureDir(`${dir}/app`);
	ensureDir(`${dir}/lib`);
	const badTest = "test \"refused\" { const s: string = 1; }\n";
	const half = "export function half(x: int32): int32 { return x - 2; }\n";
	put(`${dir}/build.ms`, "const config = {};\nexport default config;\n");
	put(`${dir}/lib/twice.ms`, `export function twice(x: int32): int32 { return x * 2; }\n${badTest}`);
	put(`${dir}/app/half.ms`, half);
	put(`${dir}/app/main.ms`, "import { twice } from \"../lib/twice\";\nimport { half } from \"./half\";\ntest \"app\" { assert twice(half(4)) == 4; }\n");
	record("a module outside --tests-in-dir does not check its test blocks", "0", `${command(dir, "scope-dir", compiler, ["test", "app/main.ms", "--tests-in-dir"]).code}`);
	recordTrue("without --tests-in-dir an imported module of the entry's package checks its test blocks", command(dir, "scope-all", compiler, ["test", "app/main.ms"]).code != 0);
	recordTrue("the tested module's own test blocks are checked", command(dir, "scope-lib", compiler, ["test", "lib/twice.ms", "--tests-in-dir"]).code != 0);
	put(`${dir}/app/half.ms`, `${half}${badTest}`);
	const shard0 = command(dir, "scope-shard0", compiler, ["test", "app/main.ms", "--tests-in-dir", "--tests-shard=0/2"]).code == 0;
	const shard1 = command(dir, "scope-shard1", compiler, ["test", "app/main.ms", "--tests-in-dir", "--tests-shard=1/2"]).code == 0;
	recordTrue("only the shard that tests a module checks its test blocks", shard0 != shard1);
}

function runTestDynamicImport(): void {
	const dir = `${root}/test-dynamic-import`;
	ensureDir(`${dir}/app`);
	ensureDir(`${dir}/lib`);
	const counted = "let inits = 0;\ninits = inits + 1;\nexport function g(): int32 { return inits * 10 + 2; }\n";
	put(`${dir}/lib/late.ms`, counted);
	put(`${dir}/app/near.ms`, counted);
	put(`${dir}/app/main.ms`, "test \"far\" { const m = await import(\"../lib/late\"); assert m.g() == 12; }\ntest \"near\" { const m = await import(\"./near\"); assert m.g() == 12; }\n");
	const inDir = command(dir, "dynamic-in-dir", compiler, ["test", "app/main.ms", "--tests-in-dir"]);
	recordTrue("a test awaits import() of an untested module, which runs its body once", inDir.code == 0 && inDir.stdout.includes("2 passed"));
	const all = command(dir, "dynamic-all", compiler, ["test", "app/main.ms"]);
	recordTrue("a test awaits import() of modules whose own tests run, initialized once before the tests", all.code == 0 && all.stdout.includes("app/main.ms (2)"));
}

function runSupportAlias(): void {
	if (windows) return;
	const dir = `${root}/support-alias`;
	const support = supportRootOf(realpath(compiler));
	ensureDir(`${dir}/tc`);
	ensureDir(`${dir}/app`);
	need(copyFile(compiler, `${dir}/tc/msc`).ok && chmod(`${dir}/tc/msc`, 493).ok, "toolchain binary");
	for (const tree of ["std", "runtime", "src", "vendor"]) {
		need(command(dir, `link-${tree}`, "ln", ["-s", `${support}/${tree}`, `${dir}/tc/${tree}`]).code == 0, `link ${tree}`);
	}
	const spellings = [
		["physical", `import { msStringFromCStr } from "${support}/runtime/core/string.h";`],
		["toolchain", `import { msStringFromCStr } from "${dir}/tc/runtime/core/string.h";`],
		["directive", `@compile("${support}/runtime/drc.c");`],
	];
	for (const spelling of spellings) {
		put(`${dir}/app/${spelling[0]}.ms`, `${spelling[1]}\nconst seven: int32 = 7;\nconsole.log(seven);\n`);
		const built = command(`${dir}/app`, `alias-${spelling[0]}`, `${dir}/tc/msc`, ["run", `${spelling[0]}.ms`]);
		record(`a support C file reached by its ${spelling[0]} spelling through a linked toolchain links once`, "0 7", `${built.code} ${built.stdout.trim()}`);
	}
}

function runWindowsCross(): void {
	const dir = `${root}/windows-cross`;
	ensureDir(dir);
	put(`${dir}/build.ms`, "const config = {};\nexport default config;\n");
	put(`${dir}/main.ms`, "console.log(Math.random() < 1);\n");
	record("a std extern from a libc header builds for --os=windows", "0", `${command(dir, "windows-cross", compiler, ["build", "main.ms", "--os=windows", "--output=main.exe"]).code}`);
}

function sameBytes(dir: string, a: string, b: string): boolean {
	return execFileCapture("cmp", [a, b], dir).ok;
}

function testBinaryIn(dir: string): string {
	for (const name of readDir(`${dir}/out/debug`)) {
		if (name.startsWith("_test_check_") && !name.endsWith("_link.rsp") && !name.endsWith("/")) return `${dir}/out/debug/${name}`;
	}
	return "";
}

function runReproducibleLink(): void {
	if (windows) return;
	const dir = `${root}/reproducible-link`;
	ensureDir(dir);
	put(`${dir}/check.ms`, "test \"sum\" { assert 1 + 2 == 3; }\n");
	need(command(dir, "repro-test1", compiler, ["test", "check.ms"]).code == 0, "first test run");
	const bin = testBinaryIn(dir);
	need(bin != "" && copyFile(bin, `${dir}/first.bin`).ok, "first test binary");
	need(command(dir, "repro-test2", compiler, ["test", "check.ms"]).code == 0, "second test run");
	recordTrue("an unchanged test source links to a byte-identical test binary", sameBytes(dir, `${dir}/first.bin`, bin));
	put(`${dir}/main.ms`, "console.log(1 + 2);\n");
	need(command(dir, "repro-build1", compiler, ["build", "main.ms", "--output=app"]).code == 0, "first build");
	need(copyFile(`${dir}/app`, `${dir}/app.first`).ok, "first build output");
	need(command(dir, "repro-build2", compiler, ["build", "main.ms", "--output=app"]).code == 0, "second build");
	recordTrue("an unchanged program builds to a byte-identical binary", sameBytes(dir, `${dir}/app.first`, `${dir}/app`));
}

if (group == "cache-preservation" || group == "all") runCachePreservation();
for (const mode of cacheRootPathGroups) {
	if (group == mode || group == "all") runCacheRootPaths(mode);
}
for (const mode of cacheRootSharingGroups) {
	if (group == mode || group == "all") runCacheRootSharing(mode);
}
if (group == "cache-roots-refuse-args" || group == "all") runCacheRootArgumentRefusals();
if (group == "cache-roots-refuse-config" || group == "all") runCacheRootConfigRefusals(false);
if (group == "cache-roots-refuse-hidden" || group == "all") runCacheRootConfigRefusals(true);
if (group == "cache-local-preservation" || group == "all") runCacheLocalPreservation();
if (group == "cache-symlink" || group == "all") runCacheSymlink();
if (group == "cache-shared-source" || group == "all") runCacheSharedSource();
if (group == "cache-roots-native-build" || group == "all") runCacheRootNative(false);
if (group == "cache-roots-native-test" || group == "all") runCacheRootNative(true);
if (group == "argv" || group == "all") runArgv();
if (group == "reproducible-link" || group == "all") runReproducibleLink();
if (group == "test-scope" || group == "all") runTestScope();
if (group == "test-dynamic-import" || group == "all") runTestDynamicImport();
if (group == "support-alias" || group == "all") runSupportAlias();
if (group == "compile-cache" || group == "all") runCompileCache();
if (group == "link-cache" || group == "all") runLinkCache();
if (group == "link-store" || group == "all") runLinkStore();
if (group == "manual-cross-module-throw" || group == "all") {
	runManualCrossModuleThrow();
	runManualReadonlyArrayConst();
	runManualClosureEquality();
	runManualHostedRuntime();
}
if (group == "run-cache" || group == "all") runRunCache();
if (group == "audit" || group == "all") runAudit();
if (group == "comptime-cache" || group == "all") runComptimeCache();
if (group == "object-store" || group == "all") runObjectStore();
if (group == "project-cache" || group == "all") {
	runProjectCache();
	runRecordSkip();
}
if (group == "directive-paths" || group == "all") runDirectivePaths();
if (group == "spawn-drain" || group == "all") runSpawnDrain();
if (group == "byte-order" || group == "all") runByteOrder();
if (group == "upcast-cast" || group == "all") {
	runUpcastCast();
	runUnionCodecCast();
	runPromiseOwnedResultCast();
}
if (group == "emcc-argv-fs" || group == "all") runEmccArgvFs();
if (group == "emcc-watch-process" || group == "all") runEmccWatchProcess();
if (group == "emcc-jspi" || group == "all") runEmccJspi();
if (group == "module-names" || group == "all") runModuleNames();
if (group == "wasi-platform" || group == "all") runWasiPlatform();
if (group == "ios-process" || group == "all") runIosProcess();
if (group == "windows-cross" || group == "all") runWindowsCross();
if (group == "flows" || group == "all") runFlows();
if (group == "test-timing" || group == "all") runTestTiming();
if (group == "test-report" || group == "all") runTestReport();

let failures = 0;
console.log(`root ${root}`);
for (const r of results) {
	const pass = r.expected == r.actual;
	if (!pass) failures = failures + 1;
	console.log(`${pass ? "pass" : "FAIL"}  ${r.name}  expected=${r.expected} actual=${r.actual}`);
}
if (failures == 0 && env.get("MSC_BOUNDARY_KEEP_ROOT") == "") removeAll(root);
exit(failures == 0 ? 0 : 1);
