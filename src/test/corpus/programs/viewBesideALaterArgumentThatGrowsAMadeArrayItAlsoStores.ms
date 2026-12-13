// @stdout: 1 65 | 1 2 65 | 1 65
let g: int32[] = [1];
let h: int32[] = [1];
let rows: int32[][] = [[1]];
let later: () => int32[] = (): int32[] => [];

function look(s: Readonly<Span<int32>>, n: int32): int32 { return s[0] + n; }

function intoGlobal(): int32[] { const a: int32[] = [5]; g = a; return a; }
function intoRows(): int32[] { const a: int32[] = [5]; rows.push(a); return a; }
function intoClosure(): int32[] { const a: int32[] = [5]; later = (): int32[] => a; return a; }

function growGlobal(): int32 { let m = intoGlobal(); for (let i = 0; i < 64; i++) m.push(0); return 0; }
function growRows(): int32 { let m = intoRows(); for (let i = 0; i < 64; i++) m.push(0); return 0; }
function growClosure(): int32 { let m = intoClosure(); for (let i = 0; i < 64; i++) m.push(0); return 0; }

const first = look(g, growGlobal());
const second = look(rows[0], growRows());
const third = look(h, growClosure());
console.log(`${first} ${g.length} | ${second} ${rows.length} ${rows[1].length} | ${third} ${later().length}`);
