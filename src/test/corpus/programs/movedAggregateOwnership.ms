// @skip-js: lifecycle hooks run only on the native ownership backend
// @xfail(raiser): a literal with two raising calls holds a call temporary across the second raise and runs its hook on zeros (inbox 2026-12-07-a-raising-call-temporary-held-across-a-second-raise-runs-the-hook-on-zeros; fix: build it in place, after lane s1)
// @stdout: GUARD-OK

import "../../guard/freshAggregateResultTransferredOnce";
import "../../guard/movedValueClearsPlainFields";
import "../../guard/movedScalarDistinctIsDestroyedZeroed";
import "../../guard/aggregateConstructionFailureReleasesFields";
