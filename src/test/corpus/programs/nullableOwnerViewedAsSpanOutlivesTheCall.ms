// A nullable Vec passed to a nullable Span parameter is viewed in place: the callee reads the caller's
// bytes, and the caller's Vec is whole after the call, from a local, a field of a struct a loop holds,
// a parameter's field, and an absent value.
// @stdout: local 6 then 3 | held 6 15 | held after 3 3 | param 6 after 3 | absent -1

function sumOf(bytes: Readonly<Span<uint8>> | null): int32 {
	if (bytes === null) return -1;
	let total = 0;
	for (let i = 0; i < bytes.length; i++) total += bytes[i] as int32;
	return total;
}

function pairOf(before: Readonly<Span<uint8>> | null, after: Readonly<Span<uint8>> | null): string {
	return `${sumOf(before)} ${sumOf(after)}`;
}

struct Touch {
	before: Vec<uint8> | null;
	after: Vec<uint8> | null;
}

function viaLocal(): string {
	const local: Vec<uint8> | null = [1, 2, 3];
	const got = sumOf(local);
	return `local ${got} then ${local === null ? -1 : local.length}`;
}

function viaHeld(touches: Vec<Touch>): string {
	let out = "";
	for (const held of touches) out += pairOf(held.before, held.after);
	const first = touches[0];
	return `held ${out} | held after ${first.before === null ? -1 : first.before.length} ${first.after === null ? -1 : first.after.length}`;
}

function viaParam(t: Touch): string {
	const got = sumOf(t.before);
	return `param ${got} after ${t.before === null ? -1 : t.before.length}`;
}

function viaAbsent(): string {
	const none: Vec<uint8> | null = null;
	return `absent ${sumOf(none)}`;
}

const touches: Vec<Touch> = [{ before: [1, 2, 3], after: [4, 5, 6] }];
console.log(`${viaLocal()} | ${viaHeld(touches)} | ${viaParam({ before: [1, 2, 3], after: null })} | ${viaAbsent()}`);
