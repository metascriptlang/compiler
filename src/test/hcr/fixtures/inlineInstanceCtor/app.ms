import { exit } from "std/process";
import { reload } from "std/hcr";
import { bytesOf } from "./bytes";

reload();
console.log(`HCR-CTOR length ${bytesOf().length}`);
exit(0);
