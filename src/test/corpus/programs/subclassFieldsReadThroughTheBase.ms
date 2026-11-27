// @stdout: base=1 h 2.5 | sub=1 h 2.5 7 3,4 9 | via base=1 h 2.5 | after write=5 g 1.5 8 6,2 1 | deep=5 g 1.5 8 6,2 1 11
// note: a subclass whose own fields cannot sit where the base's layout ends (a 4 byte struct, a struct off an 8 byte boundary, a narrow field after them) reads and writes its inherited fields where the base keeps them, through the base type and its own.
struct Tiny { v: int32; }
struct Pt { x: int32; y: int32; }
class Base { a: int32 = 1; s: string = "h"; f: float64 = 2.5; k: int32 = 2; }
class Sub extends Base { tiny: Tiny = { v: 7 }; p: Pt = { x: 3, y: 4 }; b: uint8 = 9; }
class Deep extends Sub { d: int32 = 11; }

function readBase(o: Base): string { return `${o.a} ${o.s} ${o.f}`; }
function writeBase(o: Base): void { o.a = 5; o.s = "g"; o.f = 1.5; }
function readSub(o: Sub): string { return `${readBase(o)} ${o.tiny.v} ${o.p.x},${o.p.y} ${o.b}`; }

const base = new Base();
const sub = new Sub();
const out: string[] = [];
out.push(`base=${readBase(base)}`);
out.push(`sub=${readSub(sub)}`);
const viewed: Base = sub;
out.push(`via base=${readBase(viewed)}`);
writeBase(sub);
sub.tiny.v = 8;
sub.p = { x: 6, y: 2 };
sub.b = 1;
out.push(`after write=${readSub(sub)}`);
const deep = new Deep();
writeBase(deep);
deep.tiny.v = 8;
deep.p = { x: 6, y: 2 };
deep.b = 1;
out.push(`deep=${readSub(deep)} ${deep.d}`);
console.log(out.join(" | "));
