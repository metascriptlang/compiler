/*
 * MetaScript Manual Runtime: --mm=manual. No reference counting, no DRC injection.
 * The header a manual build includes: it names the memory mode to the one runtime header.
 */
#ifndef MSGC_MANUAL
#define MSGC_MANUAL
#endif
#include "runtime/core/system.h"
