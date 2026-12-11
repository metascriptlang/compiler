import { reload } from "std/hcr";
import { hcrClBump, hcrClHeight } from "../lib/cl.h";
import { bumpFromCore } from "../lib/lib";

reload();
console.log(`HCR-ARCHIVE direct ${hcrClHeight(5)} ${bumpFromCore()} ${hcrClBump()}`);
