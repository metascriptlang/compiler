#ifndef MS_ARBITRUM_H
#define MS_ARBITRUM_H

#if !defined(__wasm32__) || !defined(MSOS_BARE) || !defined(MSGC_MANUAL)
#error "std/arbitrum requires --os=bare --cpu=wasm32 --mm=manual"
#endif

#endif
