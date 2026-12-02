// @columns: js, mixed
// @stdout: a===b true, a===c true
// @stdout: x===y false
// @stdout: h1;h2;f3;f4;
// @stdout: listening 1
// @stdout: heard5;
// @stdout: listening 0
// @stdout: 
import { sameOwner, oneClosureTwoOwners, listen, unlisten, logged } from "./jsFunctionKeptIdentityWasm";
import { jsSame, jsFire, jsListening, jsEmit } from "./jsFunctionKeptIdentityApi";

sameOwner();
console.log(`a===b ${jsSame("a", "b")}, a===c ${jsSame("a", "c")}`);
oneClosureTwoOwners();
console.log(`x===y ${jsSame("x", "y")}`);
jsFire("a", 1);
jsFire("c", 2);
jsFire("x", 3);
jsFire("y", 4);
console.log(logged());
listen();
console.log(`listening ${jsListening()}`);
jsEmit(5);
console.log(logged());
unlisten();
console.log(`listening ${jsListening()}`);
jsEmit(6);
console.log(logged());
