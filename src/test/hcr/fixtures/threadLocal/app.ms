import { reloadKindName } from "std/hcr";
import { change } from "./support";
import { hits, bump, set, version } from "./logic";

function work(id: int32): int32 {
	set(id * 100);
	for (let i = 0; i < id; i++) bump();
	return hits == id * 100 + id ? 1 : 0;
}

async function kept(): Promise<int32> {
	const tasks: Promise<int32>[] = [];
	for (let id = 1; id <= 16; id++) {
		const mine = id as int32;
		tasks.push(spawn(() => work(mine)));
	}
	let sum = 0;
	for (const ok of await Promise.all(tasks)) sum += ok;
	return sum;
}

function show(label: string): void {
	const advanced = bump();
	console.log(`HCR-TLS ${label}: ${advanced} ${hits} ${version()}`);
}

function load(generation: string, binding: string): void {
	const result = change(generation, ["logic"]);
	const names = result.modules.length > 0 ? " " + result.modules.join(",") : "";
	console.log(`HCR-TLS ${generation}: ${reloadKindName(result.kind)}${names}`);
	if (binding != "") {
		console.log(`HCR-TLS binding ${binding}: app ${result.reason.contains("app")} symbol ${result.reason.contains("logic::" + binding)}`);
	}
}

console.log(`HCR-TLS tasks: ${await kept()}`);
set(7);
show("start");
load("g2", "");
show("kept across the reload");
console.log(`HCR-TLS tasks through the reloaded module: ${await kept()}`);
set(20);
load("g3", "hits");
show("after the type rejection");
