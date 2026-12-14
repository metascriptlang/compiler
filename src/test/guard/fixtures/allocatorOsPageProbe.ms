@compile("./allocatorOsPageProbe.c", "-O2");
@include("./allocatorOsPageProbe.h");

import { argv } from "std/process";

extern function msAllocatorOsPageProbe(osPage: int64, strict: int32): int32;

const osPage = argv[1].parseInt();
const strict = argv[2] == "strict" ? 1 : 0;
if (msAllocatorOsPageProbe(osPage as int64, strict) != 0) throw new Error("allocator OS page probe failed");
console.log("GUARD-OK");
