// std/compress/zip at its edges, the same on C and the Raiser: a name with an embedded NUL or in
// another case finds nothing, a name of 511 bytes is kept and one of 512 refused, a level out of
// 0-9 is clamped, input that is empty or not an archive is refused, a negative index is an invalid
// entry even before any entry was read, and a closed reader or a finalized or closed writer
// answers with an error.
//
// @skip-js: std/compress has no JS surface
// @stdout: open empty err|open junk err|add 511 ok|add 512 err|level 12 ok|level -3 ok
// @stdout: index -1 bad|count 4|nul -1|case -1|exact 0|long 1|high hello|low hello|index 4 bad
// @stdout: finalize again err|add after finalize err|closed count -1|closed find -1|closed extract err
// @stdout: closed add err|closed finalize err
// @exit: 0

import { newZipWriter, zipAdd, zipFinalize, closeZipWriter, openZip, zipCount, zipFindByName, zipExtract, zipExtractByName, closeZip } from "std/compress/zip";

function said(ok: boolean): string {
	return ok ? "ok" : "err";
}

const first: string[] = [];
first.push(`open empty ${said(openZip("").ok)}`);
first.push(`open junk ${said(openZip("not a zip archive at all").ok)}`);

const w = try newZipWriter() catch null;
zipAdd(w!, "a.txt", "hello", 0);
first.push(`add 511 ${said(zipAdd(w!, "n".repeat(511), "x").ok)}`);
first.push(`add 512 ${said(zipAdd(w!, "m".repeat(512), "x").ok)}`);
first.push(`level 12 ${said(zipAdd(w!, "high.txt", "hello", 12).ok)}`);
first.push(`level -3 ${said(zipAdd(w!, "low.txt", "hello", -3).ok)}`);
const archive = try zipFinalize(w!) catch null;
console.log(first.join("|"));

const r = try openZip(archive!) catch null;
const second: string[] = [];
second.push(`index -1 ${zipExtract(r!, -1).ok ? "ok" : "bad"}`);
second.push(`count ${zipCount(r!)}`);
second.push(`nul ${zipFindByName(r!, "a.txt\0junk")}`);
second.push(`case ${zipFindByName(r!, "A.TXT")}`);
second.push(`exact ${zipFindByName(r!, "a.txt")}`);
second.push(`long ${zipFindByName(r!, "n".repeat(511))}`);
const high = try zipExtractByName(r!, "high.txt") catch null;
const low = try zipExtractByName(r!, "low.txt") catch null;
second.push(`high ${high == null ? "miss" : high.toString()}`);
second.push(`low ${low == null ? "miss" : low.toString()}`);
second.push(`index 4 ${zipExtract(r!, 4).ok ? "ok" : "bad"}`);
console.log(second.join("|"));

const third: string[] = [];
third.push(`finalize again ${said(zipFinalize(w!).ok)}`);
third.push(`add after finalize ${said(zipAdd(w!, "late.txt", "x").ok)}`);
closeZip(r!);
closeZip(r!);
third.push(`closed count ${zipCount(r!)}`);
third.push(`closed find ${zipFindByName(r!, "a.txt")}`);
third.push(`closed extract ${said(zipExtract(r!, 0).ok)}`);
console.log(third.join("|"));

closeZipWriter(w!);
closeZipWriter(w!);
const w2 = try newZipWriter() catch null;
closeZipWriter(w2!);
console.log(`closed add ${said(zipAdd(w2!, "a.txt", "x").ok)}|closed finalize ${said(zipFinalize(w2!).ok)}`);
