#undef MS_ALLOCATOR_H
#define PAGES_CAT2(a, b) a##b
#define PAGES_CAT(a, b) PAGES_CAT2(a, b)
#define PAGES_OF(name) PAGES_CAT(name, OS_PAGE_TAG)
#define msHeapTryAllocPages PAGES_OF(copyTryAlloc)
#define msHeapDeallocPages PAGES_OF(copyDealloc)
#define msHeapKeepFirstPage PAGES_OF(copyKeepFirst)
#define msHeapDropFirstPage PAGES_OF(copyDropFirst)
#define msHeapDiscardPages PAGES_OF(copyDiscard)
#define msHeapReusePages PAGES_OF(copyReuse)
#define msHeapResetPages PAGES_OF(copyResetPages)
#define msHeapOutOfMemory PAGES_OF(copyOutOfMemory)
#define msHeapFreedTwice PAGES_OF(copyFreedTwice)
#define msHeapOsPage PAGES_OF(copyOsPage)
#define msHeapOsPages PAGES_OF(copyOsPages)
#include "../../../../runtime/allocatorPages.c"
#undef msHeapTryAllocPages
#undef msHeapDeallocPages
#undef msHeapKeepFirstPage
#undef msHeapDropFirstPage
#undef msHeapDiscardPages
#undef msHeapReusePages
#undef msHeapResetPages
#undef msHeapOutOfMemory
#undef msHeapFreedTwice
#undef msHeapOsPage
#undef msHeapOsPages
#undef PAGES_OF
