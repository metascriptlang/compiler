// @serial

function square(n: int32): int32 { return n * n; }
function label(n: int32): string { return `n${n}`; }
async function word(): Promise<string> { await sleepAsync(1); return "word" + "s"; }

async function bound(): Promise<string> {
	const [a, b] = await Promise.all([spawn((): string => label(1)), spawn((): int32 => square(2))]);
	const handle = spawn((): int32 => square(3));
	const [c, d] = await Promise.all([handle, word()]);
	return `${a},${b},${c},${d}`;
}
async function returned(): Promise<[string, int32]> {
	return await Promise.all([spawn((): string => label(5)), spawn((): int32 => square(5))]);
}

console.log(await bound());
const r = await returned();
console.log(`${r[0]},${r[1]}`);
