// ChaCha20 and XChaCha20-Poly1305 through the public API, one size per process: `chachaApi <ietf|xchacha> <bytes>` prints
// the nanoseconds of one seal, so two builds of it can be run alternately, one process each, per round.
//   msc build --release src/bench/crypto/kernels/chachaApi.ms

import { argv } from "std/process";
import { ChaChaKey, sealSync, sealIetfWithNonceSync } from "std/crypto/chacha20";

const MIN_MS = 200.0;

const args = argv.slice(1);
if (args.length != 2) throw new Error("usage: chachaApi <ietf|xchacha> <bytes>");
const ietf = args[0] == "ietf";
const size = parseInt(args[1]) as int32;
const plain = new Array<uint8>(size);
for (let i: int32 = 0; i < size; i++) plain[i] = (i * 7 + 3) as uint8;
const keyResult = ChaChaKey.import(plain.length >= 32 ? plain.slice(0, 32) : [...plain, ...new Array<uint8>(32 - plain.length)]);
if (!keyResult.ok) throw new Error("key");
const key = keyResult.value;
const nonce: uint8[] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12];

let sink: number = 0;
function once(): void {
	const sealed = ietf ? sealIetfWithNonceSync(key, nonce, plain) : sealSync(key, plain);
	if (!sealed.ok) throw new Error("seal");
	sink += sealed.value.length;
}

let calls: int32 = 1;
while (true) {
	const start = performance.now();
	for (let i: int32 = 0; i < calls; i++) once();
	const elapsed = performance.now() - start;
	if (elapsed >= MIN_MS) {
		console.log(`${Math.round(elapsed * 1000000.0 / calls)} ${sink}`);
		break;
	}
	calls = elapsed < 1.0 ? calls * 16 : Math.ceil(calls * (MIN_MS * 1.2 / elapsed)) as int32;
}
