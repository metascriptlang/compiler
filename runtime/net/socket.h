/**
 * Capacity of sockaddr_un.sun_path and where it starts: a layout only the platform's header knows.
 * std/net/sys.cms reads both.
 */

#ifndef MS_STD_NET_H
#define MS_STD_NET_H

#include <stddef.h>
#include <stdint.h>

#ifdef _WIN32
  #include <winsock2.h>
  #include <ws2tcpip.h>
  #include <afunix.h>
#else
  #include <sys/types.h>
  #include <sys/un.h>
#endif

#define MS_SUN_PATH_MAX ((uint64_t)sizeof(((struct sockaddr_un*)0)->sun_path))
#define MS_SUN_PATH_AT ((uint64_t)offsetof(struct sockaddr_un, sun_path))
/* Where the address bytes start in sockaddr_in and sockaddr_in6: BSD layouts lead with sin_len. */
#define MS_SIN_ADDR_AT ((uint64_t)offsetof(struct sockaddr_in, sin_addr))
#define MS_SIN6_ADDR_AT ((uint64_t)offsetof(struct sockaddr_in6, sin6_addr))

#endif /* MS_STD_NET_H */
