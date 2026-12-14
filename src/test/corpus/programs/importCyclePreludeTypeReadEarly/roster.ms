import { firstName } from "./reader";

export class Roster {
	names: HashMap<string, string>;
	constructor() {
		this.names = new HashMap<string, string>();
		this.names.set("first", "ada");
	}
	describe(): string { return firstName(this); }
}

export function tally(): HashMap<string, number> {
	const t = new HashMap<string, number>();
	t.set("n", 2);
	return t;
}
