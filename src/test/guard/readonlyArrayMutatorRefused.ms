// GUARD-CHECK-FAIL 'reverse' mutates its receiver, and Readonly<int32[]> is a read-only view
// GUARD-CHECK-FAIL 'fill' mutates its receiver, and Readonly<int32[]> is a read-only view
// GUARD-CHECK-FAIL 'sort' mutates its receiver, and Readonly<int32[]> is a read-only view

class Box { items: int32[] = [3, 1, 2]; }

function byParam(r: Readonly<int32[]>): void {
	r.reverse(); // GUARD-REFUSED
	r.fill(1); // GUARD-REFUSED
	r.sort((a, b) => a - b); // GUARD-REFUSED
}

function byField(b: Readonly<Box>): void {
	b.items.reverse(); // GUARD-REFUSED
	b.items.fill(1); // GUARD-REFUSED
	b.items.sort((x, y) => x - y); // GUARD-REFUSED
}
