// @stdout: monotonic never goes back true
// @stdout: monotonic measures a 25 ms wait true
// @stdout: wall clock is after 2026 and before 2100 true
// @stdout: wall clock moves with the monotonic clock true
// @skip-raiser: the Raiser std declares no Date
const JAN_2026_MS = 1767225600000;
const JAN_2100_MS = 4102444800000;

let back = false;
let last = performance.now();
for (let i = 0; i < 100000; i += 1) {
	const t = performance.now();
	if (t < last) back = true;
	last = t;
}
console.log(`monotonic never goes back ${!back}`);

const p0 = performance.now();
const w0 = Date.now();
while (performance.now() < p0 + 25) {}
const p1 = performance.now();
const w1 = Date.now();
console.log(`monotonic measures a 25 ms wait ${p1 - p0 >= 25 && p1 - p0 < 5000}`);
console.log(`wall clock is after 2026 and before 2100 ${w0 > JAN_2026_MS && w1 < JAN_2100_MS}`);
console.log(`wall clock moves with the monotonic clock ${Math.abs((w1 - w0) - (p1 - p0)) < 50}`);
