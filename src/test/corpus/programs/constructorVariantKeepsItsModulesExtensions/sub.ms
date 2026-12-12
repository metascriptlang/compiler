import { Base } from "./via";
import { tag } from "./ext";

export class Kid extends Base {
	constructor(n: string) { super(n); }
}

export function kidTag(): string { return "k".tag(); }
