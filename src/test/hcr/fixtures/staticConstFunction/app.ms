import { reloadKindName } from "std/hcr";
import { change } from "./support";
import { viaTable, label } from "./logic";

function load(generation: string): void {
	const result = change(generation, ["logic"]);
	console.log(`HCR-SCF ${generation}: ${reloadKindName(result.kind)} ${result.modules.join(",")} [${result.reason}]`);
}

console.log(`HCR-SCF g1: ${viaTable(1)} ${label()}`);
load("g2");
console.log(`HCR-SCF after g2: ${viaTable(1)} ${label()}`);
