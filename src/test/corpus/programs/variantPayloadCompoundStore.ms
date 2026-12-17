// A compound store or a step through a guarded variant payload reads the payload back and stores it
// once: the guard's own check is no reason to refuse the second read.
// Axes: a local and an array element as the guarded value; int32, int8, uint64, int64, uint32 and
// float32 widths, a string, a nullable scalar, an element of a payload array, and a BitSet over 64
// members stored as bytes.
//
// @stdout: local i=4,4,4 b=126 u=7 l=24 w=15 f=2.75 s=qz o=4 n=2/5 marks=true,false,true
// @stdout: element i=4,4,4 b=126 u=7 l=24 w=15 f=2.75 s=qz o=4 n=2/5 marks=true,false,true
// @exit: 0

enum Mark { M0, M1, M2, M3, M4, M5, M6, M7, M8, M9, M10, M11, M12, M13, M14, M15, M16, M17, M18, M19, M20, M21, M22, M23, M24, M25, M26, M27, M28, M29, M30, M31, M32, M33, M34, M35, M36, M37, M38, M39, M40, M41, M42, M43, M44, M45, M46, M47, M48, M49, M50, M51, M52, M53, M54, M55, M56, M57, M58, M59, M60, M61, M62, M63, M64, M65, M66, M67, M68, M69, M70, M71 }

enum StoreKind { Empty, Full }

type Store = match (kind: StoreKind) {
	StoreKind.Empty => { flag: boolean },
	StoreKind.Full => { i: int32, b: int8, u: uint64, l: int64, w: uint32, f: float32, s: string, o: int32 | null, n: int32[], marks: BitSet<Mark> },
};

enum HolderKind { Counted, Bare }

type Holder = match (kind: HolderKind) {
	HolderKind.Counted => { held: Store },
	HolderKind.Bare => { count: int16 },
};

function full(): Holder {
	return { kind: HolderKind.Counted, held: { kind: StoreKind.Full, i: 1, b: 127, u: 5, l: 6, w: 7, f: 1.5, s: "q", o: null, n: [1, 2], marks: Mark.M1 | Mark.M70 } };
}

function throughLocal(): string {
	const x = full();
	if (!(x.kind == HolderKind.Counted && x.held.kind == StoreKind.Full)) return "?";
	x.held.i += 2;
	x.held.i++;
	const before = x.held.i++;
	const after = --x.held.i;
	x.held.b -= 1;
	x.held.u += 2;
	x.held.l <<= 2;
	x.held.w |= 8;
	x.held.f += 0.25;
	x.held.f++;
	x.held.s += "z";
	x.held.o ??= 4;
	x.held.n[1] += 3;
	x.held.n[0]++;
	x.held.marks |= Mark.M3 | Mark.M4;
	return `i=${x.held.i},${before},${after} b=${x.held.b} u=${x.held.u} l=${x.held.l} w=${x.held.w} f=${x.held.f} s=${x.held.s} o=${x.held.o} n=${x.held.n.join("/")} marks=${x.held.marks.has(Mark.M3)},${x.held.marks.has(Mark.M5)},${x.held.marks.has(Mark.M70)}`;
}

function throughElement(): string {
	const all: Holder[] = [{ kind: HolderKind.Bare, count: 1 }, full()];
	const k = 1;
	if (!(all[k].kind == HolderKind.Counted && all[k].held.kind == StoreKind.Full)) return "?";
	all[k].held.i += 2;
	all[k].held.i++;
	const before = all[k].held.i++;
	const after = --all[k].held.i;
	all[k].held.b -= 1;
	all[k].held.u += 2;
	all[k].held.l <<= 2;
	all[k].held.w |= 8;
	all[k].held.f += 0.25;
	all[k].held.f++;
	all[k].held.s += "z";
	all[k].held.o ??= 4;
	all[k].held.n[1] += 3;
	all[k].held.n[0]++;
	all[k].held.marks |= Mark.M3 | Mark.M4;
	return `i=${all[k].held.i},${before},${after} b=${all[k].held.b} u=${all[k].held.u} l=${all[k].held.l} w=${all[k].held.w} f=${all[k].held.f} s=${all[k].held.s} o=${all[k].held.o} n=${all[k].held.n.join("/")} marks=${all[k].held.marks.has(Mark.M3)},${all[k].held.marks.has(Mark.M5)},${all[k].held.marks.has(Mark.M70)}`;
}

console.log("local " + throughLocal());
console.log("element " + throughElement());
