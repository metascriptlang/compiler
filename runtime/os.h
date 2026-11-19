#ifndef MS_STD_OS_H
#define MS_STD_OS_H

#include "runtime/core/system.h"

#ifdef _WIN32
#include <windows.h>

/* RtlGetVersion reports the real version without a manifest (GetVersionEx lies on Win8.1+). Only the
   driver header declares it, so it is called through GetProcAddress's pointer, which a MetaScript
   function type (a closure pair) cannot hold: this function stays C while the rest of std/os is MetaScript. */
static inline msString msOsRelease(void) {
	typedef LONG (WINAPI *RtlGetVersionFn)(OSVERSIONINFOW*);
	HMODULE ntdll = GetModuleHandleW(L"ntdll.dll");
	if (ntdll) {
		RtlGetVersionFn fn = (RtlGetVersionFn)GetProcAddress(ntdll, "RtlGetVersion");
		if (fn) {
			OSVERSIONINFOW vi;
			vi.dwOSVersionInfoSize = sizeof(vi);
			fn(&vi);
			char buf[32];
			snprintf(buf, sizeof(buf), "%lu.%lu.%lu",
			         vi.dwMajorVersion, vi.dwMinorVersion, vi.dwBuildNumber);
			return msStringFromCStr(buf);
		}
	}
	return msStringFromCStr("10.0");
}
#endif

#endif /* MS_STD_OS_H */
