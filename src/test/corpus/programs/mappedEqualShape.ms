// A mapped or conditional result whose fields are instances of a transparent alias (`Deep<string>`,
// `Id2<string>`) is the same object type as the literal written with the alias bodies: a value moves
// between the two in either direction, at the top level and through a nested field, and written
// literals of one shape stay one type.
// @stdout: y
// @stdout: n
// @stdout: w 2 w
// @stdout: q
// @stdout: l
// @exit: 0

type Deep<U> = U extends string ? U : { [K in keyof U]: Deep<U[K]> };
type Id2<T> = T;
type Wrap<U> = { [K in keyof U]: Id2<U[K]> };
type T1 = { a: string; n: number };

function deep<U>(u: U, made: Deep<U>): Deep<U> { return made; }

const plain: { title: string } = deep({ title: "x" }, { title: "y" });
console.log(plain.title);

const nested: { inner: { title: string } } = deep({ inner: { title: "x" } }, { inner: { title: "n" } });
console.log(nested.inner.title);

const wrapped: Wrap<T1> = { a: "w", n: 2 };
const unwrapped: { a: string; n: number } = wrapped;
const rewrapped: Wrap<T1> = unwrapped;
console.log(unwrapped.a + " " + rewrapped.n + " " + rewrapped.a);

const viaAlias: { a: Id2<string> } = { a: "q" };
const viaBody: { a: string } = viaAlias;
console.log(viaBody.a);

function make(): { title: string } { return { title: "l" }; }
const first: { title: string } = make();
const second: { title: string } = first;
console.log(second.title);
