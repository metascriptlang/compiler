import { Arg, Executable, executable, LazyPath, systemCommand, testExecutable } from "std/build";
import { portableToolchainTest, toolNode } from "../gate/lanes";
import { candidate, laneNode, wanted } from "./laneGraph";
import { repoGlob as glob, repoPath as path, sources } from "./paths";

const named = 'label=$1; shift; "$@"; rc=$?; [ $rc -eq 0 ] || printf "FAIL %s\\n" "$label"; exit $rc';
function tool(label: string, command: Arg[], inputs: LazyPath[]): LazyPath[] {
	const argv: Arg[] = ["bash", "-c", named, "tool", label];
	const name = toolNode(label);
	return wanted(name) ? [laneNode(name, argv.concat(command), {}, inputs).captureStdOut()] : [];
}

const GRAPH_TEST_MODULES = 5;

const inScratch = '"$@" "$(mktemp -u "${TMPDIR:-/tmp}/msc-tools.XXXXXX")"';

export function addToolChecks(gateTool: Executable): void {
	for (const script of glob("tools/**/*.sh")) tool(`${script.sub}: bash -n`, ["bash", "-n", script], [script]);
	tool("tools/gate.sh: self-test", ["bash", "tools/gate.sh", "--self-test"], [path("tools/gate.sh")]);
	tool("tools/landQueueTest.sh: self-test", ["bash", "tools/landQueueTest.sh", executable({ entry: path("tools/landWait.ms") })], [path("tools/wt.sh"), path("tools/landQueue.sh"), path("tools/landQueueTest.sh")]);
	tool("tools/releaseToolchainTest.sh: self-test", ["bash", "tools/releaseToolchainTest.sh"], [path("tools/release.sh"), path("tools/releaseToolchainTest.sh")]);

	const toolSources = glob("tools/**/*.ms");
	let checkBuildGraph = wanted("tools.buildGraph");
	for (const source of toolSources) {
		const file = source.sub.split("/").pop();
		const check = tool(
			`${source.sub}: check`,
			[candidate, "check", source],
			toolSources,
		);
		if (source.sub.startsWith("tools/build/") && check.length > 0) {
			checkBuildGraph = true;
		}
		if (!portableToolchainTest(source.sub)) continue;
		if (file == "processContractTest.ms") tool(`${source.sub}: run`, ["bash", "-c", inScratch, "scratch", candidate, "run", source, "parent"], toolSources);
		else if (file == "nativePathTest.ms") tool(`${source.sub}: run`, ["bash", "-c", inScratch, "scratch", candidate, "run", source], toolSources);
		else if (file == "windowsRuntimeTest.ms") tool(`${source.sub}: run`, ["bash", "-c", inScratch, "scratch", candidate, "run", "--target=raiser", source], toolSources);
		else tool(`${source.sub}: run`, [candidate, "run", source], toolSources);
	}
	const graphShards: string[] = [];
	for (let shard = 0; shard < GRAPH_TEST_MODULES; shard++) {
		if (checkBuildGraph || wanted(`tools.buildGraph.${shard}`)) graphShards.push(`${shard}/${GRAPH_TEST_MODULES}`);
	}
	const graphTests = graphShards.length == 0 ? null : testExecutable({ entry: path("tools/build/graphTest/index.ms"), testsInDir: true });
	for (const shard of graphShards) {
		laneNode(
			`tools.buildGraph.${shard.split("/")[0]}`,
			[graphTests!, `--shard=${shard}`],
			{ MSC: candidate },
			toolSources.concat([path("build.ms"), path("src/test/corpus/run.ms")]),
		);
	}
	tool("tools/gateTest.ms: run", [candidate, "run", "tools/gateTest.ms", candidate, gateTool, executable({ entry: path("tools/gate/fakeRerunBuilder.ms") })], toolSources);
	const bundlerFixtures = path("src/test/js/declarationBundlers");
	for (const source of glob("src/test/js/declarationBundlers/**/*.ms")) {
		tool(`${source.sub}: check`, [candidate, "check", "--target=js", source], [bundlerFixtures]);
	}
	addBundlerChecks();
}

const installPinned = 'mkdir -p "$1/harness" "$1/vendor" && cp tools/bundler-plugin/harness/package.json tools/bundler-plugin/harness/package-lock.json "$1/harness/" && cp tools/bundler-plugin/vendor/rollup4.tgz "$1/vendor/" && npm ci --prefix "$1/harness" --ignore-scripts --prefer-offline --no-audit --no-fund';
const withPinned = 'modules=$1/harness/node_modules; rm -rf tools/bundler-plugin/node_modules && ln -s "$modules" tools/bundler-plugin/node_modules && MSC=$2 VITE_MODULE=$modules/vite/dist/node/index.js ROLLUP_MODULE=$modules/rollup/dist/es/rollup.js WEBPACK_MODULE=$modules/webpack/lib/index.js TS_ORACLE_MODULE=$modules/typescript/lib/typescript.js node tools/bundler-plugin/test.mjs';

function addBundlerChecks(): void {
	const pins = [path("tools/bundler-plugin/harness/package.json"), path("tools/bundler-plugin/harness/package-lock.json"), path("tools/bundler-plugin/vendor/rollup4.tgz")];
	const pinnedBundlers = systemCommand(["bash", "-c", installPinned, "bundlers"], { inputs: pins, description: "the pinned bundlers" }).addPrefixedOutputDirectoryArg("", "bundlers");
	const adapters = glob("tools/bundler-plugin/*.js").concat(glob("tools/bundler-plugin/*.mjs")).concat(glob("tools/bundler-plugin/*.ts")).concat([path("tools/bundler-plugin/package.json"), path("src/test/js/declarationBundlers"), path("src/test/compat/typescript/run.mjs")]);
	const adapterCheck: Arg[] = ["bash", "-c", withPinned, "adapters", pinnedBundlers, candidate];
	const afterTheSelfTestRelinkedNodeModules = tool("tools/bundler-plugin/test.test.mjs: self-test", ["node", "--test", "--test-concurrency=1", "tools/bundler-plugin/test.test.mjs"], adapters.concat([path("tools/gate.sh")]));
	tool("tools/bundler-plugin/test.mjs: check", adapterCheck, sources.concat(adapters).concat(afterTheSelfTestRelinkedNodeModules));
}
