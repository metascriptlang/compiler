// @columns: js, mixed
// @stdout: true 1 a
// @stdout: fresh 1
// @stdout: true true true
// @stdout: null
// @stdout: true k 1
// @stdout: null
// @stdout: 140000
// @stdout: caught [no r] 1
// @stdout: v0v1v2 6
// @stdout: made 2
// @stdout: true true
// @stdout: heard h 1
// @stdout: true true s 2
// @stdout: true 2 later null
import { Handle } from "std/ffi";
import { Bag, jsBag, jsHit, jsLabel } from "./jsObjectCrossingApi";
import {
	shelf, touch, fresh, pick, remember, recall, forget, passed, refused,
	visit, built, relayed, listen, fire, unlisten, hitLater, madeLater,
} from "./jsObjectCrossingWasm";

const a = jsBag("a");
const touched = touch(a);
console.log(`${touched == a} ${jsHit(a) - 1} ${jsLabel(touched)}`);

const made = fresh("fresh");
console.log(`${jsLabel(made)} ${jsHit(made)}`);

const b = jsBag("b");
console.log(`${pick(a, b, true) == a} ${pick(a, b, false) == b} ${pick(null, b, true) == null}`);

console.log(`${recall()}`);
const k = jsBag("k");
remember(k);
const recalled = recall();
console.log(`${recalled == k} ${recalled == null ? "none" : jsLabel(recalled)} ${jsHit(k)}`);
forget();
console.log(`${recall()}`);

let total = 0;
for (let i = 0; i < 70000; i += 1) {
	total += passed(jsBag("c"));
	total += jsHit(fresh("f"));
}
console.log(`${total}`);

const r = jsBag("r");
try {
	console.log(`${refused(r)}`);
} catch (e) {
	console.log(`caught [${e.message}] ${jsHit(r)}`);
}

let labels = "";
const visited = visit(3, (seen: Bag): int32 => {
	labels += jsLabel(seen);
	return jsHit(seen) + 1;
});
console.log(`${labels} ${visited}`);

console.log(built((label: string): Bag => jsBag(label)));

console.log(`${relayed(a, (x: Bag | null): Bag | null => x)} ${relayed(null, (x: Bag | null): Bag | null => x)}`);

listen((heard: Bag): void => {
	console.log(`heard ${jsLabel(heard)} ${jsHit(heard)}`);
});
fire(jsBag("h"));
unlisten();
fire(jsBag("unheard"));

const h = shelf();
const s = jsBag("s");
const first = h.value().put(s);
const second = h.value().put(a);
console.log(`${first == null} ${second == s} ${jsLabel(second!)} ${h.value().count}`);
h.release();

const l = jsBag("later");
hitLater(l).then((back: Bag): void => {
	madeLater("").then((none: Bag | null): void => {
		console.log(`${back == l} ${jsHit(l)} ${jsLabel(back)} ${none}`);
	});
});
