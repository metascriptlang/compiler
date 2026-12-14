// @stdout: arrow:y
// @stdout: expr:x,y,z
// @stdout: funcExpr:2
// note: an arrow function or function expression takes a rest parameter, as a declaration does: the
// name reads inside the body as the packed array, with fixed parameters before it.
const second = (a: string, ...rest: string[]): string => rest[0];
const joined = (...parts: string[]): string => parts.join(",");
const counted = function (...items: int32[]): int32 { return items.length; };
console.log("arrow:" + second("x", "y"));
console.log("expr:" + joined("x", "y", "z"));
console.log("funcExpr:" + counted(7, 8).toString());
