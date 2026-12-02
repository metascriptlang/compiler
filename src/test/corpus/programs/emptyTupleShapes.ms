// @stdout: param:[]
// @stdout: variable:[]
// @stdout: field:[]
// @stdout: element:2:[]
// @stdout: capture:[]
// @stdout: returned:[]
// note: the empty tuple `[]` is a value type with no elements; every place a tuple can sit takes it,
// the same as an inferred zero-length rest tuple, and it encodes as the empty JSON array.
interface Holder { tag: string; none: []; }

function take(e: []): string { return "param:" + JSON.stringify(e); }
function make(): [] { return []; }

const variable: [] = [];
const holder: Holder = { tag: "h", none: [] };
const elements: Array<[]> = [[], []];
const capture = (): string => "capture:" + JSON.stringify(variable);

console.log(take([]));
console.log("variable:" + JSON.stringify(variable));
console.log("field:" + JSON.stringify(holder.none));
console.log("element:" + elements.length.toString() + ":" + JSON.stringify(elements[1]));
console.log(capture());
console.log("returned:" + JSON.stringify(make()));
