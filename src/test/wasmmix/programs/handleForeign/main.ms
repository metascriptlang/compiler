// @modes: dev, release
// danger drops the argument checks of foreign callers and JS calls by contract, so this prints something else there
// @stdout: 7
// @stdout: 3 pc=3 1 2 3
// @foreign-stdout: method: ok 5
// @foreign-stdout: field: ok 5
// @foreign-stdout: field write: ok 9
// @foreign-stdout: enum field: ok set
// @foreign-stdout: enum field range: RangeError: Counter.mode: parameter 'value' expected Mode, got 7
// @foreign-stdout: string and enum: ok pc=9 2 1
// @foreign-stdout: wrong type: TypeError: Counter.bump: parameter 'by' expected int32, found string
// @foreign-stdout: range: RangeError: Counter.bump: parameter 'by' expected int32, got 1099511627776
// @foreign-stdout: missing: TypeError: Counter.bump: parameter 'by' expected int32, found undefined
// @foreign-stdout: fraction: RangeError: Counter.bump: parameter 'by' expected int32, got 1.5
// @foreign-stdout: enum range: RangeError: Counter.named: parameter 'm' expected Mode, got 9
// @foreign-stdout: string type: TypeError: Counter.named: parameter 'prefix' expected string, found number
// @foreign-stdout: struct: ok 9
// @foreign-stdout: struct field: TypeError: Counter.move: parameter 'to' field 'x' expected int32, found string
// @foreign-stdout: struct missing: TypeError: Counter.move: parameter 'to' expected object, found undefined
// @foreign-stdout: unused field: ok x
// @foreign-stdout: unused method: ok 0
// @foreign-stdout: unused method enum: ok 10
// @foreign-stdout: unused method enum range: RangeError: Counter.tint: parameter 'm' expected Mode, got 9
// @foreign-stdout: accessor read: ok 18
// @foreign-stdout: accessor write: ok 4
// @foreign-stdout: accessor wrong type: TypeError: Counter.twice: parameter 'v' expected int32, found string
// @foreign-stdout: missing member: ok undefined
// @foreign-stdout: missing write: TypeError: Cannot add property nothing, object is not extensible
// @foreign-stdout: handle: ok 4
// @foreign-stdout: other class: TypeError: read: parameter 'h' expected Handle<Counter>, got Handle<Gauge>
// @foreign-stdout: not a handle: TypeError: read: parameter 'h' expected Handle<Counter> returned by a @wasm function
// @foreign-stdout: proxy as handle: TypeError: read: parameter 'h' expected Handle<Counter> returned by a @wasm function
// @foreign-stdout: after state: ok 4
// @foreign-stdout: method after release: Error: use of Handle<Counter> created at handleForeignWasm.ms:79 after release
// @foreign-stdout: field after release: Error: use of Handle<Counter> created at handleForeignWasm.ms:79 after release
// @foreign-stdout: write after release: Error: use of Handle<Counter> created at handleForeignWasm.ms:79 after release
// @foreign-stdout: handle after release: Error: use of Handle<Counter> created at handleForeignWasm.ms:79 after release
// @foreign-stdout: release twice: Error: release of Handle<Counter> created at handleForeignWasm.ms:79: already released
// @foreign-stdout: derived method: ok 9
// @foreign-stdout: derived field: ok 7
// @foreign-stdout: derived own field: ok 1
// @foreign-stdout: derived override: ok derived
// @foreign-stdout: derived write: ok 5
// @foreign-stdout: derived wrong type: TypeError: Derived.shade: parameter 'by' expected int32, found string
import { Handle } from "std/ffi";
import { open, Mode } from "./handleForeignWasm";
export { make, gauge, read, derived } from "./handleForeignWasm";

const h = open(5);
console.log(`${h.value().bump(2)}`);
h.value().n = 3;
h.value().mode = Mode.Busy;
console.log(`${h.value().n} ${h.value().named("p", Mode.Done)} ${h.value().move({ x: 1, y: 2 })}`);
h.release();
