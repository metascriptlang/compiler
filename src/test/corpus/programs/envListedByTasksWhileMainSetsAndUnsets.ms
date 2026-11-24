// @stdout: 8 tasks listed the environment while main set and unset 2000 variables
// @stdout: the stable variable was in every listing
// @exit: 0
// @serial
// @skip-js: the JS backend runs tasks on one thread
// @skip-raiser: tasks run on the VM's one thread

import { env, envPairs } from "std/process";

env.set("MSCORPUS_STABLE", "kept");

function listLoop(rounds: int32): int32 {
	let missing: int32 = 0;
	for (let i = 0; i < rounds; i++) {
		if (envPairs().get("MSCORPUS_STABLE") != "kept") missing++;
	}
	return missing;
}

async function main(): Promise<void> {
	const tasks: Promise<int32>[] = [];
	for (let t = 0; t < 8; t++) tasks.push(spawn(() => listLoop(300)));
	for (let i = 0; i < 2000; i++) {
		env.set(`MSCORPUS_CHURN_${i}`, "x");
		if (i % 2 == 0) env.delete(`MSCORPUS_CHURN_${i}`);
	}
	let missing: int32 = 0;
	for (const task of tasks) missing += await task;
	console.log("8 tasks listed the environment while main set and unset 2000 variables");
	console.log(missing == 0 ? "the stable variable was in every listing" : `stable variable missing ${missing} times`);
}
main();
