// Copyright (c) 2026 Chris Silvertooth. SPDX-License-Identifier: BSD-3-Clause
#pragma once
#include <cstddef>
#include <cstdint>
#if defined(__APPLE__)
#include <CommonCrypto/CommonDigest.h>
#else
#include <openssl/sha.h>
#endif
namespace emu {
// Apple platforms use the system's accelerated implementation. The portable
// network dependency can be built without assembly; hashing a full checkpoint
// with that build must not block a display deadline. Bytes/algorithm unchanged.
inline void digestSHA256(const uint8_t *data,size_t size,uint8_t *out){
#if defined(__APPLE__)
 if(size<=UINT32_MAX){CC_SHA256(data,CC_LONG(size),out);return;}
 CC_SHA256_CTX ctx;CC_SHA256_Init(&ctx);
 while(size){auto count=CC_LONG(size>UINT32_MAX?UINT32_MAX:size);CC_SHA256_Update(&ctx,data,count);data+=count;size-=count;}
 CC_SHA256_Final(out,&ctx);
#else
 SHA256(data,size,out);
#endif
}
}
