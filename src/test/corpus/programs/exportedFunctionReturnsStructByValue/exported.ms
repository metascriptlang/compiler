@exportName("corpusExretPair") export struct Pair { kind: int32; big: int64; }
@exportName("corpusExretTiny") export struct Tiny { kind: int32; }
@exportName("corpusExretWide") export struct Wide { a: int64; b: int64; c: int64; }

@exportName("corpusExretMakePair")
export function makePair(kind: int32): Pair { return { kind: kind, big: 9 }; }

@exportName("corpusExretMakeTiny")
export function makeTiny(kind: int32): Tiny { return { kind: kind }; }

@exportName("corpusExretMakeWide")
export function makeWide(a: int64): Wide { return { a: a, b: a + 1, c: a + 2 }; }

export function pairCode(p: Pair): int64 { return (p.kind as int64) * 100 + p.big; }
export function wideCode(w: Wide): int64 { return w.a * 100 + w.b * 10 + w.c; }

export function sameModule(): string { return `${pairCode(makePair(4))} ${makeTiny(5).kind} ${wideCode(makeWide(6))}`; }
