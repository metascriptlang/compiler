class Small { v: int32; constructor(v: int32) { this.v = v; } }
class Large { v: float64; w: string; constructor(v: float64) { this.v = v; this.w = `w${v}`; } }

async function small(): Promise<Small> { await sleepAsync(20); return new Small(7); }
async function large(): Promise<Large> { await sleepAsync(1); return new Large(0.5); }
async function word(): Promise<string> { await sleepAsync(1); return "word" + "s"; }
async function narrow(): Promise<int32> { await sleepAsync(1); return 11; }
async function wide(): Promise<int64> { await sleepAsync(20); return 12; }
async function fails(): Promise<int32> { await sleepAsync(1); throw new Error("failed"); }

const raced = await Promise.race([wide(), word()]);
console.log(typeof raced === "string" ? `text ${raced}` : `number ${raced}`);
const first = await Promise.any([fails(), word()]);
console.log(typeof first === "string" ? `text ${first}` : `number ${first}`);
const settled = await Promise.race([9, word()]);
console.log(typeof settled === "string" ? `text ${settled}` : `number ${settled}`);
console.log(await Promise.race([3, narrow()]));
console.log(await Promise.race([wide(), narrow()]));
const held = await Promise.any([small(), large()]);
console.log(held instanceof Large ? `${held.v} ${held.w}` : "small");
async function side(n: int32): Promise<"left" | "right"> { await sleepAsync(n); return n > 10 ? "left" : "right"; }
const named: "left" | "right" = await Promise.race([side(20), side(1)]);
console.log(named);
console.log(await Promise.race([8]));
try {
	await Promise.race([fails(), small()]);
} catch (e) {
	console.log(e.message);
}
