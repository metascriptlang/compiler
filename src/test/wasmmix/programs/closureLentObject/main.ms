// @columns: js, mixed
// @stdout: a;b;c;
// @stdout: true
// @stdout: none|v
// @stdout: q!
// @stdout: null n1
// @stdout: true
// @stdout: 2
// @stdout: nothing kept
// @stdout: k 1
// @stdout: k 2
// @stdout: nothing kept
import { walk, sameTwice, maybeItem, fetched, fetchedMaybe, roundTrip, seen, keepFirst, keptLabel, dropKept } from "./closureLentObjectWasm";

console.log(walk("a,b,c"));
console.log(`${sameTwice()}`);
console.log(maybeItem());
console.log(fetched());
console.log(fetchedMaybe());
console.log(`${roundTrip()}`);
console.log(`${seen()}`);
console.log(keptLabel());
keepFirst("k,z");
console.log(keptLabel());
console.log(keptLabel());
dropKept();
console.log(keptLabel());
