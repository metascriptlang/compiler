import { executable, installFile, path, systemCommand, updateSourceFiles } from "std/build";
import { msc, optimize } from "./tools/build/compiler";
import { addCorpusLanes } from "./tools/build/corpus";
import { addGateLanes } from "./tools/build/gateLanes";
import {
	lanes as laneLogs,
	validateLaneSelection,
} from "./tools/build/laneGraph";
import { makeReruns } from "./tools/build/reruns";
import { addSolanaLanes } from "./tools/build/solana";
import { addToolChecks } from "./tools/build/toolChecks";

export { msc, stage2, stage3, fixpoint } from "./tools/build/compiler";
export { corpusRunner, corpus } from "./tools/build/corpus";
export { test, suite, tests, slowTests, coreTests, guard, fmt, lsp } from "./tools/build/tests";
export default msc;
export const install = installFile(msc.getEmittedBin(), "msc");

const tables = systemCommand(["node", "tools/genStringCaseTables.mjs"], {
	inputs: [path("tools/genStringCaseTables.mjs")],
});
export const stringCaseTables = updateSourceFiles();
stringCaseTables.addCopyFileToSource(
	tables.captureStdOut(),
	path("std/core/string/caseTables.ms"),
);

export const lanes = laneLogs;
addGateLanes();
addCorpusLanes();
export const reruns = makeReruns();
addSolanaLanes();
const gateTool = executable({ entry: path("tools/gate.ms"), optimize });
addToolChecks(gateTool);
validateLaneSelection();

export const gate = systemCommand(
	[gateTool, lanes.getDirectory(), path("src/test/known-red.json")],
	{ expectExitCode: 0, description: "the verdict over the lane logs" },
);
