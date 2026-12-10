// An array literal fills a header struct's C-array field when the header struct sits in a MetaScript
// struct const and when header structs are the elements of a const array or a sized array; every
// element keeps its value and every routine stays callable.
//
// @skip-js: a C header import binds C symbols; the JS backend has no C linkage
// @stdout: 7 8|10 6|5 9 2|3 4 6
// @exit: 0

import { CorpusGridRow, CorpusGridFns } from "./grid.h";

function twice(n: int32): int32 { return n * 2; }
function inc(n: int32): int32 { return n + 1; }

interface Holder { row: CorpusGridRow; fns: CorpusGridFns; }

const h: Holder = { row: { xs: [7, 8] }, fns: { fs: [twice, inc] } };
const rows: CorpusGridRow[] = [{ xs: [5, 0] }, { xs: [9, 2] }];
const pair: CorpusGridRow[2] = [{ xs: [3, 4] }, { xs: [0, 6] }];
console.log(`${h.row.xs[0]} ${h.row.xs[1]}|${h.fns.fs[0](5)} ${h.fns.fs[1](5)}|${rows[0].xs[0]} ${rows[1].xs[0]} ${rows[1].xs[1]}|${pair[0].xs[0]} ${pair[0].xs[1]} ${pair[1].xs[1]}`);
