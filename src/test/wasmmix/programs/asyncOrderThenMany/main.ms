// @stdout: a1
// @stdout: j1
// @stdout: b1
// @stdout: k1
// @stdout: c1
// @stdout: a2
// @stdout: j2
// @stdout: b2
// @stdout: k2
// @stdout: c2
// @stdout: a3
// @stdout: j3
// @stdout: b3
// @stdout: k3
// @stdout: c3
import { a, b, c } from "./asyncOrderThenManyWasm";

function chain(n: string): void {
	Promise.resolve(0).then(() => { console.log(`${n}1`); }).then(() => { console.log(`${n}2`); }).then(() => { console.log(`${n}3`); });
}

a();
chain("j");
b();
chain("k");
c();
for (let i = 0; i < 8; i++) await Promise.resolve(0);
