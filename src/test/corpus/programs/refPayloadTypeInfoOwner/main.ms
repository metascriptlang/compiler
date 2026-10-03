// @stdout: owner 3 9 kept
import { Cap, Roster } from "./payload";

function probe(): void {
	const c: Ref<Cap> = { v: 3 };
	const r: Ref<Roster> = { xs: [6, 7, 9, 10], name: "kept" };
	console.log("owner", c.v, r.xs[2], r.name);
}
probe();
