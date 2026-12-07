// @stdout: 42
import { f } from "./initOnceWhenWasm";

console.log(`${f(21)}`);
