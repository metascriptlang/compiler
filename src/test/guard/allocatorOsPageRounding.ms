// INVARIANT: ULTRALOCK M10. When the OS page is larger than the heap's 4 KiB page (16 KiB on Apple
//   silicon, 64 KiB on some arm64 Linux), a discard of a range covers only the whole OS pages
//   inside it and never a byte outside it, and a reuse covers every OS page the range touches,
//   because madvise and mprotect refuse a range not aligned to the OS page and a page a discard
//   could not cover was never discarded. Read through copies of allocatorPages.c whose OS page
//   size is set by the probe; the Windows page source has no such rounding and passes unchecked.
// RED MEANS: a discard reached a byte outside its range or skipped an OS page wholly inside it, or
//   a reuse left an OS page its range touches unprotected-for-use, so a page the heap then writes
//   still faults or stays discarded.
@compile("./fixtures/allocatorOsPageChecks.c", "-O2");
@include("./fixtures/allocatorOsPageChecks.h");

extern function msAllocatorOsPageChecks(): int32;

if (msAllocatorOsPageChecks() != 0) {
	throw new Error("allocator OS page rounding failed");
}
console.log("GUARD-OK");
