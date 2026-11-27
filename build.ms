import { executable, path, systemCommand, updateSourceFiles } from "std/build";
import { msc, optimize } from "./tools/build/compiler";
import { addGateLanes } from "./tools/build/gateLanes";
import {
	lanes as laneLogs,
	validateLaneSelection,
} from "./tools/build/laneGraph";
import { makeReruns } from "./tools/build/reruns";
import { addSolanaLanes } from "./tools/build/solana";
import { addToolChecks } from "./tools/build/toolChecks";

export { msc, stage2, stage3, fixpoint } from "./tools/build/compiler";
export {
	test,
	suite,
	tests,
	corpusRunner,
	corpus,
	guard,
	fmt,
	lsp,
} from "./tools/build/tests";
export default msc;

const tables = systemCommand(["node", "tools/genStringCaseTables.mjs"], {
	inputs: [path("tools/genStringCaseTables.mjs")],
});
export const stringCaseTables = updateSourceFiles();
stringCaseTables.addCopyFileToSource(
	tables.captureStdOut(),
	path("std/core/string/caseTables.ms"),
);

export const lanes = laneLogs;
const corpusRaiser = addGateLanes();
export const reruns = makeReruns(corpusRaiser);
addSolanaLanes();
addToolChecks();
validateLaneSelection();

const gateTool = executable({ entry: path("tools/gate.ms"), optimize });
export const gate = systemCommand(
	[gateTool, lanes.getDirectory(), path("src/test/known-red.json")],
	{ expectExitCode: 0, description: "the verdict over the lane logs" },
);
