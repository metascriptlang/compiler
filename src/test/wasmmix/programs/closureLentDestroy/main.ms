// @columns: mixed
// @stdout: owner 4 released
// @stdout: lent call returned
// @stdout: 8
import { lend } from "./closureLentDestroyWasm";

console.log(`${lend(4)}`);
