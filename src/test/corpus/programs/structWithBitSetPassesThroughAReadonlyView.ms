// @stdout: true true true
// note: a struct holding a BitSet is plain data, so a `Readonly<Span<P>>` element converts back to `P`
// like the same struct with a `uint16` in place of the BitSet. Before, only the BitSet struct was
// refused: "Type 'Readonly<P>' is not assignable to type 'P | null' — a read-only view never converts
// back to the mutable type (PARALOCK E24)". The variants nest the BitSet one struct deeper and use a
// set over more than 64 members.
enum K { A, B }
enum Wide { W0, W1, W2, W3, W4, W5, W6, W7, W8, W9, W10, W11, W12, W13, W14, W15, W16, W17, W18, W19, W20, W21, W22, W23, W24, W25, W26, W27, W28, W29, W30, W31, W32, W33, W34, W35, W36, W37, W38, W39, W40, W41, W42, W43, W44, W45, W46, W47, W48, W49, W50, W51, W52, W53, W54, W55, W56, W57, W58, W59, W60, W61, W62, W63, W64, W65, W66, W67, W68, W69 }
struct P { code: string; mods: BitSet<K>; }
struct Q { code: string; n: uint16; }
struct Deep { inner: P; }
struct WideHolder { code: string; mods: BitSet<Wide>; }
function fp(xs: Readonly<Span<P>>): P | null { for (const b of xs) { return b; } return null; }
function fq(xs: Readonly<Span<Q>>): Q | null { for (const b of xs) { return b; } return null; }
function fd(xs: Readonly<Span<Deep>>): Deep | null { for (const b of xs) { return b; } return null; }
function fw(xs: Readonly<Span<WideHolder>>): WideHolder | null { for (const b of xs) { return b; } return null; }
const q = fq([{ code: "a", n: 1 }]);
const p = fp([{ code: "a", mods: 0 as BitSet<K> }]);
const d = fd([{ inner: { code: "a", mods: 0 as BitSet<K> } }]);
const w = fw([{ code: "a", mods: (0 as BitSet<Wide>).incl(Wide.W69) }]);
console.log(`${q !== null && p !== null} ${d !== null} ${w !== null && w.mods.has(Wide.W69)}`);
