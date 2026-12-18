import {
	Arg,
	Command,
	Executable,
	ExecutableOptions,
	LtoMode,
	Optimize,
	executable,
	option,
	systemCommand,
} from "std/build";
import { roomOverTheMeasuredPeak } from "../gate/lanes";
import { repoPath, treeLibDir } from "./paths";

export const optimize = Optimize.ReleaseFast;
const candidateLto = option(
	"candidateLto",
	"1 uses the land gate's default LTO for all stages; 0 links without LTO",
	0,
);

function builtBy(compiler: Executable | null): Executable {
	const options: ExecutableOptions = {
		entry: repoPath("src/index.ms"),
		optimize,
		trimpath: true,
		maxRss: roomOverTheMeasuredPeak("compiler"),
	};
	if (candidateLto == 0) options.lto = LtoMode.None;
	if (compiler != null) options.compiler = compiler;
	return executable(options);
}

export const msc = builtBy(null);
export const stage2 = builtBy(msc);
export const stage3 = builtBy(stage2);
const bootstrapChecker = executable({
	entry: repoPath("tools/build/bootstrapCheck.ms"),
	trimpath: true,
});

export function compareCompilers(left: Arg, right: Arg): Command {
	return systemCommand(
		[bootstrapChecker, "--compare", left, right],
		{ expectExitCode: 0 },
	);
}

export const fixpoint = compareCompilers(stage2, stage3);

export function nextGeneration(compiler: Executable): Arg[] {
	const command: Arg[] = [compiler, "build", repoPath("src/index.ms"), "--danger", "--trimpath"];
	if (candidateLto == 0) command.push("--lto=off");
	return command;
}

function addPrefixed(command: Command, prefix: string, arg: Arg): void {
	if (typeof arg == "string") command.addArgs([`${prefix}${arg}`]);
	else if (arg instanceof Executable) command.addPrefixedArtifactArg(prefix, arg);
	else command.addPrefixedFileArg(prefix, arg);
}

export function bootstrapCommand(
	generations: Arg[],
	next: Arg[],
	timeoutMs: float64,
	runName: string,
	checker: Executable = bootstrapChecker,
): Command {
	const env: Record<string, Arg> = { MSC_LIB_DIR: treeLibDir };
	if (runName != "") env.set("LANE_RUN", runName);
	const check = systemCommand([checker], {
		env,
		description: "lane build",
		timeout: timeoutMs,
		maxRss: roomOverTheMeasuredPeak("build"),
		expectExitCode: 0,
	});
	for (const arg of next) addPrefixed(check, "--next=", arg);
	for (const generation of generations) addPrefixed(check, "", generation);
	return check;
}
