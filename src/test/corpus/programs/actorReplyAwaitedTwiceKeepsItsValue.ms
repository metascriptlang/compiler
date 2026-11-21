// @stdout: struct: tag-7 5 tag-7 5
// @stdout: string: text-8 text-8
// @stdout: class: 3 3 same=true
// @stdout: array: 1,2,3 1,2,3
// @stdout: once: tag-1 5
// @stdout: all: text-2 text-2 text-2
// @stdout: then: text-3 text-3
// @stdout: in actor: text-4 text-4
// @stdout: unread done
// @exit: 0
// note: a reply future owns its value as an async function's future does, so every await of a stored reply reads the same value and the last release drops it on the sender (old compiler on C: the second await of a struct read garbage, of a string read "", of a class aborted)

struct Msg { tag: string; n: int32; }
class Box { n: int32 = 3; }

actor Svc {
	getM(k: int32): Msg { const m: Msg = { tag: "tag-" + k.toString(), n: 5 }; return m; }
	text(k: int32): string { return "text-" + k.toString(); }
	box(): Box { return new Box(); }
	list(): int32[] { return [1, 2, 3]; }
}

actor Relay {
	twice(svc: Svc): string {
		const p = svc.text(4);
		const a = await p;
		const b = await p;
		return `${a} ${b}`;
	}
}

async function run(): Promise<void> {
	const svc = new Svc();
	const pm = svc.getM(7);
	const m1 = await pm;
	const m2 = await pm;
	console.log(`struct: ${m1.tag} ${m1.n} ${m2.tag} ${m2.n}`);
	const ps = svc.text(8);
	const s1 = await ps;
	const s2 = await ps;
	console.log(`string: ${s1} ${s2}`);
	const pb = svc.box();
	const b1 = await pb;
	const b2 = await pb;
	console.log(`class: ${b1.n} ${b2.n} same=${b1 === b2}`);
	const pl = svc.list();
	const l1 = await pl;
	const l2 = await pl;
	console.log(`array: ${l1.join(",")} ${l2.join(",")}`);
	const once = await svc.getM(1);
	console.log(`once: ${once.tag} ${once.n}`);
	const pa = svc.text(2);
	const both = await Promise.all([pa, pa]);
	console.log(`all: ${both[0]} ${both[1]} ${await pa}`);
	const pt = svc.text(3);
	let t1 = "";
	let t2 = "";
	await pt.then((v: string): void => { t1 = v; });
	await pt.then((v: string): void => { t2 = v; });
	console.log(`then: ${t1} ${t2}`);
	const relay = new Relay();
	console.log(`in actor: ${await relay.twice(svc)}`);
	const unread = svc.text(5);
	await svc.text(6);
	console.log("unread done");
}

await run();
