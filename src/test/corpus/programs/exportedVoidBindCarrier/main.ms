// @stdout: exported void binds ok
// An exported module const bound to a void call holds the null carrier, as an unexported one does:
// read in its own module, read from an importer, and in an exported array slot or object field.
import { note, libNothing } from "./lib";

export const nothing = note();
export const slots = [note()];
export const record = { v: note() };

const results = [nothing == null, libNothing == null, slots[0] == null, record.v == null];
console.log(results.join(","));
if (results.every((ok: boolean): boolean => ok)) console.log("exported void binds ok");
