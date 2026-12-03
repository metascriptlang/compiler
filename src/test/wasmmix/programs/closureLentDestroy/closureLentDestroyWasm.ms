when (js) {
	extern function jsTwice(f: () => int32): int32
		from "((f) => f() + f())(#)";
}

class Owner { id: int32 = 0; }

function onDestroy(this o: Owner): void {
	if (o.id != 0) console.log(`owner ${o.id} released`);
}

function reader(id: int32): () => int32 {
	const o = new Owner();
	o.id = id;
	return (): int32 => o.id;
}

@wasm
export function lend(id: int32): int32 {
	const total = jsTwice(reader(id));
	console.log("lent call returned");
	return total;
}
