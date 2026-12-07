/*
 * MetaScript ORC — Cycle Collector Implementation
 *
 * Bacon's synchronous trial deletion algorithm:
 *   Phase 1 (markGray):     Tentatively decrement suspects, color gray
 *   Phase 2 (scan):         If rc > 0 → restore to black; else → mark white
 *   Phase 3 (collectWhite): Free white objects
 *
 * Root registry uses O(1) swap-last for removal via rootIdx.
 * Adaptive threshold: 128 default, increase if <50% freed, decrease otherwise.
 */

#include "runtime/core/errorf.h"

#ifndef MSGC_MANUAL
#include "runtime/drc.h"

MS_TLS_STORAGE msSlab msSlabTLS;
MS_TLS_PUBLISH(msSlabTLS)

#include <stdlib.h>
#include <string.h>
#include <stdio.h>

/* ===== Root Registry storage (the cell sequence and the registry routines are std/core/system/drc/registry.cms) ===== */

MS_TLS_STORAGE msCellSeq msRoots;
MS_TLS_PUBLISH(msRoots)
MS_TLS_STORAGE int32_t msRootsThreshold = 0;
MS_TLS_PUBLISH(msRootsThreshold)

/* ===== ORC Diagnostics ===== */
#ifdef MSGC_ORC_STATS
MS_TLS_STORAGE int32_t msFreedCyclicObjects = 0;
MS_TLS_PUBLISH(msFreedCyclicObjects)
MS_TLS_STORAGE int32_t msOrcCollections = 0;
MS_TLS_PUBLISH(msOrcCollections)
#endif

/* The collector (trial deletion, the cell sequences, the registry, disown and immortal) is std/core/system/drc/*.cms */


#endif /* MSGC_MANUAL */
