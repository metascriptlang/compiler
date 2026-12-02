// @columns: js, mixed
// @stdout: lent 1
// @stdout: ctor 1
// @stdout: member 1
// @stdout: both 1
// @stdout: static 2
// @stdout: static member 2
// @stdout: later 7
// @stdout: done 1
import { build, later } from "./jsFunctionKeptSitesWasm";
import { jsInstall } from "./jsFunctionKeptSitesApi";

jsInstall();
build();
later().then((v: int32): void => {
	console.log(`done ${v}`);
});
