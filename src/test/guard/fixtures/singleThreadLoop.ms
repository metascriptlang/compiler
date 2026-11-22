import { sleepAsync } from "std/core/promise";

const fired: string[] = [];
setTimeout(() => { fired.push("t20"); }, 20);
setTimeout(() => { fired.push("t5"); }, 5);
const cancelled = setTimeout(() => { fired.push("never"); }, 8);
clearTimeout(cancelled);
let ticks = 0;
const interval: number = setInterval(() => {
	ticks += 1;
	if (ticks == 3) clearInterval(interval);
}, 2);

async function slot(i: int32): Promise<int32> {
	await sleepAsync(i % 7);
	return i;
}

async function hop(i: int32): Promise<int32> {
	return i;
}

async function main(): Promise<void> {
	const sleeping: Promise<int32>[] = [];
	for (let i: int32 = 0; i < 40; i++) sleeping.push(slot(i));
	let sleepSum: int32 = 0;
	for (const v of await Promise.all(sleeping)) sleepSum += v;
	const hopping: Promise<int32>[] = [];
	for (let i: int32 = 0; i < 300; i++) hopping.push(hop(i));
	let hopSum: int32 = 0;
	for (const v of await Promise.all(hopping)) hopSum += v;
	await sleepAsync(40);
	console.log(`sleep=${sleepSum} hop=${hopSum} fired=${fired.join(",")} ticks=${ticks}`);
}

await main();
