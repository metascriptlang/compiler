// @stdout: then 4
// @stdout: then 4
// @stdout: url 2
// @stdout: str hi
// note: `.then` on a Promise of a distinct picked its runtime entry from the distinct's own kind, so a distinct int32 or class fell to the untyped entry and the callback never ran; the future's storage was already chosen from the base type.
class Obj { id: int32 = 0; }
type Held = distinct Obj;
type Code = distinct int32;
type Url = distinct int32;
type Name = distinct string;

function mk(id: int32): Obj { const o = new Obj(); o.id = id; return o; }

new Promise<Held>((resolve, reject) => { resolve(mk(4) as Held); })
	.then((x: Held): void => { console.log(`then ${(x as Obj).id}`); });
new Promise<Code>((resolve, reject) => { resolve(4 as Code); })
	.then((x: Code): void => { console.log(`then ${(x as int32)}`); });
Promise.resolve(2 as Url).then((x: Url): void => { console.log(`url ${(x as int32)}`); });
Promise.resolve("hi" as Name).then((x: Name): void => { console.log(`str ${(x as string)}`); });
