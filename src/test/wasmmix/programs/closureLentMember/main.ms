// @columns: js, mixed
// @stdout: a=1;b=é;
import { joined } from "./closureLentMemberWasm";

console.log(joined("a=1&b=é"));
