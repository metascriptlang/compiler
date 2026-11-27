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
import { repoPath } from "./paths";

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
});

export function compareCompilers(left: Arg, right: Arg): Command {
	return systemCommand(
		[bootstrapChecker, "--compare", left, right],
		{ expectExitCode: 0 },
	);
}

export const fixpoint = compareCompilers(stage2, stage3);

export function bootstrapCommand(
	generations: Arg[],
	timeoutMs: float64,
	runName: string,
	checker: Executable = bootstrapChecker,
): Command {
	const args: Arg[] = [checker];
	const env: Record<string, Arg> = {};
	if (runName != "") env.set("LANE_RUN", runName);
	return systemCommand(args.concat(generations), {
		env,
		description: "lane build",
		timeout: timeoutMs,
		expectExitCode: 0,
	});
}
