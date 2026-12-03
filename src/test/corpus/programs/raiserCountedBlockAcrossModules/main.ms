// @stdout: 12309423
// @stdout: done
// note: a struct of a string and a number is built, passed, returned and sunk through functions of another module 2000 times. Same output on every lane.

import { Tag, mk, weigh, same, eat } from "./lib";

function local(t: Tag): int64 {
	return weigh(t) + weigh(same(t));
}

let total: int64 = 0;
for (let i: int64 = 0; i < 2000; i += 1) {
	const t = mk(i);
	total += local(t) + weigh(same(mk(i + 1))) + eat(mk(i + 2));
	const u = same(t);
	total += eat(u) + weigh(t);
}
console.log(total);
console.log("done");
