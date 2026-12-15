// @stdout: lanes 4
// note: an arch flag names the CPU the program runs on. A JS build names none, so `when (arm64 || amd64 ||
//   x86_64)` takes its else on JS whichever machine compiled it, and the import of `./native`, which only C
//   and the Raiser have, is never resolved there. C takes the arch branch and calls C's `abs`.

when (arm64 || amd64 || x86_64) {
	import { lanes } from "./native";
} else {
	function lanes(): int32 {
		return 4;
	}
}

console.log(`lanes ${lanes()}`);
