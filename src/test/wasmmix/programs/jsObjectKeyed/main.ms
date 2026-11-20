// @columns: js, mixed
// @stdout: 3 2 -1
// @stdout: true false false
// @stdout: true false -1 2
import { jsKey } from "./jsObjectKeyedApi";
import { tag, tagOf, untag, same } from "./jsObjectKeyedWasm";

const a = jsKey("a");
const b = jsKey("b");
tag(a, 1);
tag(b, 2);
tag(a, 3);
console.log(`${tagOf(a)} ${tagOf(b)} ${tagOf(jsKey("a"))}`);
console.log(`${same(a, a)} ${same(a, b)} ${same(a, null)}`);
console.log(`${untag(a)} ${untag(a)} ${tagOf(a)} ${tagOf(b)}`);
