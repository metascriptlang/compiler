// @stdout: unknown/46 -> unknown/46
// @stdout: unknown/46 -> unknown/46
// @stdout: object/55 -> string/1
// @exit: 0
// note: a macro reading a parameter or return type node sees the name the author wrote for `unknown` (directly and through an alias) and `object`, the way it sees `string`. The bridge named neither, so a macro printing the type showed `<unmapped-type>`.

import { sig } from "./mac";

type Handle = unknown;
console.log(sig((n: unknown): unknown => n));
console.log(sig((n: Handle): Handle => n));
console.log(sig((n: object): string => ""));
