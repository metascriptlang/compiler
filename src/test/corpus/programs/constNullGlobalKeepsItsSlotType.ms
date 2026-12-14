// @stdout: null x null 3 null 7 nullable string
// note: a module const holding null is emitted as its slot's own absent value, in a global, a nullable struct and a field of a const object, and an overload on the nullable parameter is still chosen for it; the same output on C, JS and the Raiser
class Link { id: int32 = 0; }
struct Pt { x: int32; y: int32; }
interface Slots { s: string | null; n: int32; }

const none: string | null = null;
const some: string | null = "x";
const slots: Slots = { s: null, n: 3 };
const noPt: Pt | null = null;
const noLink: Link | null = null;

function show(v: string | null): string { return v == null ? "null" : v; }
function ptX(p: Pt | null): int32 { return p == null ? 7 : p.x; }
function pick(v: string | null): string { return "nullable"; }
function pick(v: string): string { return "string"; }
const text: string = "t";
console.log(show(none), show(some), show(slots.s), slots.n, noLink == null ? "null" : "set", ptX(noPt), pick(none), pick(text));
