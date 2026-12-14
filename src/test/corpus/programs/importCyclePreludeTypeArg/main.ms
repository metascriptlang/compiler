// @stdout: boom/!
// note: a prelude class used as a type argument in a declaration of a module of an import cycle, read by a module of the cycle entered at it. The argument names the prelude class in every module of the cycle, whatever order the cycle was entered in.
import { Accessor } from "./sig";
import { serverCaught } from "./ssr";

type Fallback = (err: Accessor<Error>) => () => string;

export function errorRows(fallbackOf: Fallback): string {
	const shown = serverCaught(new Error("boom"));
	return fallbackOf(shown)();
}

import { later } from "./comp";
console.log(errorRows((e) => () => e().message + "/") + later());
