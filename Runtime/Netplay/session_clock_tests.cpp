// Copyright (c) 2026 Chris Silvertooth. SPDX-License-Identifier: BSD-3-Clause
#include "session_clock.h"
#include "presentation_clock.h"
#include "audio_ring.h"
#include <vector>
#include <cassert>
#include <cstdio>
using namespace emu;
int main(){
 constexpr uint64_t native=16639000,tv=16683333;
 assert(chooseSessionPeriod(native,tv,0,true,2)==tv);
 assert(chooseSessionPeriod(native,0,tv,true,2)==tv);
 assert(chooseSessionPeriod(native,tv,0,false,2)==native);
 assert(chooseSessionPeriod(native,tv,0,true,4)==native);
 assert(chooseSessionPeriod(native,20000000,tv,true,2)==tv);
 assert(!validSessionPeriod(native,0)&&!validSessionPeriod(native,1)&&!validSessionPeriod(native,20000000));
 PlayerTimeline p;double last=0;
 for(unsigned f=1;f<=36000;f++){
  double produced=f*(tv/1e9)+((f%7)*0.0002);
  double deadline=p.deadline(f,produced,tv/1e9);
  if(f>1)assert(std::abs((deadline-last)-tv/1e9)<1e-9);
  last=deadline;
 }
 AudioRing audio;audio.setRollbackPlayer();audio.setClockRate(double(native)/tv);
 float l[256],r[256];std::vector<int16_t> pcm(600*2,8192);double next=0,remainder=0;
 for(unsigned cb=0;cb<75000;cb++){
  double now=cb*256.0/32040;
  if(cb%83!=0 && cb%83!=1)while(next<=now){remainder+=32040.0*native/1e9;unsigned n=unsigned(remainder);remainder-=n;audio.push(pcm.data(),n);next+=tv/1e9;}
  audio.pull(l,r,256);for(unsigned i=0;i<256;i++)assert(l[i]==r[i] && (l[i]==0 || l[i]==0.25f));
 }
 assert(audio.underruns==0 && audio.trims==0 && audio.dropped==0 && audio.maximumBuffered<4000);
 printf("PASS legacy fallback, shared two-player refresh selection, malformed period rejection and ten-minute packet-independent presentation deadlines\n");
}
