import { reload } from "std/hcr";
import { keptNow } from "../box/box";

reload();
console.log(`HCR-KEPT ${keptNow()}`);
