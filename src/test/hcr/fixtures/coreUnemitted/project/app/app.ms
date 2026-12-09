import { exit } from "std/process";
import { reload } from "std/hcr";
import { label, twice } from "../lib/pick";

reload();
console.log(`HCR-UNEMITTED ${twice(4)} ${label()}`);
exit(0);
