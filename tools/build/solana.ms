import { Arg, LazyPath, option } from "std/build";
import { candidate, lane, laneNode, wanted } from "./laneGraph";
import { repoGlob as glob, repoPath as path, sources } from "./paths";

const namedTest = 'name=$1; shift; out=$("$@" 2>&1); rc=$?; printf "%s\\n" "$out"; [ $rc -eq 0 ] || { printf "FAIL solana %s: exit %d\\n" "$name" $rc; exit 1; }; esc=$(printf "\\033"); sed "s/$esc\\[[0-9;]*m//g" <<<"$out" | grep -Eq "^ *Test Files +[0-9]" || { printf "FAIL solana %s: no test result\\n" "$name"; exit 1; }';
function solanaTest(entry: string, flags: string[]): void {
	const name = [entry].concat(flags).join(" ");
	const command: Arg[] = ["bash", "-c", namedTest, "solana", name, candidate, "test", entry];
	for (const flag of flags) command.push(flag);
	lane(`solana.${name.split("/").join("_").split(" ").join("_")}`, command, {}, programSources);
}

const checked = 'name=$1; shift; "$@"; rc=$?; [ $rc -eq 0 ] || printf "FAIL solana %s: exit %d\\n" "$name" $rc; exit $rc';
const afterBuilds = 'name=$1; shift; command -v node >/dev/null 2>&1 && [ -d tools/solana/node_modules/litesvm ] || { printf "FAIL solana replay-deps: node or tools/solana/node_modules/litesvm missing; run (cd tools/solana && npm ci)\\n"; exit 1; }; for built in "${@:3}"; do [ -s "${built##*:}" ] || exit 0; done; "$@"; rc=$?; [ $rc -eq 0 ] || printf "FAIL solana %s: exit %d\\n" "$name" $rc; exit $rc';
const programSources = sources.concat([path("examples")]).concat(glob("tools/solana/*.ms"));
const replaySources = glob("tools/solana/*.mjs").concat([path("tools/solana/package-lock.json"), path("tools/solana/node_modules/.package-lock.json")]);
function program(name: string, entry: string, flags: string[], file: string): LazyPath {
	const command: Arg[] = ["bash", "-c", checked, "solana", name, candidate, "build", entry];
	for (const flag of flags) command.push(flag);
	return laneNode(`solana.${name}`, command, {}, programSources).addPrefixedOutputFileArg("--output=", file);
}
function replay(name: string, script: string, programs: LazyPath[], prefix: string = "", env: Record<string, Arg> = {}): void {
	const node = laneNode(`solana.${name}`, ["bash", "-c", afterBuilds, "solana", name, "node", `tools/solana/${script}.mjs`], env, replaySources);
	for (const built of programs) node.addPrefixedFileArg(prefix, built);
}

export function addSolanaLanes(): void {
	const solanaBoth = ["accountCodecTest.ms", "memoryTest.ms", "simulatorContextTest.ms", "simulatorSeedsTest.ms", "simulatorMetasTest.ms", "simulatorLogTest.ms", "simulatorHostTest.ms"];
	const solanaNative = ["test.ms", "hostTest.ms", "token.ms", "index.ms", "vrf.ms", "idlTest.ms", "simulatorProgramsTest.ms", "simulatorTokenTest.ms", "simulatorInvokeTest.ms"];
	for (const file of solanaNative.concat(solanaBoth)) solanaTest(`std/solana/${file}`, []);
	for (const entry of ["examples/escrow/program.ms", "examples/escrow/idl.cms", "examples/anchorBench/helloworld/program.ms"]) solanaTest(entry, []);
	for (const file of solanaBoth.concat(["memoryMachineTest.jms", "kernelTest.jms"])) solanaTest(`std/solana/${file}`, ["--target=js"]);

	const solanaReplays = option("solanaReplays", "0 leaves the on-chain programs and their replays out of the solana lane, as a gate does when no path asks for them", 1);
	if (!wanted("solana") || solanaReplays == 0) return;
	const onChain = ["--os=solana"];
	const release = ["--os=solana", "--release"];
	replay("fields-replay", "accountValues", [program("fields-build", "tools/solana/accountValuesProbe.ms", release, "accountValues.so")]);
	const idlTool = program("idl-build", "examples/escrow/idl.cms", [], "escrow-idl");
	const idlRun = laneNode("solana.idl-run", ["bash", "-c", 'name=$1; [ -s "$2" ] || exit 0; "$2" >"$3"; rc=$?; [ $rc -eq 0 ] || printf "FAIL solana %s: exit %d\\n" "$name" $rc; exit $rc', "solana", "idl-run", idlTool], {}, []);
	const idl = idlRun.addOutputFileArg("escrow-idl.json");
	replay("escrow-replay", "escrow", [program("escrow-build", "examples/escrow/program.ms", onChain, "escrow.so"), idl]);
	replay("escrow-release-replay", "escrow", [program("escrow-release-build", "examples/escrow/program.ms", release, "escrowRelease.so"), idl]);
	replay("multisig-oncurve-replay", "anchorBench", [program("multisig-build", "examples/anchorBench/multisig/program.ms", release, "multisig.so")], "multisig:std:anchor:", { BENCH_REFUSALS: "1" });
	replay("heap-replay", "heapExhausted", [program("heap-build", "tools/solana/heapProbe.ms", onChain, "heapProbe.so")]);
	replay("resize-replay", "resizeAfterCpi", [program("resize-build", "tools/solana/resizeProbe.ms", onChain, "resizeProbe.so")]);
	replay("fidelity-replay", "hostFidelity", [program("fidelity-build", "tools/solana/hostFidelityProbe.ms", release, "hostFidelityProbe.so")]);
	replay("token-replay", "tokenOps", [program("token-build", "tools/solana/tokenOpsProbe.ms", release, "tokenOpsProbe.so")]);
	for (const pin of ["logText", "createAccountPrefund", "failFirst", "arrayCount", "tokenInterface", "pow"]) {
		replay(`${pin}-replay`, pin, [program(`${pin}-build`, `tools/solana/${pin}Probe.ms`, release, `${pin}Probe.so`)]);
	}
	replay("accountLimit-replay", "accountLimit", [
		program("accountLimit-build", "tools/solana/accountLimitProbe.ms", release.concat(["--passC=-DMS_SOL_MAX_ACCOUNTS=2"]), "accountLimit2.so"),
		program("accountLimit-default-build", "tools/solana/accountLimitProbe.ms", release, "accountLimit.so"),
	]);
}
