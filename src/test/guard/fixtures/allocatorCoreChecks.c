#define MSOS_BARE 1
#undef MS_HEAP_USE_MALLOC
#define MS_HEAP_USE_MALLOC 0
#undef MS_ALLOCATOR_H
#define msHeapAlloc msHeapProbeAlloc
#define msHeapCalloc msHeapProbeCalloc
#define msHeapAlloc0 msHeapProbeAlloc0
#define msHeapRealloc msHeapProbeRealloc
#define msHeapRealloc0 msHeapProbeRealloc0
#define msHeapFree msHeapProbeFree
#define msHeapReset msHeapProbeReset
#define msHeapThreadRelease msHeapProbeThreadRelease
#define msHeapThreadFlush msHeapProbeThreadFlush
#define msHeapTryAllocPages msHeapProbeTryAllocPages
#define msHeapDeallocPages msHeapProbeDeallocPages
#define msHeapResetPages msHeapProbeResetPages
#define msHeapOutOfMemory msHeapProbeOutOfMemory
#define msHeapFreedTwice msHeapProbeFreedTwice
#include "../../../../runtime/allocator.c"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <setjmp.h>

static const char* phase;
#define CHECK(x) do { if (!(x)) { fprintf(stderr, "GUARD-FAIL allocator %s line %d: %s\n", phase, __LINE__, #x); abort(); } } while (0)

_Alignas(4096) static unsigned char ram[256 * 1024];
static unsigned char used[64];
static size_t requests;
static size_t refuseAbove;
static size_t refusedGrowths;
static unsigned fatals;
static int expectingOOM;
static jmp_buf oom;

_Noreturn void msHeapOutOfMemory(void) {
	++fatals;
	if (expectingOOM) longjmp(oom, 1);
	fprintf(stderr, "GUARD-FAIL allocator %s: unexpected OOM\n", phase);
	abort();
}

static unsigned refusals;
static int expectingRefusal;
static jmp_buf refusal;

_Noreturn void msHeapFreedTwice(void* p) {
	++refusals;
	if (expectingRefusal) longjmp(refusal, 1);
	fprintf(stderr, "GUARD-FAIL allocator %s: the free of %p was refused\n", phase, p);
	abort();
}

static void freeIsRefused(void* p) {
	unsigned before = refusals;
	expectingRefusal = 1;
	if (!setjmp(refusal)) msHeapFree(p);
	expectingRefusal = 0;
	CHECK(refusals == before + 1);
}

static void reallocIsRefused(void* p, size_t newSize) {
	unsigned before = refusals;
	expectingRefusal = 1;
	if (!setjmp(refusal)) msHeapRealloc(p, 0, newSize);
	expectingRefusal = 0;
	CHECK(refusals == before + 1);
}

void* msHeapTryAllocPages(size_t bytes) {
	++requests;
	CHECK(bytes && bytes % 4096 == 0);
	if (refuseAbove && bytes > refuseAbove) { ++refusedGrowths; return NULL; }
	size_t pages = bytes / 4096;
	for (size_t i = 0; pages <= 64 && i <= 64 - pages; ++i) {
		size_t j = 0;
		while (j < pages && !used[i + j]) ++j;
		if (j == pages) {
			memset(used + i, 1, pages);
			memset(ram + i * 4096, 0xa5, bytes);
			return ram + i * 4096;
		}
	}
	return NULL;
}

void msHeapDeallocPages(void* p, size_t bytes) {
	size_t page = ((unsigned char*)p - ram) / 4096;
	CHECK(page + bytes / 4096 <= 64);
	memset(used + page, 0, bytes / 4096);
}

void msHeapResetPages(void) { memset(used, 0, sizeof(used)); }

static void checkBytes(const unsigned char* p, size_t size, unsigned char value) {
	for (size_t i = 0; i < size; ++i) CHECK(p[i] == value);
}

int32_t msAllocatorCoreChecks(void) {
	phase = "bootstrap";
	unsigned char* boot = msHeapAlloc(16);
	CHECK(boot && (uintptr_t)boot % 16 == 0);
	msHeapFree(boot);
	size_t pages = 0;
	for (size_t i = 0; i < 64; ++i) pages += used[i] != 0;
	CHECK(pages == 17 && requests == 2);

	phase = "right coalescing chain";
	unsigned char* a = msHeapAlloc(12000);
	unsigned char* b = msHeapAlloc(12000);
	unsigned char* c = msHeapAlloc(12000);
	size_t before = requests;
	msHeapFree(c);
	msHeapFree(b);
	msHeapFree(a);
	size_t mergedSize = 14 * 4096 - sizeof(msHeapBig);
	unsigned char* merged = msHeapAlloc(mergedSize);
	CHECK(merged == a && requests == before);
	memset(merged, 0x33, mergedSize);
	checkBytes(merged, mergedSize, 0x33);
	msHeapFree(merged);

	phase = "frees in rising address order join";
	msHeapChunk* home = msHeapPage(merged);
	unsigned char* ra = msHeapAlloc(12000);
	unsigned char* rb = msHeapAlloc(12000);
	unsigned char* rc = msHeapAlloc(12000);
	CHECK(msHeapPage(ra) == home && (unsigned char*)msHeapPage(rb) == (unsigned char*)home + 3 * 4096);
	CHECK((unsigned char*)msHeapPage(rc) == (unsigned char*)home + 6 * 4096);
	msHeapFree(ra);
	msHeapFree(rb);
	msHeapFree(rc);
	unsigned char* joined = msHeapAlloc(mergedSize);
	CHECK(joined == merged && requests == before);
	msHeapFree(joined);

	phase = "a join tells the right neighbour its new left size";
	ra = msHeapAlloc(12000);
	rb = msHeapAlloc(12000);
	rc = msHeapAlloc(12000);
	msHeapFree(rb);
	msHeapFree(ra);
	CHECK((msHeapPage(rc)->prevSize & ~(size_t)1) == 6 * 4096);
	msHeapFree(rc);
	joined = msHeapAlloc(mergedSize);
	CHECK(joined == merged && requests == before);
	msHeapFree(joined);

	phase = "a left size that is not the left chunk's joins nothing";
	ra = msHeapAlloc(12000);
	rb = msHeapAlloc(12000);
	rc = msHeapAlloc(12000);
	msHeapFree(ra);
	msHeapPage(rc)->prevSize = 6 * 4096 | 1;
	msHeapFree(rc);
	CHECK(home->size == 3 * 4096);
	msHeapFree(rb);
	joined = msHeapAlloc(mergedSize);
	CHECK(joined == merged && requests == before);
	msHeapFree(joined);

	phase = "left coalescing after a split names the neighbour";
	unsigned char* x = msHeapAlloc(2 * 4096 - sizeof(msHeapBig));
	unsigned char* y = msHeapAlloc(2 * 4096 - sizeof(msHeapBig));
	CHECK(x == a && y == a + 2 * 4096);
	msHeapFree(x);
	unsigned char* z = msHeapAlloc(4096 - sizeof(msHeapBig));
	CHECK(z == a);
	msHeapFree(y);
	unsigned char* w = msHeapAlloc(mergedSize);
	CHECK(w == a + 4096 && requests == before);
	msHeapFree(w);
	msHeapFree(z);
	CHECK(msHeapAlloc(mergedSize) == a && requests == before);
	msHeapFree(a);

	phase = "class and page boundaries";
	const size_t sizes[] = {0,1,15,16,17,31,32,33,63,64,65,127,128,129,255,256,257,511,512,513,1007,1008,1009,1023,1024,1025,2015,2016,2017,2031,2032,2033,4015,4016,4017,4031,4032,4033,4047,4048,4049,4095,4096,4097,8191,8192,8193,16335,16336,16337};
	for (size_t i = 0; i < sizeof(sizes) / sizeof(*sizes); ++i) {
		unsigned char* p = msHeapAlloc(sizes[i]);
		CHECK(p && (uintptr_t)p % 16 == 0);
		memset(p, 0x71, sizes[i]);
		checkBytes(p, sizes[i], 0x71);
		msHeapFree(p);
	}

	phase = "arbitrary-order reuse";
	void* cells[128];
	for (unsigned round = 0; round < 20; ++round) {
		for (unsigned i = 0; i < 128; ++i) {
			cells[i] = msHeapAlloc(96);
			CHECK(cells[i]);
			memset(cells[i], (int)i, 96);
		}
		size_t reuseRequests = requests;
		for (unsigned i = 0; i < 128; ++i) {
			unsigned at = (i * 37) % 128;
			checkBytes(cells[at], 96, (unsigned char)at);
			msHeapFree(cells[at]);
		}
		for (unsigned i = 0; i < 128; ++i) cells[i] = msHeapAlloc(96);
		CHECK(requests == reuseRequests);
		for (unsigned i = 0; i < 128; ++i) msHeapFree(cells[(i * 53) % 128]);
	}

	phase = "dirty reuse is zeroed";
	unsigned char* dirty = msHeapAlloc(15);
	memset(dirty, 0xf7, 15);
	msHeapFree(dirty);
	unsigned char* clean = msHeapCalloc(3, 5);
	CHECK(clean == dirty);
	checkBytes(clean, 15, 0);
	msHeapFree(clean);

	phase = "a one-object zeroing take clears dirty memory at the edges of the small classes";
	static const size_t edges[] = {1, 16, 32, 4032, 4033, 65536};
	for (unsigned i = 0; i < sizeof(edges) / sizeof(edges[0]); ++i) {
		unsigned char* stale = msHeapAlloc(edges[i]);
		memset(stale, 0xf7, edges[i]);
		msHeapFree(stale);
		unsigned char* cleared = msHeapAlloc0(edges[i]);
		checkBytes(cleared, edges[i], 0);
		msHeapFree(cleared);
	}

	phase = "realloc copies the block, not the caller's old size";
	unsigned char* whole = msHeapAlloc(100);
	for (unsigned i = 0; i < 100; ++i) whole[i] = (unsigned char)(i + 1);
	whole = msHeapRealloc(whole, 10, 5000);
	for (unsigned i = 0; i < 100; ++i) CHECK(whole[i] == (unsigned char)(i + 1));
	msHeapFree(whole);

	phase = "realloc keeps a block that still fits with at most half of it unused";
	unsigned char* fit = msHeapAlloc(100);
	CHECK(msHeapRealloc(fit, 100, 112) == fit);
	CHECK(msHeapRealloc(fit, 112, 56) == fit);
	unsigned char* moved = msHeapRealloc(fit, 56, 40);
	CHECK(moved != fit);
	msHeapFree(moved);

	phase = "realloc grows a big chunk into its free right neighbour";
	size_t twoPages = 2 * 4096 - sizeof(msHeapBig);
	unsigned char* grow = msHeapAlloc(twoPages);
	for (size_t i = 0; i < twoPages; ++i) grow[i] = (unsigned char)i;
	size_t growRequests = requests;
	unsigned char* grown = msHeapRealloc(grow, twoPages, 5 * 4096 - sizeof(msHeapBig));
	CHECK(grown == grow && requests == growRequests);
	CHECK(msHeapPage(grown)->size == 5 * 4096);
	for (size_t i = 0; i < twoPages; ++i) CHECK(grown[i] == (unsigned char)i);
	unsigned char* after = msHeapAlloc(4096 - sizeof(msHeapBig));
	CHECK(after == grown + 5 * 4096);
	msHeapFree(after);
	msHeapFree(grown);

	phase = "a chunk grown in place without a split tells its right neighbour, so a free of the neighbour joins it";
	unsigned char* gx = msHeapAlloc(2 * 4096 - sizeof(msHeapBig));
	unsigned char* gy = msHeapAlloc(4096 - sizeof(msHeapBig));
	unsigned char* gr = msHeapAlloc(3 * 4096 - sizeof(msHeapBig));
	CHECK((unsigned char*)msHeapPage(gy) == (unsigned char*)msHeapPage(gx) + 2 * 4096);
	CHECK((unsigned char*)msHeapPage(gr) == (unsigned char*)msHeapPage(gy) + 4096);
	msHeapFree(gy);
	CHECK(msHeapRealloc(gx, 2 * 4096 - sizeof(msHeapBig), 3 * 4096 - sizeof(msHeapBig)) == gx);
	CHECK(msHeapPage(gx)->size == 3 * 4096);
	CHECK((msHeapPage(gr)->prevSize & ~(size_t)1) == 3 * 4096);
	msHeapFree(gx);
	msHeapFree(gr);
	CHECK(!msHeapContains(msHeapHere(), (uintptr_t)msHeapPage(gr)));

	phase = "realloc prefix and zero-size";
	unsigned char* p = msHeapAlloc(512);
	for (unsigned i = 0; i < 512; ++i) p[i] = (unsigned char)i;
	p = msHeapRealloc(p, 512, 4097);
	for (unsigned i = 0; i < 512; ++i) CHECK(p[i] == (unsigned char)i);
	p = msHeapRealloc(p, 4097, 17);
	for (unsigned i = 0; i < 17; ++i) CHECK(p[i] == (unsigned char)i);
	CHECK(msHeapRealloc(p, 17, 0) == NULL);
	p = msHeapRealloc(NULL, 0, 32);
	memset(p, 0xb7, 32);
	expectingOOM = 1;

	phase = "calloc overflow";
	if (!setjmp(oom)) { msHeapCalloc(SIZE_MAX, 2); abort(); }
	phase = "calloc whose product wraps to a small size is refused";
	if (!setjmp(oom)) { msHeapCalloc((size_t)1 << (sizeof(size_t) * 8 - 1), 2); CHECK(!"the product wrapped without a refusal"); }
	phase = "allocation overflow";
	if (!setjmp(oom)) { msHeapAlloc(SIZE_MAX); abort(); }
	phase = "realloc overflow preserves original";
	if (!setjmp(oom)) { msHeapRealloc(p, 32, SIZE_MAX); abort(); }
	checkBytes(p, 32, 0xb7);
	phase = "realloc exhaustion preserves original";
	if (!setjmp(oom)) { msHeapRealloc(p, 32, sizeof(ram)); abort(); }
	checkBytes(p, 32, 0xb7);
	phase = "bounded exhaustion";
	if (!setjmp(oom)) { msHeapAlloc(sizeof(ram)); abort(); }
	CHECK(fatals == 6);
	expectingOOM = 0;
	msHeapFree(p);
	msHeapFree(NULL);

	phase = "reset";
	msHeapReset();
	CHECK(msHeapAlloc(16) == boot);
	msHeapReset();

	phase = "a take that leaves room for another cell keeps its chunk listed, one that fills it unlists it, and each adds its cell to occupied";
	for (unsigned zeroing = 0; zeroing < 2; ++zeroing) {
		enum { FILLING = 1008, FILLING_PER = 4 };
		msHeapReset();
		msHeapRegion* filling = MS_HEAP_REGION(&msHeapOnly);
		size_t occupiedBefore = filling->occupied;
		unsigned char* first = zeroing ? msHeapCalloc(1, FILLING) : msHeapAlloc(FILLING);
		msHeapSmall* fillingHome = (msHeapSmall*)msHeapPage(first);
		for (unsigned i = 1; i < FILLING_PER; ++i) {
			CHECK(filling->small[FILLING / MS_HEAP_ALIGN] == fillingHome);
			unsigned char* next = zeroing ? msHeapCalloc(1, FILLING) : msHeapAlloc(FILLING);
			CHECK(next == first + i * FILLING && filling->occupied == occupiedBefore + (i + 1) * FILLING);
		}
		CHECK(filling->small[FILLING / MS_HEAP_ALIGN] == NULL && fillingHome->free == 0);
		CHECK(filling->occupied == occupiedBefore + FILLING_PER * FILLING);
	}
	msHeapReset();
	unsigned char* onePerChunk = msHeapAlloc(2032);
	CHECK(MS_HEAP_REGION(&msHeapOnly)->small[2032 / MS_HEAP_ALIGN] == NULL);
	msHeapFree(onePerChunk);
	msHeapReset();

	phase = "a cell taken from a class's free list carries a zero mark";
	unsigned char* marked = msHeapAlloc(48);
	unsigned char* markedKeep = msHeapAlloc(48);
	msHeapFree(marked);
	CHECK(msHeapMarkOf((msHeapCell*)marked) != 0);
	CHECK(msHeapAlloc(48) == marked && msHeapMarkOf((msHeapCell*)marked) == 0);
	msHeapFree(marked);
	msHeapFree(markedKeep);
	msHeapReset();

	phase = "a take of no bytes hands out a whole cell of the smallest class";
	for (unsigned zeroing = 0; zeroing < 2; ++zeroing) {
		msHeapReset();
		msHeapRegion* none = MS_HEAP_REGION(&msHeapOnly);
		unsigned char* sized = msHeapAlloc(MS_HEAP_ALIGN);
		size_t occupiedBefore = none->occupied;
		unsigned char* empty = zeroing ? msHeapCalloc(1, 0) : msHeapAlloc(0);
		unsigned char* emptyToo = zeroing ? msHeapCalloc(0, 8) : msHeapAlloc(0);
		CHECK(empty == sized + MS_HEAP_ALIGN && emptyToo == empty + MS_HEAP_ALIGN);
		CHECK(none->occupied == occupiedBefore + 2 * MS_HEAP_ALIGN);
	}
	msHeapReset();

	phase = "a cell taken and freed in turn keeps its chunk at the head of its class";
	enum { CELL = 1008, PER_PAGE = 4, FILL_PAGES = 16, FILL = FILL_PAGES * PER_PAGE };
	msHeapRegion* region = MS_HEAP_REGION(&msHeapOnly);
	unsigned char* turn = msHeapAlloc(CELL);
	msHeapSmall* turnHome = (msHeapSmall*)msHeapPage(turn);
	msHeapFree(turn);
	CHECK(region->small[CELL / MS_HEAP_ALIGN] == turnHome && region->empties == NULL);
	CHECK(msHeapAlloc(CELL) == turn);
	msHeapFree(turn);

	phase = "small chunks emptied in any order feed a big request without an OS request";
	unsigned char* fill[FILL];
	for (unsigned i = 0; i < FILL; ++i) {
		fill[i] = msHeapAlloc(CELL);
		memset(fill[i], (int)i, CELL);
	}
	msHeapChunk* firstPage = msHeapPage(fill[0]);
	for (unsigned i = 0; i < FILL; ++i) CHECK((unsigned char*)msHeapPage(fill[i]) == (unsigned char*)firstPage + i / PER_PAGE * 4096);
	for (unsigned i = 0; i < FILL; ++i) {
		unsigned at = (i * 37) % FILL;
		checkBytes(fill[at], CELL, (unsigned char)at);
		msHeapFree(fill[at]);
	}
	size_t emptied = requests;
	unsigned char* joinedPages = msHeapAlloc(FILL_PAGES * 4096 - sizeof(msHeapBig));
	CHECK(msHeapPage(joinedPages) == firstPage && firstPage->size == FILL_PAGES * 4096 && requests == emptied);
	msHeapFree(joinedPages);

	phase = "a small chunk with one live cell keeps its page";
	for (unsigned i = 0; i < FILL; ++i) fill[i] = msHeapAlloc(CELL);
	enum { KEPT = 5 * PER_PAGE + 1 };
	memset(fill[KEPT], 0x6d, CELL);
	msHeapChunk* keptPage = msHeapPage(fill[KEPT]);
	CHECK((unsigned char*)keptPage == (unsigned char*)firstPage + 5 * 4096);
	for (unsigned i = 0; i < FILL; ++i) if (i != KEPT) msHeapFree(fill[i]);
	emptied = requests;
	unsigned char* behind = msHeapAlloc(10 * 4096 - sizeof(msHeapBig));
	CHECK((unsigned char*)msHeapPage(behind) == (unsigned char*)keptPage + 4096 && requests == emptied);
	unsigned char* across = msHeapAlloc(6 * 4096 - sizeof(msHeapBig));
	CHECK(requests == emptied + 1 && keptPage->size == CELL);
	checkBytes(fill[KEPT], CELL, 0x6d);
	msHeapFree(across);
	msHeapFree(behind);
	msHeapFree(fill[KEPT]);

	phase = "an emptied chunk that left its class serves another class";
	unsigned char* full[PER_PAGE];
	for (unsigned i = 0; i < PER_PAGE; ++i) full[i] = msHeapAlloc(CELL);
	unsigned char* lone = msHeapAlloc(CELL);
	msHeapSmall* shelved = (msHeapSmall*)msHeapPage(lone);
	CHECK(msHeapPage(full[0]) == keptPage && (msHeapChunk*)shelved != keptPage);
	msHeapSmall* kept = (msHeapSmall*)keptPage;
	for (unsigned i = 0; i < PER_PAGE; ++i) msHeapFree(full[i]);
	CHECK(region->empties == NULL && region->emptied == kept && region->small[CELL / MS_HEAP_ALIGN] == shelved);
	emptied = requests;
	unsigned char* other = msHeapAlloc(48);
	unsigned char* otherNext = msHeapAlloc(48);
	CHECK(other == kept->data && otherNext == other + 48 && kept->base.size == 48 && region->empties == NULL);
	CHECK(requests == emptied);
	msHeapFree(other);
	msHeapFree(otherNext);
	msHeapFree(lone);

	phase = "a second free of a small cell is refused and leaves its chunk as it was";
	unsigned char* twice[PER_PAGE];
	for (unsigned i = 0; i < PER_PAGE; ++i) twice[i] = msHeapAlloc(CELL);
	msHeapSmall* cellsHome = (msHeapSmall*)msHeapPage(twice[0]);
	for (unsigned i = 1; i < PER_PAGE; ++i) CHECK((msHeapSmall*)msHeapPage(twice[i]) == cellsHome);
	size_t occupiedBefore = region->occupied;
	msHeapFree(twice[0]);
	freeIsRefused(twice[0]);
	msHeapFree(twice[1]);
	freeIsRefused(twice[0]);
	CHECK(cellsHome->free == 2 * CELL && cellsHome->freeList == (msHeapCell*)twice[1] && region->occupied == occupiedBefore - 2 * CELL);
	memset(twice[2], 0x4c, CELL);
	unsigned char* again = msHeapAlloc(CELL);
	CHECK(again == twice[1]);

	phase = "a live cell whose bytes hold the home mark is freed once, then refused";
	((msHeapCell*)again)->mark = msHeapHomeMark(cellsHome);
	msHeapFree(again);
	CHECK(cellsHome->free == 2 * CELL);
	freeIsRefused(again);
	checkBytes(twice[2], CELL, 0x4c);
	msHeapFree(twice[2]);
	msHeapFree(twice[3]);

	phase = "a free into a chunk whose recorded cell size is zero or not a multiple of the cell step is refused and leaves the chunk as it was";
	unsigned char* sized = msHeapAlloc(CELL);
	unsigned char* sizedNext = msHeapAlloc(CELL);
	msHeapSmall* sizedHome = (msHeapSmall*)msHeapPage(sized);
	CHECK((msHeapSmall*)msHeapPage(sizedNext) == sizedHome);
	size_t sizedOccupied = region->occupied;
	msHeapCell* sizedList = sizedHome->freeList;
	const size_t recorded[] = { 0, 8, 24, 1000 };
	for (size_t i = 0; i < sizeof(recorded) / sizeof(*recorded); ++i) {
		sizedHome->base.size = recorded[i];
		freeIsRefused(sizedNext);
		CHECK(sizedHome->freeList == sizedList && region->occupied == sizedOccupied);
	}
	sizedHome->base.size = CELL;
	msHeapFree(sizedNext);
	msHeapFree(sized);

	phase = "a free of a cell its reopened chunk has not handed out again is refused, whatever its page's reuse left in its bytes";
	enum { THIRD = 1344 };
	unsigned char* thirds[3];
	for (unsigned i = 0; i < 3; ++i) thirds[i] = msHeapAlloc(THIRD);
	unsigned char* left[3] = { msHeapAlloc(THIRD), msHeapAlloc(THIRD), msHeapAlloc(THIRD) };
	unsigned char* headCell = msHeapAlloc(THIRD);
	msHeapSmall* reopened = (msHeapSmall*)msHeapPage(left[0]);
	CHECK((msHeapSmall*)msHeapPage(left[1]) == reopened && (msHeapSmall*)msHeapPage(left[2]) == reopened && (msHeapSmall*)msHeapPage(thirds[0]) != reopened);
	CHECK((msHeapSmall*)msHeapPage(headCell) != reopened && region->small[THIRD / MS_HEAP_ALIGN] == (msHeapSmall*)msHeapPage(headCell));
	msHeapFree(thirds[0]);
	msHeapFree(left[0]);
	msHeapFree(left[1]);
	msHeapFree(left[2]);
	CHECK(region->empties == NULL && region->emptied == reopened);
	memset(left[1], 0, THIRD);
	unsigned char* newcomer = msHeapAlloc(80);
	CHECK(newcomer == reopened->data && reopened->base.size == 80);
	occupiedBefore = region->occupied;
	freeIsRefused(left[1]);
	CHECK(region->occupied == occupiedBefore && reopened->acc == 80 && reopened->freeList == NULL);
	msHeapFree(newcomer);
	msHeapFree(thirds[1]);
	msHeapFree(thirds[2]);
	msHeapFree(headCell);

	phase = "a chunk of cells of 128 bytes or more whose cells are all free bumps again from its first cell";
	msHeapReset();
	enum { WIDE = 256, WIDE_PER = 15, NARROW = 64, NARROW_PER = 63 };
	size_t wideSlot = WIDE / MS_HEAP_ALIGN;
	unsigned char* wide[WIDE_PER];
	for (unsigned i = 0; i < WIDE_PER; ++i) wide[i] = msHeapAlloc(WIDE);
	msHeapSmall* wideHome = (msHeapSmall*)msHeapPage(wide[0]);
	CHECK(wide[0] == wideHome->data && wide[WIDE_PER - 1] == wideHome->data + (WIDE_PER - 1) * WIDE);
	for (unsigned i = 0; i < WIDE_PER; ++i) msHeapFree(wide[i]);
	CHECK(wideHome->free == MS_HEAP_SMALL_ROOM && region->small[wideSlot] == wideHome && wideHome->freeList == NULL && wideHome->acc == 0 && wideHome->bumpZeroed == 0);
	occupiedBefore = region->occupied;
	freeIsRefused(wide[3]);
	freeIsRefused(wide[WIDE_PER - 1]);
	CHECK(region->occupied == occupiedBefore && wideHome->free == MS_HEAP_SMALL_ROOM && wideHome->freeList == NULL && wideHome->acc == 0);
	unsigned char* wideFirst = msHeapAlloc(WIDE);
	CHECK(wideFirst == wideHome->data && wideHome->freeList == NULL);

	phase = "after a reset a free of a cell the chunk has not handed out again is refused before its bytes are read, by a free and by a resize";
	unsigned char* staleCell = wide[5];
	unsigned char* homeMarked = wide[9];
	unsigned char homeMarkedBytes[WIDE];
	memset(staleCell, 0x4c, WIDE);
	memcpy(homeMarkedBytes, homeMarked, WIDE);
	occupiedBefore = region->occupied;
	freeIsRefused(staleCell);
	freeIsRefused(homeMarked);
	reallocIsRefused(staleCell, 64);
	reallocIsRefused(homeMarked, 4000);
	CHECK(region->occupied == occupiedBefore && wideHome->free == MS_HEAP_SMALL_ROOM - WIDE && wideHome->freeList == NULL && wideHome->acc == WIDE);
	checkBytes(staleCell, WIDE, 0x4c);
	CHECK(memcmp(homeMarkedBytes, homeMarked, WIDE) == 0);

	phase = "a cell handed out again after a reset and freed twice is refused once";
	unsigned char* wideSecond = msHeapAlloc(WIDE);
	CHECK(wideSecond == wideHome->data + WIDE);
	msHeapFree(wideSecond);
	freeIsRefused(wideSecond);
	CHECK(wideHome->free == MS_HEAP_SMALL_ROOM - WIDE);
	msHeapFree(wideFirst);
	CHECK(wideHome->free == MS_HEAP_SMALL_ROOM);

	phase = "a chunk of cells under 128 bytes whose cells are all free still takes in list order";
	msHeapReset();
	unsigned char* narrow[NARROW_PER];
	for (unsigned i = 0; i < NARROW_PER; ++i) narrow[i] = msHeapAlloc(NARROW);
	msHeapSmall* narrowHome = (msHeapSmall*)msHeapPage(narrow[0]);
	for (unsigned i = 0; i < NARROW_PER; ++i) msHeapFree(narrow[i]);
	CHECK(narrowHome->free == MS_HEAP_SMALL_ROOM && narrowHome->freeList == (msHeapCell*)narrow[NARROW_PER - 1] && narrowHome->acc == NARROW_PER * NARROW);
	CHECK(msHeapAlloc(NARROW) == narrow[NARROW_PER - 1] && narrowHome->freeList == (msHeapCell*)narrow[NARROW_PER - 2] && narrowHome->acc == NARROW_PER * NARROW);

	phase = "a chunk reset while it waits on the emptied stack is dropped by the timed return when in use";
	for (unsigned use = 0; use < 2; ++use) {
		msHeapReset();
		for (unsigned i = 0; i < WIDE_PER; ++i) wide[i] = msHeapAlloc(WIDE);
		unsigned char* lone = msHeapAlloc(WIDE);
		msHeapSmall* wideX = (msHeapSmall*)msHeapPage(wide[0]);
		msHeapSmall* wideY = (msHeapSmall*)msHeapPage(lone);
		CHECK(wideX != wideY);
		for (unsigned i = 0; i < WIDE_PER; ++i) msHeapFree(wide[i]);
		msHeapFree(lone);
		CHECK(region->emptied == wideX && region->small[wideSlot] == wideY);
		for (unsigned i = 0; i < WIDE_PER; ++i) wide[i] = msHeapAlloc(WIDE);
		CHECK(region->small[wideSlot] == wideX);
		unsigned char* again = msHeapAlloc(WIDE);
		CHECK(again == wideX->data);
		if (!use) {
			msHeapShelveEmptied(region, 0, SIZE_MAX);
			CHECK(region->emptied == NULL && region->empties == NULL && region->small[wideSlot] == wideX);
			msHeapFree(again);
		} else {
			msHeapFree(again);
			msHeapShelveEmptied(region, 0, SIZE_MAX);
			CHECK(region->emptied == NULL && region->empties == wideX && region->small[wideSlot] != wideX);
		}
	}

	phase = "a chunk that regains room is listed behind the class's active chunk and takes over when that is full";
	msHeapReset();
	unsigned char* regainCells[WIDE_PER];
	for (unsigned i = 0; i < WIDE_PER; ++i) regainCells[i] = msHeapAlloc(WIDE);
	unsigned char* activeFirst = msHeapAlloc(WIDE);
	msHeapSmall* regained = (msHeapSmall*)msHeapPage(regainCells[0]);
	msHeapSmall* active = (msHeapSmall*)msHeapPage(activeFirst);
	CHECK(regained != active && region->small[wideSlot] == active);
	msHeapFree(regainCells[3]);
	CHECK(region->small[wideSlot] == active && active->next == regained && regained->prev == active && regained->next == NULL);
	CHECK(regained->free == MS_HEAP_SMALL_ROOM - (WIDE_PER - 1) * WIDE);
	unsigned char* activeNext = msHeapAlloc(WIDE);
	CHECK((msHeapSmall*)msHeapPage(activeNext) == active && activeNext != regainCells[3]);
	for (unsigned i = 2; i < WIDE_PER; ++i) CHECK((msHeapSmall*)msHeapPage(msHeapAlloc(WIDE)) == active);
	CHECK(region->small[wideSlot] == regained && regained->prev == NULL);
	CHECK(msHeapAlloc(WIDE) == regainCells[3]);

	phase = "a one-cell chunk that regains room behind the head is queued once and the timed return shelves it, not the head";
	msHeapReset();
	enum { ONE_CELL = 3024 };
	size_t oneSlot = ONE_CELL / MS_HEAP_ALIGN;
	unsigned char* oneFirst = msHeapAlloc(ONE_CELL);
	unsigned char* oneSecond = msHeapAlloc(ONE_CELL);
	msHeapSmall* oneHead = (msHeapSmall*)msHeapPage(oneFirst);
	msHeapSmall* oneBehind = (msHeapSmall*)msHeapPage(oneSecond);
	CHECK(oneHead != oneBehind && region->small[oneSlot] == NULL);
	msHeapFree(oneFirst);
	CHECK(region->small[oneSlot] == oneHead && region->emptied == NULL);
	msHeapFree(oneSecond);
	CHECK(region->small[oneSlot] == oneHead && oneHead->next == oneBehind && oneBehind->free == MS_HEAP_SMALL_ROOM);
	CHECK(region->emptied == oneBehind && oneBehind->emptiedNext == MS_HEAP_EMPTIED_END);
	msHeapShelveEmptied(region, 1, SIZE_MAX);
	CHECK(region->emptied == NULL && region->empties == oneBehind && region->small[oneSlot] == oneHead && oneHead->next == NULL);

	phase = "chunks that regain room one after another stay linked both ways, and a chunk taken out of the middle leaves its neighbours linked";
	msHeapReset();
	unsigned char* linkX[WIDE_PER];
	unsigned char* linkY[WIDE_PER];
	for (unsigned i = 0; i < WIDE_PER; ++i) linkX[i] = msHeapAlloc(WIDE);
	for (unsigned i = 0; i < WIDE_PER; ++i) linkY[i] = msHeapAlloc(WIDE);
	unsigned char* linkHeadCell = msHeapAlloc(WIDE);
	msHeapSmall* linkX0 = (msHeapSmall*)msHeapPage(linkX[0]);
	msHeapSmall* linkY0 = (msHeapSmall*)msHeapPage(linkY[0]);
	msHeapSmall* linkH = (msHeapSmall*)msHeapPage(linkHeadCell);
	CHECK(region->small[wideSlot] == linkH && linkX0 != linkY0 && linkH != linkX0 && linkH != linkY0);
	msHeapFree(linkX[0]);
	msHeapFree(linkY[0]);
	CHECK(region->small[wideSlot] == linkH && linkH->prev == NULL && linkH->next == linkY0);
	CHECK(linkY0->prev == linkH && linkY0->next == linkX0 && linkX0->prev == linkY0 && linkX0->next == NULL);
	for (unsigned i = 1; i < WIDE_PER; ++i) msHeapFree(linkY[i]);
	CHECK(linkY0->free == MS_HEAP_SMALL_ROOM && region->emptied == linkY0);
	msHeapShelveEmptied(region, 1, SIZE_MAX);
	CHECK(region->empties == linkY0 && region->small[wideSlot] == linkH);
	CHECK(linkH->next == linkX0 && linkX0->prev == linkH && linkX0->next == NULL && linkH->prev == NULL);
	msHeapReset();

	phase = "a second free of a big chunk is refused";
	unsigned char* big = msHeapAlloc(3 * 4096);
	unsigned char* beside = msHeapAlloc(3 * 4096);
	memset(beside, 0x2b, 3 * 4096);
	msHeapFree(big);
	occupiedBefore = region->occupied;
	freeIsRefused(big);
	CHECK(region->occupied == occupiedBefore);
	phase = "a resize of a freed big chunk is refused, kept in place or grown";
	reallocIsRefused(big, 2 * 4096);
	reallocIsRefused(big, 8 * 4096);
	CHECK(region->occupied == occupiedBefore);
	phase = "a resize of a freed small cell is refused, kept in place or moved";
	unsigned char* gone = msHeapAlloc(64);
	msHeapFree(gone);
	occupiedBefore = region->occupied;
	reallocIsRefused(gone, 48);
	reallocIsRefused(gone, 4000);
	CHECK(region->occupied == occupiedBefore);
	checkBytes(beside, 3 * 4096, 0x2b);

	phase = "a free whose page holds no chunk header is refused";
	memset(beside, 0, 3 * 4096);
	freeIsRefused((unsigned char*)msHeapPage(beside) + 4096 + 64);
	msHeapFree(beside);
	msHeapReset();

	phase = "a grown chunk the OS refuses falls back to the size asked for, and the chunk is that size";
	enum { ASKED = 64 * 1024 };
	msHeapFree(msHeapAlloc(16));
	unsigned char* filler = msHeapAlloc(ASKED - sizeof(msHeapBig));
	CHECK(filler && region->lastSize == ASKED);
	region->occupied += 512 * 1024;
	region->nextChunkSize = ASKED;
	refuseAbove = ASKED;
	unsigned char* fallback = msHeapAlloc(ASKED - sizeof(msHeapBig));
	CHECK(refusedGrowths == 1 && region->blockChunkGrowth == 1);
	CHECK(msHeapPage(fallback)->size == ASKED && region->lastSize == ASKED);
	size_t grants = requests;
	unsigned char* nextFallback = msHeapAlloc(ASKED - sizeof(msHeapBig));
	CHECK(requests > grants && msHeapPage(nextFallback)->size == ASKED && region->lastSize == ASKED);
	refuseAbove = 0;
	msHeapReset();
	return 0;
}
