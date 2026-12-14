// INVARIANT: ULTRALOCK M10 and M11. Each thread allocates from its own region; a free from
//   another thread reaches the owner as a pointer in a batch, without a write to the block, and
//   the owner frees it, a batch in runs of one chunk with the counts, lists and queue entries
//   one-by-one frees would leave, a refusal ending its run and a receive budget counting blocks,
//   and reuses those cells and big chunks; a second free is refused once,
//   whichever threads made the two frees and whether they raced; a small chunk another thread
//   emptied returns to the big-chunk pool on the owner's next return; a runtime thread that
//   exits releases its region, whose cells stay valid and whose pending frees the next thread
//   adopts; a foreign thread that exits without a release
//   leaves its cells freeable from any thread; two owners whose batches share an open slot each
//   receive only their own blocks from a thread that has a region and from one that acquires it
//   at its first free.
// RED MEANS: a remote free touched the owner's region or the block, the owner never took remote
//   frees back, a run left a count, list or queue entry other than one-by-one frees do, a refusal
//   left cells before it unfreed, a budget counted runs, a second free went through or was refused twice,
//   a remotely emptied small chunk kept its page,
//   a retired region was lost or adopted twice, a batch carried a block of another owner, or TSan saw a race on the shared lists.
// GUARD-FLAGS -d:allocProbePages --passC=-DMS_HEAP_USE_MALLOC=0 --passC=-DMS_HEAP_KEPT_FIRST_PAGES=2
// GUARD-TSAN
@compile("./fixtures/allocatorThreadChecks.c", "-O2");
@include("./fixtures/allocatorThreadChecks.h");

extern function msAllocatorThreadChecks(): int32;

if (msAllocatorThreadChecks() != 0) {
	throw new Error("allocator thread regions failed");
}
console.log("GUARD-OK");
