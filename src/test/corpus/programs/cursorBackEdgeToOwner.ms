// @stdout: kid 1 up root|kid 2 up root|owned owner owner 1
class Parent { name: string = "root"; kids: Vec<Owned<Kid>> = []; }
class Kid { id: int32 = 0; up: Cursor<Parent> | null = null; }

function adopt(p: Parent, id: int32): void {
	const k = new Kid();
	k.id = id;
	k.up = p;
	p.kids.push(k);
}

function tree(): string {
	const p = new Parent();
	adopt(p, 1);
	adopt(p, 2);
	const lines: string[] = [];
	for (const k of p.kids) {
		const up = k.up;
		lines.push("kid " + k.id.toString() + " up " + (up != null ? up.name : "none"));
	}
	return lines.join("|");
}

function owned(): string {
	const p: Owned<Parent> = new Parent();
	p.name = "owner";
	const view: Cursor<Parent> = p;
	const k = new Kid();
	k.id = 3;
	k.up = p;
	p.kids.push(k);
	const up = p.kids[0].up;
	return "owned " + view.name + " " + (up != null ? up.name : "none") + " " + p.kids.length.toString();
}

console.log(tree() + "|" + owned());
