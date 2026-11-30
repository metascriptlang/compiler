// @stdout: 42 2.5 6 7
// @skip-js: a C header import binds C symbols; the JS backend has no C linkage
import { addTwo, halve, textLen, bump } from "./bridge.h";
bump();
console.log(`${addTwo(40, 1)} ${halve(5.0)} ${textLen("héllo" as cstring)} ${addTwo(3, 3)}`);
