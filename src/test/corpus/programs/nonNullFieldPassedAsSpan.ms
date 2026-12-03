// A field read through a non-null assertion is a place: passed to a Span parameter or sliced, it is viewed
// in place and read twice for its data and length, with no temporary that owns the caller's Vec.
// @stdout: 10 5 4 | 10 after 4 | - 

class Batch {
	head: Vec<uint8> = [1, 2, 3, 4];
}

struct Holder {
	batch: Batch | null;
}

function total(bytes: Readonly<Span<uint8>>): int32 {
	let sum: int32 = 0;
	for (const b of bytes) sum += b as int32;
	return sum;
}

function run(batch: Batch | null): string {
	if (batch === null) return "-";
	return `${total(batch!.head)} ${total(batch!.head[1..3])} ${batch!.head.length}`;
}

function viaHolder(h: Holder): string {
	if (h.batch === null) return "-";
	const got = total(h.batch!.head);
	return `${got} after ${h.batch!.head.length}`;
}

console.log(`${run(new Batch())} | ${viaHolder({ batch: new Batch() })} | ${run(null)} `);
