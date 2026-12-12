// Copyright (c) 2026 Chris Silvertooth. SPDX-License-Identifier: BSD-3-Clause
#pragma once
#include <string>
#include <map>
#include <cstdint>
#include <stdexcept>
namespace nx_direct {
// Stable application close reasons; never display a peer-supplied debug string.
enum class Rejection : int { Code=2101, ROM=2102, Core=2103, InitialState=2104, Protocol=2105, Netcode=2106, Busy=2107, Rate=2108, Invalid=2109, WatchFull=2110 };
inline const char *rejectionMessage(int reason) {
 switch(static_cast<Rejection>(reason)) {
 case Rejection::Code:return "The game code does not match this host. Enter the six-digit code currently shown by the host.";
 case Rejection::ROM:return "The ROM SHA-256 does not match the host's game. Select the same ROM, region, revision and patch.";
 case Rejection::Core:return "The emulator core is incompatible with the host. Use matching core versions on both devices.";
 case Rejection::InitialState:return "The core's initial state differs between devices. Restart both games with compatible core settings.";
 case Rejection::Protocol:return "The Direct Connect protocol differs. Update both devices to compatible builds.";
 case Rejection::Netcode:return "The netplay mode differs between devices. Use compatible netplay builds.";
 case Rejection::WatchFull:return "The host’s spectator slots are full.";
 case Rejection::Busy:return "The host's player slot is already occupied. Ask the host to start a new direct game.";
 case Rejection::Rate:return "Too many incorrect game codes. Wait one minute before trying again.";
 case Rejection::Invalid:return "The host rejected an invalid connection request. Restart Direct Connect on both devices.";
 }
 return nullptr;
}
class AdmissionError : public std::runtime_error {
public:
 Rejection reason;
 explicit AdmissionError(Rejection value):std::runtime_error(rejectionMessage(int(value))),reason(value){}
};
inline std::string normalize(std::string input) {
 std::string code;
 for(unsigned char c:input) {
  if(c=='-' || c==' ' || c=='\t' || c=='\r' || c=='\n')continue;
  if(c>='A' && c<='F')c+=32;
  code+=char(c);
 }
 if(code.size()==6 && code.find_first_not_of("0123456789")==std::string::npos)return code;
 // Retain admission for older privately distributed builds.
 if(code.size()==32 && code.find_first_not_of("0123456789abcdef")==std::string::npos)return code;
 return {};
}
// Only failed authentication is counted; valid games never consult this again.
// Timestamps are monotonic seconds. Bound storage even under source-IP flooding.
class GuessLimiter {
 struct Window {uint64_t start=0;unsigned count=0;};
 std::map<std::string,Window> sources;Window total;
 static void expire(Window &w,uint64_t now){if(now-w.start>=60)w={now,0};}
public:
 bool allowed(const std::string &ip,uint64_t now){
  expire(total,now);auto it=sources.find(ip);
  if(it!=sources.end()){expire(it->second,now);if(it->second.count>=10)return false;}
  return total.count<20;
 }
 void failed(const std::string &ip,uint64_t now){
  expire(total,now);++total.count;
  for(auto i=sources.begin();i!=sources.end();)if(now-i->second.start>=60)i=sources.erase(i);else ++i;
  if(!sources.count(ip) && sources.size()>=128)return;
  auto &w=sources[ip];expire(w,now);++w.count;
 }
};
}
