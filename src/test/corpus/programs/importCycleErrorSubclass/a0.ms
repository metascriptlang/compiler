import { thrower } from "./a2";

export class ExcErr extends Error {
	code: number;
	constructor(code: number) { super("exc"); this.code = code; }
}

export function run(): number {
	try { thrower(); } catch (e) { return 1; }
	return 0;
}
