// INVARIANT: an owner returns the pages of a dirty free big chunk to the OS once the chunk stayed
//   unused for the return age, on any loop turn, and all of them when it releases its region,
//   keeping each chunk's first page. A split's rest keeps the chunk's age and two chunks joined
//   keep the larger one's. A take or an in-place grow re-arms only the front it uses of a
//   discarded chunk; a discarded chunk joins only discarded chunks, is reused before any byte of
//   it is touched again and is never treated as zeroed; a remote big free racing the return
//   lands safely. A small chunk whose cells are all on its own free list stays on its class list, where its
//   class takes it again, until a sweep shelves it and it waits the return age, then joins the big chunks and goes back as they do; one with a cell in another thread's run
//   or in its owner's remote cache stays until that cell is home. A take of a class's first chunk
//   pops at most MS_HEAP_TAKE_POPS queued entries before it carves a page; the carve itself neither pops them nor marks a return
//   due on their account. A timed return does one turn's
//   share of this work (remote cells routed home, emptied chunks shelved, aged chunks released,
//   pages discarded) and the
//   next loop turn takes the rest. Between loop turns an owner reads the clock at every
//   MS_HEAP_CLOCK_EVERY-th big take or free and stamps a freed chunk from its last reading; a
//   loop turn always reads it. A free chunk's neighbours keep their links to it through a turn's cut
//   and a join of discarded chunks; a chunk too small to discard joins a discarded neighbour on
//   either side; a join past the size cap splits at the cap, whichever side was freed first. A loop
//   turn takes back a non-empty inbox, one turn's share at a time, so blocks only other threads
//   freed get their age and due time while the owner idles.
// RED MEANS: a discarded page was touched before reuse (the page source faults), calloc handed
//   out bytes the OS never cleared (the page source leaves 0xa5), a header page was discarded,
//   a chunk went back before its age or stayed after it, a take re-armed pages it did not use,
//   TSan saw a race between a remote free and the return, an emptied small chunk kept its page, one was shelved before the sweep or a sweep shelved more
//   than a turn's share, one take popped more queued entries than its bound, a page carve marked a return due or read the clock for queued entries,
//   a small chunk left while one of its cells was still away, one loop turn did more than its
//   share, work was left that no later turn was due for, a big take or free read the clock
//   before its turn, a loop turn worked from an old reading, a free chunk's link named the wrong
//   chunk, a small chunk beside a discarded left one stayed dirty, a join passed the size cap, or
//   blocks that sat only in the inbox stayed mapped (no due time reported, no pages returned)
//   while the owner idled.
// GUARD-FLAGS -d:allocProbePages -d:allocProbeClock --passC=-DMS_HEAP_USE_MALLOC=0
// GUARD-TSAN
@compile("./fixtures/allocatorIdleChecks.c", "-O2");
@include("./fixtures/allocatorIdleChecks.h");

extern function msAllocatorIdleChecks(): int32;

if (msAllocatorIdleChecks() != 0) {
	throw new Error("allocator idle return failed");
}
console.log("GUARD-OK");
