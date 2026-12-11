import { reload } from "std/hcr";
import { releaseWhileRaising } from "./logic";

class Cell {
	next: Cell | null = null;
	label: string;

	constructor(label: string) {
		this.label = label;
	}
}

function fail(n: Cell): void {
	throw new Error(`entry ${n.label}`);
}

function releaseHere(): void {
	let holder: Cell | null = new Cell("holder");
	const kept = new Cell("kept");
	holder!.next = kept;
	holder = null;
	fail(kept);
}

for (const where of ["logic", "entry"]) {
	try {
		if (where == "logic") releaseWhileRaising();
		else releaseHere();
	} catch (e) {
		console.log(`RAISE caught ${(e as Error).message}`);
	}
}
reload();
console.log("RAISE done");
