// guard: an empty array inside a deep Readonly module const built by a call is immortal like the
// rest of the const's graph, so every thread reads it with Ro ops that write nothing.
//
// Reference: a const seq lives in static storage whose payload carries the literal flag, empty or
// not, and is never counted. Here the graph of a call-built const is marked after its initializer
// (ULTRALOCK V0), and that walk must reach the array cells the collector's trace skips while empty.
// C only: JS has no counts.
//
// RED MEANS the immortal walk skipped a len-0 array cell (msOrcTraceRef in runtime/drc.h, the walks
// in std/core/system/drc/immortal.cms), so two threads reading the const race on that cell's count.

extern function msIsImmortal(p: Readonly<Ptr<void>>): boolean;

class Shape {
	kinds: int32[] = [];
	full: int32[] = [1, 2];
}

function make(): Shape {
	return new Shape();
}

const SHAPE: Readonly<Shape> = make();

const emptyImmortal = msIsImmortal(SHAPE.kinds as Readonly<Ptr<void>>);
const fullImmortal = msIsImmortal(SHAPE.full as Readonly<Ptr<void>>);
if (!fullImmortal) throw new Error("the non-empty array of the const is not immortal");
if (!emptyImmortal) throw new Error("the empty array of the const is not immortal");
console.log("GUARD-OK");
