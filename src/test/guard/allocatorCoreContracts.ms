// INVARIANT: ULTRALOCK M10. A chunk request the OS refuses at the grown size and grants at the
//   size asked for yields a chunk of the size asked for, whose header says so, and stops growth.
// RED MEANS: such a chunk's header names the grown size, so the heap trusts pages the OS never
//   granted.
// GUARD-OS bare -d:allocProbePages --passC=-DMS_HEAP_PROBE_PAGES=1 --passC=-DMS_HEAP_USE_MALLOC=0
// GUARD-ASAN
@compile("./fixtures/allocatorCoreChecks.c", "-O3");
@include("./fixtures/bareHeapChecks.h");

extern function msAllocatorCoreChecks(): int32;

if (msAllocatorCoreChecks() != 0) {
	throw new Error("allocator core contracts failed");
}
console.log("GUARD-OK");
