// @stdout: 1 1 1 1 3
// note: a module const object literal whose only actor-handle field is null bakes into static data; the handle owns nothing, so the interface holding it has no destroy, yet the baked cell's teardown asked for one and the C build threw "type-bound op destroy ... is used before it was lifted". Variants: a null literal, `null as Counter | null`, a local narrowed to null, and a second plain field beside the handle.

actor Counter { n: int32 = 0; }

interface Holder { c: Counter | null; }

interface Pair { c: Counter | null; n: int32; }

const nothing: Counter | null = null;
const literal: Holder = { c: null };
const cast: Holder = { c: null as Counter | null };
const narrowed: Holder = { c: nothing };
const pair: Pair = { c: null, n: 3 };

console.log(literal.c == null ? 1 : 0, cast.c == null ? 1 : 0, narrowed.c == null ? 1 : 0, pair.c == null ? 1 : 0, pair.n);
