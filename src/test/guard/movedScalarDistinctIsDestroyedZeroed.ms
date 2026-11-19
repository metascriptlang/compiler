type Handle = distinct int32;
let observations: string = "";
let highestOpen: int32 = 100;

function onDestroy(this handle: Handle): void {
	observations += (handle as int32).toString() + "|";
}

function open(id: int32): Handle {
	if (id > highestOpen) throw new Error("no such handle");
	return id as Handle;
}

function transferWhereACallCanRaise(): void {
	let source = open(12);
	const taken = move source;
	if ((taken as int32) != 12) {
		console.log("GUARD-FAIL moved handle");
		process.exit(1);
	}
}

transferWhereACallCanRaise();
if (observations != "12|0|") {
	console.log("GUARD-FAIL scalar " + observations);
	process.exit(1);
}
console.log("GUARD-OK");
