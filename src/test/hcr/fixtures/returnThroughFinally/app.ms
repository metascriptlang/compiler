import { reload } from "std/hcr";
import { Gate, passGeneric } from "./logic";

function pass(g: Gate, label: string): string {
	g.open = true;
	try {
		return label;
	} finally {
		g.open = false;
	}
}

const g = new Gate();
for (let i = 0; i < 2; i += 1) {
	console.log(`FINALLY ${passGeneric(g)} open=${g.open}`);
	console.log(`FINALLY ${pass(g, "entry plain")} open=${g.open}`);
}
reload();
console.log("FINALLY done");
