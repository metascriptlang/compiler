// @stdout: flag agrees true
// @stdout: js is 32-bit true
// note: a JS build's cpu is `js`, a 32-bit cpu, so `cpu32` holds and a pointer, a class reference and a struct holding
//   one fold to 4-byte slots there, whichever machine compiles it; C answers its own cpu's width. The width flag and
//   `sizeof` come from the one cpu on every lane, so every lane prints the same lines.

class Box {
	x: int32 = 0;
}

struct HoldsPtr {
	a: uint8;
	p: Ptr<uint8>;
}

struct HoldsRef {
	a: uint8;
	r: Box;
}

let flagBytes = 0;
when (cpu32) {
	flagBytes = 4;
} else when (cpu64) {
	flagBytes = 8;
}
console.log(`flag agrees ${flagBytes == sizeof(Ptr<uint8>)}`);
console.log(`layout agrees ${sizeof(HoldsPtr) == 2 * sizeof(Ptr<uint8>) && sizeof(HoldsRef) == sizeof(HoldsPtr) && sizeof(Box) == sizeof(Ptr<uint8>)}`);
let jsWidth = true;
when (js) {
	jsWidth = flagBytes == 4 && sizeof(Ptr<uint8>) == 4 && sizeof(HoldsRef) == 8;
}
console.log(`js is 32-bit ${jsWidth}`);
