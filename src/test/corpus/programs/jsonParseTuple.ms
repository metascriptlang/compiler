// @stdout: round:a:1
// @stdout: nested:x:2:true
// @stdout: field:k:3:z
// @stdout: length:value: expected 2 elements, got 1; field '[0]': expected string, got null; field '[1]': expected int, got null
// @stdout: kind:field '[0]': expected string, got int; field '[1]': expected int, got string
// @stdout: root:expected array at top level, got object; field '[0]': expected string, got null; field '[1]': expected int, got null
// @stdout: nested-length:field '[1]': expected 2 elements, got 3; field '[1][0]': expected int, got null; field '[1][1]': expected boolean, got null
// @stdout: object-root:expected object at top level, got array
// note: a tuple decodes from a JSON array element by element through the strict macro, a nested tuple and a tuple struct
// field included; a wrong length, a wrong element kind and a non-array root are errors naming their path, and an
// object root for a struct still reports as before.
interface Holder { id: string; pair: [int32, string]; }

const source: [string, int32] = ["a", 1];
const round = JSON.parse<[string, int32]>(JSON.stringify(source));
if (round.ok) console.log("round:" + round.value[0] + ":" + round.value[1].toString());

const nested = JSON.parse<[string, [int32, boolean]]>("[\"x\",[2,true]]");
if (nested.ok) console.log("nested:" + nested.value[0] + ":" + nested.value[1][0].toString() + ":" + nested.value[1][1].toString());

const holder = JSON.parse<Holder>("{\"id\":\"k\",\"pair\":[3,\"z\"]}");
if (holder.ok) console.log("field:" + holder.value.id + ":" + holder.value.pair[0].toString() + ":" + holder.value.pair[1]);

const short = JSON.parse<[string, int32]>("[\"a\"]");
if (!short.ok) console.log("length:" + short.error);
const wrongKind = JSON.parse<[string, int32]>("[1,\"a\"]");
if (!wrongKind.ok) console.log("kind:" + wrongKind.error);
const notArray = JSON.parse<[string, int32]>("{}");
if (!notArray.ok) console.log("root:" + notArray.error);
const deep = JSON.parse<[string, [int32, boolean]]>("[\"x\",[2,true,false]]");
if (!deep.ok) console.log("nested-length:" + deep.error);
const objectRoot = JSON.parse<Holder>("[1]");
if (!objectRoot.ok) console.log("object-root:" + objectRoot.error);
