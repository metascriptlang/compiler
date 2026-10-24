// @stdout: 3 hi 3 3
// A generic function read as a value is instantiated from the slot it flows into.
function id<T>(x: T): T { return x; }
function apply<F>(f: F): F { return f; }
function callWith(f: (s: string) => string, s: string): string { return f(s); }

const fromDecl: (x: int32) => int32 = id;
const throughGenericSlot: (x: int32) => int32 = apply(id);
const explicitSlot = apply<(x: int32) => int32>(id);
console.log(fromDecl(3), callWith(id, "hi"), throughGenericSlot(3), explicitSlot(3));
