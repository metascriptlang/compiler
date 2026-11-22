// Parity program — `builtinKeyOps<K>()` is true for the builtin scalars a Map or Set hashes and compares with the
// std's own `hash` and `==` (integers, floats, number, boolean, char) and false for a distinct that declares its own
// `hash`, a distinct without one, an enum, a string, a struct, a tuple, a nullable and an object. Read directly and
// per instance of a generic body.
//
// @stdout: direct int64=true int32=true uint8=true float64=true number=true boolean=true char=true alias=true distinctOwn=false distinctPlain=false enum=false string=false struct=false tuple=false nullable=false array=false
// @stdout: when native,native,native,native,generic,generic,generic,generic
// @exit: 0
import { builtinKeyOps } from "std/typetraits";

type Score = distinct int64;
type Plain = distinct int64;
type Id = int64;
enum Color { Red, Green }
struct Point { x: int32; y: int32; }

export function hash(this s: Score): int64 { return (s as int64) + 1; }

function pick<T>(): string {
	when (builtinKeyOps<T>()) { return "native"; } else { return "generic"; }
}

console.log(`direct int64=${builtinKeyOps<int64>()} int32=${builtinKeyOps<int32>()} uint8=${builtinKeyOps<uint8>()} float64=${builtinKeyOps<float64>()} number=${builtinKeyOps<number>()} boolean=${builtinKeyOps<boolean>()} char=${builtinKeyOps<char>()} alias=${builtinKeyOps<Id>()} distinctOwn=${builtinKeyOps<Score>()} distinctPlain=${builtinKeyOps<Plain>()} enum=${builtinKeyOps<Color>()} string=${builtinKeyOps<string>()} struct=${builtinKeyOps<Point>()} tuple=${builtinKeyOps<[int32, int32]>()} nullable=${builtinKeyOps<int64 | null>()} array=${builtinKeyOps<int32[]>()}`);
console.log("when " + [pick<int64>(), pick<float64>(), pick<boolean>(), pick<uint32>(), pick<Score>(), pick<Color>(), pick<string>(), pick<Point>()].join(","));
