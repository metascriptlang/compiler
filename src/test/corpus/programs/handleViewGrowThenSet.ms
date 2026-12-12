// @stdout: 10 204 204
// @xfail(raiser): std/ffi binds C and JS only; comptime holds no foreign address to hand out

import { Handle, VecBox } from "std/ffi";

const b = new VecBox<int32>();
for (let i = 0; i < 4; i += 1) b.items.push(i);
const h = Handle.retain(b);
h.view((v: Readonly<Span<int32>>): void => {
	for (let i = 0; i < 200; i += 1) h.value().items.push(i);
	h.set(0, 10);
});
let seen = 0;
h.view((v: Readonly<Span<int32>>): void => {
	seen = v.length;
});
console.log(`${h.value().items[0]} ${h.value().items.length} ${seen}`);
h.release();
