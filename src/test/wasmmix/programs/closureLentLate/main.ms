// @columns: mixed
// @stdout: 'jsStash' used the closure it was given after the call returned: a closure is lent to a JS function for the call only ran 0
import { stash, replay } from "./closureLentLateWasm";

stash();
console.log(replay());
