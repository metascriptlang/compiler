import {
	executable, Executable, ExecutableOptions, LtoMode, Optimize, option,
	systemCommand,
} from "std/build";
import { repoPath } from "./paths";

export const optimize = Optimize.ReleaseFast;
const candidateLto = option(
	"candidateLto",
	"1 links msc and its stages with the mode's default LTO, as the land gate's candidate is linked; 0 links without",
	0,
);

function builtBy(compiler: Executable | null): Executable {
	const options: ExecutableOptions = { entry: repoPath("src/index.ms"), optimize };
	if (candidateLto == 0) options.lto = LtoMode.None;
	if (compiler != null) options.compiler = compiler;
	return executable(options);
}

export const msc = builtBy(null);
export const stage2 = builtBy(msc);
export const stage3 = builtBy(stage2);
export const fixpoint = systemCommand(["cmp", stage2, stage3], { expectExitCode: 0 });
