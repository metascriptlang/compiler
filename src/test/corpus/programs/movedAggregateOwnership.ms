// @skip-js: lifecycle hooks run only on the native ownership backend
// @xfail(raiser): prints 'GUARD-FAIL elements elements|destroy R 4|destroy R 3|' where C prints GUARD-OK
// @stdout: GUARD-OK

import "../../guard/freshAggregateResultTransferredOnce";
import "../../guard/movedValueClearsPlainFields";
import "../../guard/movedScalarDistinctIsDestroyedZeroed";
import "../../guard/aggregateConstructionFailureReleasesFields";
