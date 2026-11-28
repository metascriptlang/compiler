// @stdout: 7000 7000 true true

function roundTrip(): string {
	return BigInt("7".repeat(7000)).toString();
}

const a = spawn(() => roundTrip());
const b = spawn(() => roundTrip());
const first = await a;
const second = await b;
const expected = "7".repeat(7000);
console.log(`${first.length} ${second.length} ${first == expected} ${second == expected}`);
