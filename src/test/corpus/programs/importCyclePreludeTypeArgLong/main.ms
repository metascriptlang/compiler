// @stdout: boom/!
// note: the cycle of importCyclePreludeTypeArg one module longer.
import { Accessor } from "./sig";
import { serverCaught } from "./ssr";

type Fallback = (err: Accessor<Error>) => () => string;

export function errorRows(fallbackOf: Fallback): string {
	const shown = serverCaught(new Error("boom"));
	return fallbackOf(shown)();
}

import { later } from "./comp";
console.log(errorRows((e) => () => e().message + "/") + later());
