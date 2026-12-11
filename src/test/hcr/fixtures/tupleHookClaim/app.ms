import { exit } from "std/process";
import { reload } from "std/hcr";
import { firstCount, firstLabel } from "./first";
import { grow } from "./later";
import { area, userLabel } from "./user";

reload();
grow(1);
console.log(`HCR-TUPLE-HOOK ${firstCount(5)} ${area()} ${firstLabel()} ${userLabel()}`);
exit(0);
