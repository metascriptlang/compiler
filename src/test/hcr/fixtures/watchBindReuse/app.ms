import { reload } from "std/hcr";
import { fromA } from "./a";
import { fromB } from "./b";

reload();
console.log(`BIND ${fromA(2)} ${fromB()}`);
