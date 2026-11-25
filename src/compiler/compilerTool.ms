import { execFile } from "std/process";
import { writeStderr } from "std/io";
import { CliOptions, CC_PREPARED, MODE_RELEASE } from "./options";
import { resolveCC, requirePreparedToolchain, bundledNativeTool } from "./toolchain";
import { compilerCommand } from "./cc";
import { splitCcFlags } from "../utils/commandLine";
import { stampMemoRoot } from "../utils/cachePaths";

const STOPS_BEFORE_LINK = ["-c", "-S", "-E", "-fsyntax-only", "-M", "-MM"];

function namesOwnTarget(arg: string): boolean {
	return arg == "-target" || arg == "--target" || arg.startsWith("--target=") || arg.startsWith("-target=");
}

// The bundle's config already names the target and its sysroot; link flags are left out of a call that stops
// before the link, where clang reports each as an unused argument.
export function compilerToolArgs(config: string[], compile: string, link: string, user: string[]): Result<string[], string> {
	for (const arg of user) {
		if (namesOwnTarget(arg)) return Result.err(`'${arg}': msc names the target with --os, --cpu and --abi, and the prepared bundle supplies its triple`);
	}
	const args = config.slice(0);
	for (const flag of try splitCcFlags(compile)) args.push(flag);
	for (const arg of user) args.push(arg);
	if (user.some((arg) => STOPS_BEFORE_LINK.includes(arg))) return Result.ok(args);
	for (const flag of try splitCcFlags(link)) args.push(flag);
	return Result.ok(args);
}

test "a compiler call takes the bundle's config, the target flags, then the caller's arguments" {
	const linked = compilerToolArgs(["--no-default-config", "--config=/b/t.cfg"], "-isysroot /sdk", "--ld-path=/b/ld -Wl,-L/usr/lib", ["a.c", "-o", "a"]);
	assert linked.ok && linked.value.join(" ") == "--no-default-config --config=/b/t.cfg -isysroot /sdk a.c -o a --ld-path=/b/ld -Wl,-L/usr/lib";
	for (const stop of ["-c", "-S", "-E", "-fsyntax-only"]) {
		const object = compilerToolArgs(["--config=/b/t.cfg"], "-isysroot /sdk", "--ld-path=/b/ld", [stop, "a.c"]);
		assert object.ok && object.value.join(" ") == `--config=/b/t.cfg -isysroot /sdk ${stop} a.c`;
	}
}

test "a compiler call that names its own target is refused with msc's target options" {
	for (const own of [["-target", "x86_64-windows-gnu"], ["--target=aarch64-linux-gnu"], ["--target", "wasm32-wasi"]]) {
		const refused = compilerToolArgs([], "", "", own.concat(["-c", "a.c"]));
		assert !refused.ok && refused.error.contains("--os, --cpu and --abi");
	}
}

function fail(message: string): int32 {
	writeStderr(`error: ${message}\n`);
	return 1;
}

export function cmdCompilerTool(opts: CliOptions): int32 {
	const tool = opts.command;
	opts.mode = MODE_RELEASE;
	resolveCC(opts, stampMemoRoot());
	if (opts.ccCompiler != CC_PREPARED) return fail(`msc ${tool} runs the prepared toolchain bundle, which does not build --os=${opts.targetOs}`);
	requirePreparedToolchain();
	if (tool == "ar") {
		const ar = bundledNativeTool("llvm-ar");
		if (ar == "") return fail("the prepared toolchain bundle ships no llvm-ar");
		return execFile(ar, opts.extraArgs) as int32;
	}
	const command = compilerCommand(CC_PREPARED, opts.ccBinary, tool == "c++");
	if (!command.ok) return fail(command.error.message);
	const args = compilerToolArgs(command.value.args, opts.passC, opts.passL, opts.extraArgs);
	if (!args.ok) return fail(args.error);
	return execFile(command.value.path, args.value) as int32;
}
