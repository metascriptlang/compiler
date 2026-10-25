import { thrower } from "./b2";

export class LongErr extends Error {
	code: number;
	constructor(code: number) { super("exc"); this.code = code; }
}

export function runLong(): number {
	try { thrower(); } catch (e) { return 1; }
	return 0;
}
