struct Top { id: int32; }

let seen = "";

function onDestroy(this ref t: Top): void {
	if (t.id != 0) seen = seen + `destroy${t.id} `;
}

function mkTop(i: int32): Top {
	seen = seen + `mk${i} `;
	return { id: i };
}

function pick(): int32 { return 2; }

const a = pick();
if (a == 0) { seen = seen + "zero "; }
else if (mkTop(1).id == 5) { seen = seen + "one "; }
else if (a == 2 || mkTop(2).id == 2) { seen = seen + "two "; }
else { seen = seen + "else "; }
if (a == 5 || mkTop(3).id == 3) { seen = seen + "three "; }
seen = seen + "end ";

export function topTrace(): string { return seen; }
