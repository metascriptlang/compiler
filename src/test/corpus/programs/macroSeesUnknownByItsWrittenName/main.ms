// @stdout: unknown/46 -> unknown/46
// @stdout: unknown/46 -> unknown/46
// @exit: 0
// note: a macro reading a parameter or return type node sees the name the author wrote for `unknown` (directly and through an alias), the way it sees `string`. The bridge did not name it, so a macro printing the type showed `<unmapped-type>`. A value typed `object` is refused, so only `unknown` is written here.

import { sig } from "./mac";

type Handle = unknown;
console.log(sig((n: unknown): unknown => n));
console.log(sig((n: Handle): Handle => n));
