// SELFTEST-RED exit=1: the build flags reached the drc build
// A GUARD-FLAGS argument must reach every build of the probe; this one selects a branch that fails, so a runner that drops the flags stays green and is reported.
// GUARD-FLAGS -d:guardFlagsSelftest

import { exit } from "std/process";

when (guardFlagsSelftest) {
	console.log("GUARD-FAIL the build flags reached the drc build");
	exit(1);
}
console.log("GUARD-OK");
