// @stdout: tag x true
// @stdout: tag y false
// @stdout: count x 2
// @stdout: failure boom
// @stdout: tags 1
// note: a module that imports this one back is checked before it, and reads the fields of a class declared here whose types are classes every module sees without an import (`Set`, `Map`, `Error`): their methods resolve there as they do here.
import { tagged, counted, failed, tagCount } from "./lib";

export class Box {
	tags: Set<string>;
	counts: Map<string, int32>;
	failure: Error;
	constructor() {
		this.tags = new Set<string>();
		this.tags.add("x");
		this.counts = new Map<string, int32>();
		this.counts.set("x", 2);
		this.failure = new Error("boom");
	}
}

const box = new Box();
console.log("tag x", tagged(box, "x"));
console.log("tag y", tagged(box, "y"));
console.log("count x", counted(box, "x"));
console.log("failure", failed(box));
console.log("tags", tagCount(box));
