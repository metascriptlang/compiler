import { reloadKindName } from "std/hcr";
import { change } from "./support";
import { bump, bumpMany, read, version } from "./logic";

async function burst(): Promise<int32> {
	const tasks: Promise<int32>[] = [];
	for (let id = 0; id < 4; id++) tasks.push(spawn(() => bumpMany(100)));
	await Promise.all(tasks);
	return read();
}

function show(label: string): void {
	const advanced = bump();
	console.log(`HCR-ATOMIC ${label}: ${advanced} ${read()} ${version()}`);
}

console.log(`HCR-ATOMIC tasks: ${await burst()}`);
show("start");
const result = change("g2", ["logic"]);
console.log(`HCR-ATOMIC g2: ${reloadKindName(result.kind)} ${result.modules.join(",")}`);
show("kept across the reload");
console.log(`HCR-ATOMIC tasks through the reloaded module: ${await burst()}`);
