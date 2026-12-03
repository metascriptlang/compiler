// @columns: js, mixed
// @stdout: direct 7
// @stdout: annotated 1
// @stdout: field 2
import { install } from "./jsFunctionKeptInferenceWasm";
import { jsFire } from "./jsFunctionKeptInferenceApi";

install();
jsFire("a", 1);
jsFire("f", 2);
