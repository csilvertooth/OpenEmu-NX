// Copyright (c) 2026 Chris Silvertooth. SPDX-License-Identifier: BSD-3-Clause
#pragma once
#include <cstdint>
#include <cmath>
namespace emu {
inline bool validSessionPeriod(uint64_t native,uint64_t period){return native && period>=8000000 && period<=40000000 && std::abs(double(native)/period-1)<=0.003;}
inline uint64_t chooseSessionPeriod(uint64_t native,uint64_t host,uint64_t guest,bool supported,unsigned players){
 if(!supported || players!=2)return native;
 if(validSessionPeriod(native,host))return host;
 return validSessionPeriod(native,guest)?guest:native;
}
}
