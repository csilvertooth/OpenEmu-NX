// Copyright (c) 2026 Chris Silvertooth. SPDX-License-Identifier: BSD-3-Clause
#import <TargetConditionals.h>
#import <Cocoa/Cocoa.h>
#import <AVFoundation/AVFoundation.h>
#import <GameController/GameController.h>
#import <QuartzCore/QuartzCore.h>
#include "../Video/NXMetalVideo.inc"
#include <mach/mach_time.h>
#include <time.h>
#include <signal.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#include <netdb.h>
#include <steam/steamnetworkingsockets.h>
#include <steam/isteamnetworkingutils.h>
#include "sha256_digest.h"
#include <zlib.h>
#include "emu_runtime.h"
#include "lockstep.h"
#include "input_timing.h"
#include "rollback.h"
#include "multiplayer_save.h"
#include "rom_transfer.h"
#include "input_transport.h"
#include "lobby_retry.h"
#include "standalone_access.h"
#include "wire.h"
#include "spectator_stream.h"
#include "audio_ring.h"
#include "presentation_clock.h"
#include "session_clock.h"
#include <cmath>
#include <chrono>
#include <fstream>
#include <iostream>
#include <sstream>
#include <iomanip>
#include <thread>
#include <atomic>
#include <memory>
#include <mutex>
#include <condition_variable>
#include <deque>
#include <set>
#include <dlfcn.h>
#include <ifaddrs.h>
#include <arpa/inet.h>
using namespace emu;
using Clock=std::chrono::steady_clock;
static std::string str(NSString *s){return s ? s.UTF8String : "";}
static NSString *ns(const std::string &s){return [NSString stringWithUTF8String:s.c_str()];}
#include "runtime_loader.h"
static Bytes readFile(const std::string &p){std::ifstream f(p,std::ios::binary|std::ios::ate);if(!f || f.tellg()<0 || f.tellg()>32*1024*1024)throw std::runtime_error("Cannot read game/runtime");Bytes b((size_t)f.tellg());f.seekg(0);f.read((char*)b.data(),b.size());if(!f)throw std::runtime_error("Read failed");return b;}
static std::string hash(const Bytes &b){unsigned char h[32];emu::digestSHA256(b.data(),b.size(),h);std::ostringstream o;for(auto c:h)o<<std::hex<<std::setw(2)<<std::setfill('0')<<unsigned(c);return o.str();}
static void check(int r){
 if(!r)return;
 const char *reason=nxRuntime.error?nxRuntime.error():nullptr;
 throw std::runtime_error(reason && *reason?reason:"Emulation runtime failed");
}
static Bytes json(NSDictionary *d){NSData *data=[NSJSONSerialization dataWithJSONObject:d options:0 error:nil];auto p=(const uint8_t*)data.bytes;return Bytes(p,p+data.length);}
static NSDictionary *object(const Bytes &b){if(b.size()>131072)throw std::runtime_error("Oversized control message");id o=[NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:b.data() length:b.size()] options:0 error:nil];if(![o isKindOfClass:NSDictionary.class])throw std::runtime_error("Invalid control message");return o;}
// One pad in delay-pad-v1 layout: bits 0-13 buttons, 16-27 keypad, 32-47 stick X
// and 48-63 stick Y as signed 16-bit. Both peers simulate these quantized values.
[[maybe_unused]] static uint64_t packPad(uint16_t buttons,uint16_t keypad,float x,float y){
 auto axis=[](float value){return uint64_t(uint16_t(std::isfinite(value)?int16_t(std::lround(std::clamp(value,-1.0f,1.0f)*32767)):int16_t(0)));};
 return uint64_t(buttons&0x3fff)|uint64_t(keypad&0xfff)<<16|axis(x)<<32|axis(y)<<48;
}
// Local buttons use one logical order. NES and GBA link use the core's own
// button numbers on the wire; buttons those consoles lack are dropped.
static uint16_t wireButtons(const std::string &system,uint16_t mask){
 if(system=="openemu.system.nes")return uint16_t((mask&0x3f)|((mask>>4)&0xc0));
 if(system=="openemu.system.gba.link")return uint16_t((mask&0x3f)|((mask>>2)&0x3c0));
 return mask;
}
static bool usesPads(const std::string &system){return system=="openemu.system.n64" || system=="openemu.system.jaguar";}
static uint16_t buttonLimit(const std::string &system){return system=="openemu.system.psx" || system=="openemu.system.n64"?0x3fff:0xfff;}
static std::string profileName(const std::string &profile){
 if(profile.compare(0,7,"snes9x-")==0)return "snes";
 if(profile.compare(0,4,"oe1.")!=0)return {};
 auto end=profile.find('.',4);
 return end==std::string::npos?std::string():profile.substr(4,end-4);
}
static std::string coreName(const std::string &profile){
 static const std::map<std::string,std::string> names={
  {"snes","Snes9x"},{"nes","Nestopia"},{"fds","Nestopia"},{"sg","Genesis Plus GX"},{"scd","Genesis Plus GX"},
  {"sms","Genesis Plus GX"},{"gg","Genesis Plus GX"},{"sg1000","Genesis Plus GX"},{"gb","mGBA"},{"gba","mGBA"},
  {"gbalink","mGBA"},{"lynx","Mednafen"},{"psx","Mednafen"},{"32x","PicoDrive"},{"n64","Mupen64Plus"},
  {"jaguar","Virtual Jaguar"},{"mame","MAME"},{"fbneo","FBNeo"},{"2600","Stella"},{"7800","ProSystem"},
  {"5200","Atari800"},{"atari8bit","Atari800"},{"intellivision","FreeIntv"},{"colecovision","Gearcoleco"},
  {"odyssey2","O2EM"},{"pokemonmini","PokeMini"},{"sv","Potator"},{"vectrex","VecX"},{"msx","blueMSX"}};
 auto found=names.find(profileName(profile));return found==names.end()?profile:found->second;
}
static std::string systemFromProfile(const std::string &profile){
 auto name=profileName(profile);
 if(name.empty() || name.size()>16 || !std::all_of(name.begin(),name.end(),[](char c){return (c>='a' && c<='z') || (c>='0' && c<='9');}))throw std::runtime_error("The host uses an unknown game core profile");
 if(name=="gbalink")name="gba";
 else if(name=="mame" || name=="fbneo")name="arcade";
 return "openemu.system."+name;
}
static bool hasText(id value){return [value isKindOfClass:NSString.class] && [value length];}
// Older peers leave the system out. It must otherwise agree with the profile.
static std::string peerSystem(id system,id profile){
 if(!hasText(profile))throw std::runtime_error("Missing game core profile");
 auto expected=systemFromProfile(str(profile));
 if(system && ![system isKindOfClass:NSString.class])throw std::runtime_error("Invalid host game system");
 if(hasText(system) && str(system)!=expected)throw std::runtime_error("The host's game system does not match its core profile");
 return expected;
}
static NSString *arcadeDriver(id value,const std::string &system){
 if(!hasText(value))return nil;
 auto name=str(value);
 if(system!="openemu.system.arcade" || name.size()>32 || !std::all_of(name.begin(),name.end(),[](char c){return (c>='a' && c<='z') || (c>='0' && c<='9') || c=='_';}))throw std::runtime_error("Invalid arcade driver name");
 return value;
}
static uint64_t mediaLimit(const std::string &system){
 constexpr uint64_t MiB=1024*1024;
 if(system=="openemu.system.scd" || system=="openemu.system.psx" || system=="openemu.system.dc")return 2048*MiB;
 if(system=="openemu.system.arcade")return 256*MiB;
 return (system=="openemu.system.n64"?64:32)*MiB;
}
// A transfer may take as long as it needs while data keeps arriving.
static constexpr auto transferStall=std::chrono::seconds(30);
static std::string runtimeSystem(NSDictionary *settings){
 return {}; // The Mac frontend already samples in wire order.
}
static Bytes canonicalState(const Bytes &state){
 if(!nxRuntime.canonicalSize)return state;
 uint32_t size=nxRuntime.canonicalSize(state.data(),uint32_t(state.size()));
 if(!size || size>state.size())throw std::runtime_error("Invalid core state for comparison");
 return Bytes(state.begin(),state.begin()+size);
}
static void closeRuntime(emu_runtime *&core){
 if(core)emu_destroy(core);
 core=nullptr;
}
// The probe and the session both open the game here, so they cannot disagree on
// the engine, media, mode or first state. The caller closes core on any outcome.
static NSDictionary *openRuntime(NSDictionary *settings,unsigned players,bool firstView,emu_runtime *&core,Bytes &state,std::string &mode){
 if(!hasText(settings[@"rom"]))throw std::runtime_error("Missing game file");
 setenv("NX_NETPLAY_PLAYERS",std::to_string(players).c_str(),1);
 setenv("NX_NETPLAY_VIEW",firstView?"0":"1",1);
 Bytes rom;std::string romHash;const std::string system=runtimeSystem(settings);
 bool portable=false;
 if(!portable){
  rom=readFile(str(settings[@"rom"]));romHash=hash(rom);
 }
 int status=emu_create(EMU_RUNTIME_ABI,portable?nullptr:rom.data(),uint32_t(rom.size()),&core);
 if(status==EMU_RESTART_REQUIRED)throw std::runtime_error("The previous game core could not be released. Return to the library and join again. Your downloaded game and saves are preserved.");
 check(status);
 uint32_t size=0;check(emu_state_size(core,&size));state.assign(size,0);check(emu_state_copy(core,state.data(),size));
 if(nxRuntime.usesDelay)mode=!nxRuntime.usesDelay(core)?"rollback-v3":usesPads(system)?"delay-pad-v1":"delay-v2";
 else mode=settings[@"rollback"] && ![settings[@"rollback"] boolValue]?"delay-v2":players>2?"rollback-mp-v1":"rollback-v3";
 std::string runtimeHash;
 if(nxRuntime.compatibility)runtimeHash=nxRuntime.compatibility();
 else{
  Dl_info loaded{};if(!dladdr((void*)emu_create,&loaded))throw std::runtime_error("Runtime not loaded");
  runtimeHash=hash(readFile(loaded.dli_fname));
 }
 return @{@"protocol":@1,@"profile":ns(emu_runtime_profile()),@"rom_sha256":ns(romHash),@"runtime_sha256":ns(runtimeHash),@"initial_state_sha256":ns(hash(canonicalState(state)))};
}
// Watchers accept at most 512x478. Players always keep the full picture.
static void fitSpectator(Bytes &pixels,unsigned &width,unsigned &height){
 constexpr unsigned MaxWidth=512,MaxHeight=478;
 if((width<=MaxWidth && height<=MaxHeight) || pixels.size()!=size_t(width)*height*2)return;
 double scale=std::min(double(MaxWidth)/width,double(MaxHeight)/height);
 unsigned w=std::clamp(unsigned(width*scale),1u,MaxWidth),h=std::clamp(unsigned(height*scale),1u,MaxHeight);
 Bytes result(size_t(w)*h*2);
 for(unsigned y=0;y<h;++y){
  const uint8_t *row=pixels.data()+size_t(uint64_t(y)*height/h)*width*2;
  for(unsigned x=0;x<w;++x)memcpy(result.data()+(size_t(y)*w+x)*2,row+size_t(uint64_t(x)*width/w)*2,2);
 }
 pixels=std::move(result);width=w;height=h;
}
@interface NoRedirect : NSObject<NSURLSessionTaskDelegate>
@end
@implementation NoRedirect
-(void)URLSession:(NSURLSession*)s task:(NSURLSessionTask*)t willPerformHTTPRedirection:(NSHTTPURLResponse*)r newRequest:(NSURLRequest*)q completionHandler:(void(^)(NSURLRequest*))done {done(nil);}
@end
static void romProgress(NSString *phase,uint64_t received=0,uint64_t total=0);
static NSDictionary *config;
static NSURLSession *http;
static std::atomic<int64_t> installedTURNExpiresAt{0};
static void validateLobbyOrigin(){
 NSURLComponents *url=[NSURLComponents componentsWithString:config[@"endpoint"]];
 bool localTest=[config[@"local_test_mode"] boolValue] && [url.scheme.lowercaseString isEqual:@"http"] && ([url.host.lowercaseString isEqual:@"127.0.0.1"] || [url.host.lowercaseString isEqual:@"localhost"]);
 if((![url.scheme.lowercaseString isEqual:@"https"] && !localTest) || !url.host.length || url.user || url.password || url.query || url.fragment || (url.path.length && ![url.path isEqual:@"/"]))throw std::runtime_error("Network play requires an HTTPS lobby origin");
 // The helper needs only room membership and a relay credential obtained
 // once when connecting. Legacy installation secrets are not accepted.
 if(config[@"installation_secret"] || config[@"installation_id"])throw std::runtime_error("Update the frontend before starting network play");
}
static NSArray *validatedICEServers(id value){
 if(![value isKindOfClass:NSArray.class] || [value count]>4)throw std::runtime_error("Invalid ICE server list");
 NSRegularExpression *pattern=[NSRegularExpression regularExpressionWithPattern:@"^[A-Za-z0-9.-]{1,253}:[0-9]{1,5}$" options:0 error:nil];
 for(id entry in value){
  if(![entry isKindOfClass:NSString.class] || [pattern numberOfMatchesInString:entry options:0 range:NSMakeRange(0,[entry length])]!=1)throw std::runtime_error("Invalid ICE server address");
  NSInteger port=[[[entry componentsSeparatedByString:@":"] lastObject] integerValue];
  if(port<1 || port>65535)throw std::runtime_error("Invalid ICE server port");
 }
 return value;
}
static NSDictionary *connectionSettings(NSDictionary *admission,bool allowRelay,bool requireRelay){
 id network=admission[@"network"];
 if(![network isKindOfClass:NSDictionary.class])throw std::runtime_error("Lobby does not provide ICE settings");
 NSArray *stun=validatedICEServers(config[@"stun_servers"] ?: network[@"stun_servers"]);
 NSMutableDictionary *settings=[@{@"stun_servers":stun,@"turn_servers":@[]} mutableCopy];
 // Normal session polls never authorize relay use. Ignore their TURN fields,
 // including replies from an older lobby, and use only the explicit grant.
 id grant=config[@"relay_network"];
 if(allowRelay && [grant isKindOfClass:NSDictionary.class] && grant[@"relay_broker"]){
  NSURLComponents *origin=[NSURLComponents componentsWithString:grant[@"relay_broker"]];
  NSString *ticket=grant[@"relay_ticket"];
  if(![origin.scheme isEqual:@"https"] || !origin.host.length || origin.user || origin.password || origin.query || origin.fragment || (origin.path.length && ![origin.path isEqual:@"/"]) || ![ticket isKindOfClass:NSString.class] || ticket.length!=43)throw std::runtime_error("Invalid relay service authorization");
  origin.path=@"/v1/credentials";NSMutableURLRequest *request=[NSMutableURLRequest requestWithURL:origin.URL];request.HTTPMethod=@"POST";request.timeoutInterval=5;
  [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];request.HTTPBody=[NSJSONSerialization dataWithJSONObject:@{@"ticket":ticket} options:0 error:nil];
  dispatch_semaphore_t done=dispatch_semaphore_create(0);__block NSData *data=nil;__block NSInteger code=0;
  NSURLSessionDataTask *task=[http dataTaskWithRequest:request completionHandler:^(NSData *d,NSURLResponse *r,NSError *e){data=d;code=e?0:((NSHTTPURLResponse*)r).statusCode;dispatch_semaphore_signal(done);}];[task resume];
  if(dispatch_semaphore_wait(done,dispatch_time(DISPATCH_TIME_NOW,6*NSEC_PER_SEC))){[task cancel];throw std::runtime_error("Your selected relay did not respond. Choose direct play or another relay.");}
  if(code!=200 || data.length>4096)throw std::runtime_error("Your selected relay could not authorize this connection. Choose direct play or another relay.");
  id reply=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];if(![reply isKindOfClass:NSDictionary.class])throw std::runtime_error("Invalid relay response");grant=reply[@"network"];
 }
 if(!allowRelay || !grant){
  if(requireRelay)throw std::runtime_error("Connect again to request relay access");
  return settings;
 }
 if(![grant isKindOfClass:NSDictionary.class])throw std::runtime_error("Invalid relay authorization");
 NSArray *turn=validatedICEServers(grant[@"turn_servers"]);
 id username=grant[@"turn_username"],password=grant[@"turn_password"],expiry=grant[@"turn_expires_at"];
 if(!turn.count || ![username isKindOfClass:NSString.class] || ![password isKindOfClass:NSString.class] || ![expiry isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)expiry)==CFBooleanGetTypeID())throw std::runtime_error("Incomplete relay authorization");
 double expires=[expiry doubleValue],now=NSDate.date.timeIntervalSince1970;
 if(!std::isfinite(expires) || expires!=std::floor(expires) || expires<=now || expires>now+14430)throw std::runtime_error("Relay authorization expired or has an invalid lifetime; connect again");
 NSCharacterSet *userChars=[NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789:_-."];
 NSCharacterSet *passwordChars=[NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789+/="];
 if(![username length] || [username length]>512 || [username rangeOfCharacterFromSet:userChars.invertedSet].location!=NSNotFound || ![password length] || [password length]>256 || [password rangeOfCharacterFromSet:passwordChars.invertedSet].location!=NSNotFound)throw std::runtime_error("Invalid relay credential encoding");
 NSString *prefix=[NSString stringWithFormat:@"%lld:%@:",[expiry longLongValue],config[@"room_id"]];
 if(![username hasPrefix:prefix])throw std::runtime_error("Relay authorization belongs to a different room");
 settings[@"turn_servers"]=turn;settings[@"turn_username"]=username;settings[@"turn_password"]=password;settings[@"turn_expires_at"]=expiry;
 return settings;
}
// Standalone admission is local only. No directory, HTTP lease, or relay grant.
static bool standalone(){return [config[@"standalone"] isEqual:@YES];}
static NSDictionary *standaloneAdmission(){
 NSString *key=config[@"connection_key"],*role=config[@"standalone_role"];
 if(![key isKindOfClass:NSString.class])throw std::runtime_error("Enter the host’s six-digit game code");
 auto code=nx_direct::normalize(str(key));if(code.empty())throw std::runtime_error("Enter the host’s six-digit game code");
 if(![role isEqual:@"host"] && ![role isEqual:@"guest"] && ![role isEqual:@"spectator"])throw std::runtime_error("Invalid Direct Connect role");
 if(![config[@"compatibility"] isKindOfClass:NSDictionary.class])throw std::runtime_error("Missing game compatibility");
 if(![config[@"direct_port"] isKindOfClass:NSNumber.class] || [config[@"direct_port"] intValue]<1024 || [config[@"direct_port"] intValue]>65535)throw std::runtime_error("Choose a UDP port from 1024 to 65535");
 auto derive=[&](const char *purpose){std::string value=code+purpose;return ns(hash(Bytes(value.begin(),value.end())));};
 NSString *guestKey=derive("guest"),*hostKey=derive("host");
 // Watch codes have an independent session and never authorize player or ROM requests.
 NSDictionary *watch=@{};
 if([role isEqual:@"host"] && [config[@"watch_code"] isKindOfClass:NSString.class]){
  auto watchCode=nx_direct::normalize(str(config[@"watch_code"]));
  int limit=[config[@"spectator_limit"] intValue];
  if(watchCode.empty() || watchCode==code || limit<1 || limit>16)throw std::runtime_error("Invalid spectator settings");
  auto watchValue=[&](const char *purpose){auto value=watchCode+purpose;return ns(hash(Bytes(value.begin(),value.end())));};
  watch=@{@"key":watchValue("guest"),@"host":watchValue("host"),@"session":watchValue("session"),@"limit":@(limit)};
 }
 // The identity's mode stays local. Peers compare the five fields, then the mode.
 NSMutableDictionary *compatibility=[config[@"compatibility"] mutableCopy];[compatibility removeObjectForKey:@"mode"];
 return @{@"watch":watch,@"room":@{@"role":role,@"capacity":@2,@"player_slot":@1,@"compatibility":compatibility},
  @"session":@{@"id":derive("session"),@"address":config[@"direct_address"]?:@"",@"port":config[@"direct_port"],@"delay":@3},
  @"play_key":guestKey,@"host_key":hostKey,@"peers":@[@{@"key":guestKey,@"role":@"guest",@"slot":@1}]};
}
static bool parseDirectAddress(SteamNetworkingIPAddr &address,const std::string &hostname,unsigned port){
 if(hostname.empty() || hostname.size()>253 || hostname.find_first_of("/\\@?# \t\r\n")!=std::string::npos)return false;
 addrinfo hints{},*result=nullptr;hints.ai_family=AF_UNSPEC;hints.ai_socktype=SOCK_DGRAM;
 if(getaddrinfo(hostname.c_str(),nullptr,&hints,&result))return false;
 bool valid=false;for(auto p=result;p;p=p->ai_next){char numeric[NI_MAXHOST];if(getnameinfo(p->ai_addr,p->ai_addrlen,numeric,sizeof(numeric),nullptr,0,NI_NUMERICHOST))continue;
  std::string endpoint=p->ai_family==AF_INET6?"["+std::string(numeric)+"]:"+std::to_string(port):std::string(numeric)+":"+std::to_string(port);
  if(address.ParseString(endpoint.c_str())){valid=true;break;}}
 freeaddrinfo(result);return valid;
}
static double requestSecondsLeft(Clock::time_point deadline){double remaining=std::chrono::duration<double>(deadline-Clock::now()).count();if(remaining<=0)throw LobbyHTTPError(0,"Lobby operation deadline reached");return std::min(4.0,remaining);}
static bool waitHTTP(dispatch_semaphore_t done,Clock::time_point deadline){auto remaining=std::chrono::duration_cast<std::chrono::nanoseconds>(deadline-Clock::now()).count();return remaining<=0 || dispatch_semaphore_wait(done,dispatch_time(DISPATCH_TIME_NOW,remaining));}
static NSDictionary *apiAttempt(NSString *action,NSString *method,NSDictionary *body,Clock::time_point deadline){
 NSString *url=[NSString stringWithFormat:@"%@/v1/rooms/%@/%@",config[@"endpoint"],config[@"room_id"],action];
 NSMutableURLRequest *r=[NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];r.HTTPMethod=method;r.timeoutInterval=requestSecondsLeft(deadline);
 [r setValue:[@"Bearer " stringByAppendingString:config[@"token"]] forHTTPHeaderField:@"Authorization"];
 [r setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
 if(body)r.HTTPBody=[NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
 dispatch_semaphore_t done=dispatch_semaphore_create(0);__block NSData *data=nil;__block NSInteger code=0;
 NSURLSessionDataTask *task=[http dataTaskWithRequest:r completionHandler:^(NSData *d,NSURLResponse *response,NSError *e){data=d;code=e?0:((NSHTTPURLResponse*)response).statusCode;dispatch_semaphore_signal(done);}];[task resume];
 if(waitHTTP(done,deadline)){[task cancel];throw LobbyHTTPError(0,"Lobby request timed out");}
 if(code==409 && data.length<131072){id detail=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];if([detail isKindOfClass:NSDictionary.class] && [detail[@"error"] isEqual:@"relay_unavailable"])throw std::runtime_error("Relay service is not configured for this lobby");}
 if(code<200 || code>=300 || data.length>131072){
  std::string reason="unavailable";
  if(data.length && data.length<=131072){id detail=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
   if([detail isKindOfClass:NSDictionary.class] && [detail[@"error"] isKindOfClass:NSString.class]){
    NSString *value=detail[@"error"];NSCharacterSet *safe=[NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyz_"];
    if(value.length<=64 && [value rangeOfCharacterFromSet:safe.invertedSet].location==NSNotFound)reason=str(value);
   }}
  if(code==404 && reason=="room_unavailable")
   throw LobbyHTTPError(int(code),"This room has closed or expired. Create or join a room to play again.");
  if(code==409 && reason=="stale_session")
   throw LobbyHTTPError(int(code),"This network game has ended. Reconnect when both players are ready.");
  throw LobbyHTTPError(int(code),"Lobby "+str(action)+": "+reason+" ("+std::to_string(code)+")");
 }
 auto p=(const uint8_t*)data.bytes;return object(Bytes(p,p+data.length));
}
static NSDictionary *api(NSString *action,NSString *method,NSDictionary *body=nil){
 if(standalone())return standaloneAdmission();
 // Room membership requests remain bounded and run on control workers. Relay
 // access was requested once before launch; no credential refresh or
 // installation check is performed during gameplay.
 return apiAttempt(action,method,body,Clock::now()+std::chrono::seconds(5));
}
static std::atomic<uint64_t> lobbyTransientRetries{0},signalTransientRetries{0};
static std::atomic<bool> lobbyRetrying{false},signalRetrying{false};
#include "lobby_signaling.h"
static std::string connectionFailure, sessionError;
static constexpr int transferConnectMS=30000;
static int transferEndReason=0;
static std::atomic<int> selectedRoute{0},networkRTT{-1};
static std::atomic<double> networkQuality{1};
[[maybe_unused]] static uint16_t keys=0;
[[maybe_unused]] static const uint32_t *mappedInput=nullptr;
// The private Mac frontend owns the pre-game window. Keep the original
// automatic start behavior for headless tests and older launchers.
static std::atomic<bool> lobbyReady{false}, lobbyStarted{false};
static bool managedLobby=false;
static std::set<unsigned> pressedKeys;
static std::mutex connectingMutex;
static std::string connectingStage="Contacting lobby…", connectingPlayers, connectingDetails;
static void connecting(const char *stage){std::lock_guard<std::mutex> lock(connectingMutex);connectingStage=stage;}
static NSString *directName(id value,NSString *fallback){
 if(![value isKindOfClass:NSString.class])return fallback;
 NSString *clean=[[value componentsSeparatedByCharactersInSet:NSCharacterSet.controlCharacterSet] componentsJoinedByString:@" "];
 clean=[clean stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
 if(!clean.length)return fallback;return clean.length>48?[clean substringToIndex:48]:clean;
}
static void directDetails(){
 if(!standalone())return;
 bool hosting=[config[@"standalone_role"] isEqual:@"host"];
 NSString *code=ns(nx_direct::normalize(str(config[@"connection_key"])));
 if(code.length==6)code=[NSString stringWithFormat:@"%@-%@",[code substringToIndex:3],[code substringFromIndex:3]];
 NSString *addresses=hosting?[NSString stringWithFormat:@"Local IP: %@\nPublic IP: %@",config[@"direct_local_address"]?:@"Unavailable",config[@"direct_public_address"]?:@"Unavailable"]:[NSString stringWithFormat:@"Host address: %@",config[@"direct_address"]?:@"Unavailable"];
 std::lock_guard<std::mutex> lock(connectingMutex);
 connectingDetails=str([NSString stringWithFormat:@"%@\nUDP port: %@  ·  Game code: %@",addresses,config[@"direct_port"]?:@0,code]);
}
static void participants(NSDictionary *room){
 if(standalone())return;
 NSMutableArray *lines=[NSMutableArray array];
 if([room[@"player_names"] isKindOfClass:NSArray.class]){for(NSDictionary *p in room[@"player_names"]){if([p[@"name"] isKindOfClass:NSString.class])[lines addObject:[NSString stringWithFormat:@"Player %u: %@ — in room",[p[@"slot"] unsignedIntValue]+1,p[@"name"]]];}}
 else for(NSString *key in @[@"host_name",@"guest_name"]){id name=room[key];if([name isKindOfClass:NSString.class] && [name length])[lines addObject:[NSString stringWithFormat:@"%@ — in room",name]];}
 if([room[@"watcher_names"] isKindOfClass:NSArray.class] && [room[@"watcher_names"] count])[lines addObject:[NSString stringWithFormat:@"Spectators: %@",[room[@"watcher_names"] componentsJoinedByString:@", "]]];
 std::lock_guard<std::mutex> lock(connectingMutex);connectingPlayers=str([lines componentsJoinedByString:@"\n"]);
}
static std::atomic<bool> closing{false};
static volatile sig_atomic_t terminationRequested=0;
[[maybe_unused]] static void requestTermination(int){terminationRequested=1;}
static bool closeRequested(){if(terminationRequested)closing=true;return closing.load();}
static std::atomic<uint64_t> liveInput{0}; // packPad layout
static std::atomic<double> inputDelayMS{0}, inputQueueMS{0}, hostStartOffsetMS{0};
static std::atomic<double> sessionFPS{0};
static std::atomic<uint64_t> networkPeriodNS{16639000},networkCoreMaxNS{0},networkReplayMaxNS{0},networkInputMaxNS{0};
static std::atomic<uint64_t> networkCoreCPUmaxNS{0},networkCoreOffCPUmaxNS{0};
static uint64_t threadCPUTimeNS(){timespec t{};return clock_gettime(CLOCK_THREAD_CPUTIME_ID,&t)==0?uint64_t(t.tv_sec)*1000000000+uint64_t(t.tv_nsec):0;}
static std::atomic<uint64_t> networkCaptureMaxNS{0},networkRestoreMaxNS{0},networkStepMaxNS{0},networkHashMaxNS{0};
static std::atomic<bool> networkFiniteComplete{false};
static std::atomic<unsigned> networkPacingResets{0},networkFrames{0};
static AudioRing playback;
static std::atomic<bool> rollbackPlayer{false};
static std::atomic<unsigned> saveCompletedFrame{0},resumeFrame{0},resumeTotal{0};
static std::mutex saveStatusMutex;static std::string saveError;
static std::atomic<unsigned> rollbackCount{0},rollbackFrames{0},rollbackDepth{0},confirmedFrame{0};
static PresentationClock videoClock;
static std::atomic<uint64_t> discardedPictures{0};
static std::atomic<uint64_t> streamGaps{0},streamFrames{0},recoveredAudio{0},unrecoveredAudio{0};
struct QueuedPicture {Bytes pixels;unsigned width,height,frame;std::string role;double sample,deadline;
};
struct Presentation {
 std::mutex mutex;
 std::deque<QueuedPicture> pictures;
 FrameTimeline timeline;
 PlayerTimeline playerTimeline;
} presentation;
static void presentFrame(const Bytes &pixels,unsigned width,unsigned height,unsigned frame,const std::string &role,const emu_frame *sound=nullptr,unsigned pictureSamples=0){
 if([config[@"headless"] boolValue])return;
 uint64_t end=playback.position();if(sound && sound->audio_frames)end=playback.push(sound->audio,sound->audio_frames);
 std::lock_guard<std::mutex> lock(presentation.mutex);
 // Video follows the device's consumed sample position, not packet arrival.
 // Each picture and audio block now represents one simulation frame.
 uint64_t offset=pictureSamples?pictureSamples:(sound?sound->audio_frames:0);
 double sample=presentation.timeline.position(frame,end>=offset?end-offset:0);
 double due=presentation.playerTimeline.deadline(frame,CACurrentMediaTime(),networkPeriodNS.load()/1e9);
 presentation.pictures.push_back({pixels,width,height,frame,role,sample,due});
 // Include the watcher prebuffer and device presentation latency.
 while(presentation.pictures.size()>32){presentation.pictures.pop_front();++discardedPictures;}
}

@interface GameView : NXMetalVideoView
@property unsigned sourceFrame,lastDrawnFrame;
@property uint64_t drawnFrames;
@property double firstDraw,lastDraw,maximumDrawGap,maximumPlaybackDrawGap;
@property uint64_t playbackDrawStalls,playbackMicrostutters;
@end
@implementation GameView
-(BOOL)acceptsFirstResponder{return YES;}
-(void)didEncodeVideoFrame{if(_sourceFrame!=_lastDrawnFrame){double now=std::chrono::duration<double>(Clock::now().time_since_epoch()).count();if(_drawnFrames){double gap=now-_lastDraw;_maximumDrawGap=MAX(_maximumDrawGap,gap);if(_drawnFrames>1){_maximumPlaybackDrawGap=MAX(_maximumPlaybackDrawGap,gap);if(gap>0.050)++_playbackDrawStalls;if(gap>0.025)++_playbackMicrostutters;}}else _firstDraw=now;_lastDraw=now;_lastDrawnFrame=_sourceFrame;++_drawnFrames;}}

-(void)setKey:(NSEvent*)event down:(BOOL)down{if(mappedInput){if(down)pressedKeys.insert(event.keyCode);else pressedKeys.erase(event.keyCode);return;}const unsigned codes[]={126,125,123,124,7,6,1,0,12,13,36,48};for(unsigned i=0;i<12;i++)if(event.keyCode==codes[i]){if(down)keys|=1<<i;else keys&=~(1<<i);}}
-(void)keyDown:(NSEvent*)e{[self setKey:e down:YES];}
-(void)keyUp:(NSEvent*)e{[self setKey:e down:NO];}
@end
// Draw only while connecting; normal game rendering and audio are untouched.
@interface ConnectionAnimationView : NSView
@end
@implementation ConnectionAnimationView
-(void)drawRect:(NSRect)dirty {
 CGFloat mid=NSMidY(self.bounds),left=55,right=NSWidth(self.bounds)-55;
 NSColor *purple=[NSColor colorWithRed:0.72 green:0.35 blue:1 alpha:1],*blue=[NSColor colorWithRed:0.15 green:0.8 blue:1 alpha:1];
 BOOL reduced=NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
 double phase=reduced?0:CACurrentMediaTime()*0.65;
 for(int i=0;i<100;i++){
  CGFloat t=i/100.0,u=(i+1)/100.0;
  NSBezierPath *path=[NSBezierPath bezierPath];[path moveToPoint:NSMakePoint(left+(right-left)*t,mid+sin(t*M_PI*2)*20)];[path lineToPoint:NSMakePoint(left+(right-left)*u,mid+sin(u*M_PI*2)*20)];
  [[purple blendedColorWithFraction:t ofColor:blue]setStroke];path.lineWidth=3;[path stroke];
 }
 for(int i=0;i<3;i++){
  double t=fmod(phase+i/3.0,1.0);NSPoint p=NSMakePoint(left+(right-left)*t,mid+sin(t*M_PI*2)*20);
  NSColor *color=[purple blendedColorWithFraction:t ofColor:blue];
  [[color colorWithAlphaComponent:0.14]setFill];[[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(p.x-11,p.y-11,22,22)]fill];
  [color setFill];[[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(p.x-4,p.y-4,8,8)]fill];
 }
}
@end

@interface DisplayDriver : NSObject
@property(copy) void (^update)(CADisplayLink *);
@end
@implementation DisplayDriver
-(void)display:(CADisplayLink *)link{if(_update)_update(link);}
@end

// AppKit's synchronous zoom animation can hold the main loop for hundreds
// of milliseconds. Resize game windows immediately so playback keeps drawing.
@interface GameWindow : NSWindow
@end
@implementation GameWindow
-(NSTimeInterval)animationResizeTime:(NSRect)newFrame{return 0;}
@end
@interface WindowDelegate : NSObject<NSWindowDelegate>
@end
@implementation WindowDelegate
-(void)windowWillClose:(NSNotification*)n{closing=true;}
-(void)windowDidResignKey:(NSNotification*)n{
 keys=0;pressedKeys.clear();
 // Record focus changes for diagnosing unexpected backgrounding; never force
 // activation while the user is interacting with another application.
 NSString *report=config[@"audio_report"];
 if(![report isKindOfClass:NSString.class] || !report.length)return;
 dispatch_after(dispatch_time(DISPATCH_TIME_NOW,100*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
  NSRunningApplication *front=NSWorkspace.sharedWorkspace.frontmostApplication;
  NSDictionary *event=@{@"time":@([NSDate date].timeIntervalSince1970),@"front_app":front.bundleIdentifier ?: @"unknown",@"front_pid":@(front.processIdentifier)};
  NSData *data=[NSJSONSerialization dataWithJSONObject:event options:0 error:nil];
  NSString *path=[report stringByAppendingString:@".focus.jsonl"];
  int fd=open(path.fileSystemRepresentation,O_WRONLY|O_CREAT|O_APPEND|O_NOFOLLOW,0600);
  if(fd>=0){write(fd,data.bytes,data.length);write(fd,"\n",1);close(fd);}
 });
}
@end
static uint16_t controller(){if(mappedInput){if(!NSApp.keyWindow)return 0;uint16_t mask=__atomic_load_n(mappedInput,__ATOMIC_ACQUIRE)&0xfff;for(unsigned key:pressedKeys)if(key<128)mask|=__atomic_load_n(mappedInput+1+key,__ATOMIC_ACQUIRE)&0xfff;return mask;}uint16_t mask=keys;for(GCController *c in GCController.controllers){GCExtendedGamepad *g=c.extendedGamepad;if(!g)continue;GCControllerButtonInput *buttons[]={g.dpad.up,g.dpad.down,g.dpad.left,g.dpad.right,g.buttonA,g.buttonB,g.buttonX,g.buttonY,g.leftShoulder,g.rightShoulder,g.buttonMenu,g.buttonOptions};for(unsigned i=0;i<12;i++)if(buttons[i].pressed)mask|=1<<i;break;}if(const char *system=getenv("NX_NETPLAY_SYSTEM");system){if(std::string(system)=="openemu.system.nes")mask=(mask&0x3f)|((mask&(1<<10))>>4)|((mask&(1<<11))>>4);else if(std::string(system)=="openemu.system.gba")mask=(mask&0x3f)|((mask&(3<<8))>>2)|((mask&(3<<10))>>2);}return mask;}
static NSBitmapImageRep *bitmap(const Bytes &pixels,unsigned w,unsigned h){
 NSBitmapImageRep *b=[[NSBitmapImageRep alloc]initWithBitmapDataPlanes:nil pixelsWide:w pixelsHigh:h bitsPerSample:8 samplesPerPixel:3 hasAlpha:NO isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:w*3 bitsPerPixel:24];
 // Cache this once: bitmapData is an AppKit accessor, not a plain field.
 // Calling it for every channel cost ~10 million Objective-C calls/second.
 auto *destination=b.bitmapData;
 for(unsigned i=0;i<w*h;i++){uint16_t v=pixels[i*2]|(pixels[i*2+1]<<8);destination[i*3]=((v>>11)&31)*255/31;destination[i*3+1]=((v>>5)&63)*255/63;destination[i*3+2]=(v&31)*255/31;}return b;
}
struct Peer{unsigned slot=0;bool ready=false,connected=false,authenticated=false,transferringROM=false;uint64_t romOffset=0;std::string role,key,name;Clock::time_point born=Clock::now(),romProgressed=born;};
static ISteamNetworkingSockets *net=nullptr;static HSteamListenSocket listener=0;static HSteamNetConnection server=0,guest=0;static bool host=false,failed=false;static std::atomic<bool> running{false};static std::map<HSteamNetConnection,Peer> peers;
static void directParticipants(){
 if(!standalone())return;
 bool hosting=[config[@"standalone_role"] isEqual:@"host"];
 NSMutableArray *lines=[NSMutableArray array];
 [lines addObject:[NSString stringWithFormat:@"%@: %@ — connected",hosting?@"Host":[config[@"standalone_role"] isEqual:@"spectator"]?@"You (spectator)":@"You",directName(config[@"player_name"],hosting?@"Player 1":@"Player 2")]];
 unsigned admitted=0,watchers=0;
 for(auto &[c,p]:peers){if(p.authenticated){if(p.role=="spectator"){++watchers;continue;}++admitted;[lines addObject:[NSString stringWithFormat:@"%@: %@ — connected",hosting?@"Player 2":@"Host",p.name.empty()?(hosting?@"Player 2":@"Player 1"):ns(p.name)]];}
 else [lines addObject:p.connected?@"Player connecting — verifying game and code…":@"Incoming player — establishing connection…"];}
 if(hosting && config[@"watch_code"])[lines addObject:[NSString stringWithFormat:@"Spectators: %u/%@",watchers,config[@"spectator_limit"]]];
 if(!admitted)[lines addObject:hosting?@"Player 2 — waiting to connect":@"Host — waiting to connect"];
 [lines insertObject:[NSString stringWithFormat:@"Players connected: %u/2",[config[@"standalone_role"] isEqual:@"spectator"]?admitted:1+admitted] atIndex:0];
 std::lock_guard<std::mutex> lock(connectingMutex);connectingPlayers=str([lines componentsJoinedByString:@"\n"]);
}
static void verifyDirectCompatibility(NSDictionary *remote,NSDictionary *local){
 if(![remote isKindOfClass:NSDictionary.class])throw nx_direct::AdmissionError(nx_direct::Rejection::Invalid);
 auto same=[&](NSString *field){return local[field] && [remote[field] isEqual:local[field]];};
 if(!same(@"protocol"))throw nx_direct::AdmissionError(nx_direct::Rejection::Protocol);
 if(!same(@"rom_sha256"))throw nx_direct::AdmissionError(nx_direct::Rejection::ROM);
 if(!same(@"profile") || !same(@"runtime_sha256"))throw nx_direct::AdmissionError(nx_direct::Rejection::Core);
 if(!same(@"initial_state_sha256"))throw nx_direct::AdmissionError(nx_direct::Rejection::InitialState);
 if(![remote isEqual:local])throw nx_direct::AdmissionError(nx_direct::Rejection::Invalid);
}
static nx_direct::GuessLimiter directGuesses;
static uint64_t directSeconds(){return std::chrono::duration_cast<std::chrono::seconds>(Clock::now().time_since_epoch()).count();}
static std::string directSource(const SteamNetConnectionInfo_t &info){char ip[128];info.m_addrRemote.ToString(ip,sizeof(ip),false);return ip;}
static void connection(SteamNetConnectionStatusChangedCallback_t *e){
 if(e->m_info.m_eState==k_ESteamNetworkingConnectionState_Connecting && host){if(standalone() && !directGuesses.allowed(directSource(e->m_info),directSeconds())){net->CloseConnection(e->m_hConn,int(nx_direct::Rejection::Rate),"direct admission rate limited",false);return;}if(peers.size()>=(standalone()?4+[config[@"spectator_limit"] unsignedIntValue]:20)){net->CloseConnection(e->m_hConn,int(nx_direct::Rejection::Busy),"connection capacity",false);return;}peers[e->m_hConn]={};net->AcceptConnection(e->m_hConn);directParticipants();}
 if(e->m_info.m_eState==k_ESteamNetworkingConnectionState_Connected){peers[e->m_hConn].connected=true;directParticipants();}
 if(e->m_info.m_eState==k_ESteamNetworkingConnectionState_ClosedByPeer || e->m_info.m_eState==k_ESteamNetworkingConnectionState_ProblemDetectedLocally){if(!host && e->m_hConn==server)transferEndReason=e->m_info.m_eEndReason;fprintf(stderr,"Network connection ended (%d): %s\n",e->m_info.m_eEndReason,e->m_info.m_szEndDebug);if((peers.count(e->m_hConn) && peers.at(e->m_hConn).authenticated && peers.at(e->m_hConn).role=="guest") || (!host && e->m_hConn==server))failed=true;const char *rejection=nx_direct::rejectionMessage(e->m_info.m_eEndReason);connectionFailure=standalone() && !host && peers.count(e->m_hConn) && !peers.at(e->m_hConn).authenticated?(e->m_info.m_eState==k_ESteamNetworkingConnectionState_ClosedByPeer && rejection?rejection:"Could not connect to the direct host. Keep hosting running and check its address, UDP port and firewall or port forwarding."):e->m_info.m_eEndReason==k_ESteamNetConnectionEnd_Misc_P2P_Rendezvous?"Could not establish a connection. Check the lobby and direct/relay service, then try again.":"The other player disconnected or the network connection was lost.";net->CloseConnection(e->m_hConn,0,"closed",false);peers.erase(e->m_hConn);directParticipants();}
}
static bool directFileRoute(HSteamNetConnection c){SteamNetConnectionInfo_t info{};return net->GetConnectionInfo(c,&info) && info.m_eState==k_ESteamNetworkingConnectionState_Connected && !(info.m_nFlags&k_nSteamNetworkConnectionInfoFlags_Relayed);}
static bool send(HSteamNetConnection c,uint8_t type,const Bytes &payload={},bool reliable=true){if(((type>=20 && type<=23) || type==10 || type==11) && !directFileRoute(c))throw std::runtime_error("File transfers require a direct connection. No file data is sent through a relay. Import your own copy if direct connection is unavailable.");Bytes b{type};b.insert(b.end(),payload.begin(),payload.end());return net->SendMessageToConnection(c,b.data(),uint32_t(b.size()),reliable?k_nSteamNetworkingSend_ReliableNoNagle:k_nSteamNetworkingSend_UnreliableNoDelay,nullptr)==k_EResultOK;}
static void mustSend(HSteamNetConnection c,uint8_t t,const Bytes &b={}){if(!send(c,t,b))throw std::runtime_error("Player transport queue full");}
static std::string localAddress(){if(config[@"address"])return str(config[@"address"]);ifaddrs *all=nullptr;getifaddrs(&all);std::string result;for(auto p=all;p;p=p->ifa_next){if(!p->ifa_addr || p->ifa_addr->sa_family!=AF_INET)continue;auto a=(sockaddr_in*)p->ifa_addr;auto n=ntohl(a->sin_addr.s_addr);if((n>>24)==10 || (n>>16)==0xc0a8 || (n>>20)==0xac1){char buf[INET_ADDRSTRLEN];inet_ntop(AF_INET,&a->sin_addr,buf,sizeof(buf));result=buf;break;}}freeifaddrs(all);if(result.empty())result="127.0.0.1";return result;}
// The lobby never blocks the emulation owner. Only its immutable result crosses
// this mailbox; errors stop the session at a frame boundary.
class LobbyWorker {
 std::mutex mutex;std::condition_variable wake;bool stopping=false;
 NSDictionary *__strong latest;std::string error;std::thread worker;
public:
 explicit LobbyWorker(NSDictionary *initial):latest(initial),worker([this]{
  // During an upload the next room update confirms the guest import.
  const bool uploading=[config[@"serve_rom"] boolValue];
  LobbyRetry retry;auto interval=std::chrono::milliseconds(uploading?2000:15000);
  std::unique_lock<std::mutex> lock(mutex);
  while(!wake.wait_for(lock,interval,[this]{return stopping;})){
   lock.unlock();@autoreleasepool{try{
    retry.begin(Clock::now());
    if(!retry.canAttempt(Clock::now()))throw std::runtime_error("Lobby retry deadline exceeded");
    // Renew the lease first when due, even if the previous session read failed.
    NSDictionary *renewed=api(@"heartbeat",@"POST",@{});
    NSDictionary *result=renewed[@"play_key"]?renewed:api(@"session",@"GET");lock.lock();latest=result;retry.succeeded();lobbyRetrying=false;interval=std::chrono::milliseconds(uploading?2000:[renewed[@"heartbeat_seconds"] isEqual:@60]?60000:15000);
   }catch(const LobbyHTTPError &e){lock.lock();if(!retry.failed(e.status,Clock::now())){error=e.what();return;}++lobbyTransientRetries;lobbyRetrying=true;interval=retry.delay();}
    catch(const std::exception &e){lock.lock();error=e.what();return;}}
  }
 }){}
 void stop(){{std::lock_guard<std::mutex> lock(mutex);stopping=true;}wake.notify_one();}
 ~LobbyWorker(){stop();if(worker.joinable())worker.join();}
 NSDictionary *read(){std::lock_guard<std::mutex> lock(mutex);if(!error.empty())throw std::runtime_error(error);return latest;}
};
// One encoder consumes the newest frame. Replacing a queued frame is deliberate:
// watcher throughput cannot add work to the deterministic input schedule.
class VideoEncoder {
 struct Job{Bytes pixels,audio;std::array<Bytes,SpectatorHistory> previous;unsigned width,height,frame;std::vector<HSteamNetConnection> watchers;};
 std::mutex mutex;std::condition_variable wake;std::unique_ptr<Job> latest;bool stopping=false;uint64_t encoded=0,replaced=0,totalNS=0,maxNS=0,compressedFrames=0,compressedTotal=0,compressedMax=0,messageTotal=0,queueSkipped=0,sendFailures=0,statusFailures=0,compressionFailures=0,oversizeFrames=0;std::thread worker;
public:
 VideoEncoder():worker([this]{std::unique_lock<std::mutex> lock(mutex);for(;;){
  wake.wait(lock,[this]{return stopping || latest!=nullptr;});if(stopping)return;
  auto job=std::move(latest);lock.unlock();auto encodeStart=Clock::now();
  uint64_t jobCompressed=0,jobMessage=0,jobSkipped=0,jobFailures=0,jobStatusFailures=0,jobCompressionFailures=0,jobOversize=0;
  try{
   fitSpectator(job->pixels,job->width,job->height);
   StreamBundle bundle{job->frame,job->width,job->height,std::move(job->pixels),std::move(job->audio),std::move(job->previous)};
   Bytes b=encodeStream(bundle);
   if(b.empty())jobOversize=1;
   else{jobCompressed=b.size()-StreamHeaderBytes;jobMessage=b.size()+1;
    for(auto c:job->watchers){SteamNetConnectionRealTimeStatus_t status{};
     if(net->GetConnectionRealTimeStatus(c,&status,0,nullptr)!=k_EResultOK){++jobStatusFailures;continue;}
     if(status.m_cbPendingUnreliable>=256*1024){++jobSkipped;continue;}
     if(!send(c,8,b,false))++jobFailures;
    }
   }
  }catch(const std::exception &){++jobCompressionFailures;}
  auto elapsed=std::chrono::duration_cast<std::chrono::nanoseconds>(Clock::now()-encodeStart).count();
  lock.lock();++encoded;totalNS+=elapsed;maxNS=std::max(maxNS,uint64_t(elapsed));
  if(jobMessage){++compressedFrames;compressedTotal+=jobCompressed;compressedMax=std::max(compressedMax,jobCompressed);messageTotal+=jobMessage;}
  queueSkipped+=jobSkipped;sendFailures+=jobFailures;statusFailures+=jobStatusFailures;compressionFailures+=jobCompressionFailures;oversizeFrames+=jobOversize;
 }}){}
 ~VideoEncoder(){{std::lock_guard<std::mutex> lock(mutex);stopping=true;}wake.notify_one();if(worker.joinable())worker.join();}
 NSDictionary *metrics(){std::lock_guard<std::mutex> lock(mutex);return @{@"encoded_frames":@(encoded),@"replaced_stale_frames":@(replaced),@"average_encode_ms":@(encoded?totalNS/1e6/encoded:0),@"maximum_encode_ms":@(maxNS/1e6),@"compressed_frames":@(compressedFrames),@"compressed_total_bytes":@(compressedTotal),@"compressed_max_bytes":@(compressedMax),@"message_total_bytes":@(messageTotal),@"average_message_bytes":@(compressedFrames?double(messageTotal)/compressedFrames:0),@"estimated_60fps_bytes_per_second":@(compressedFrames?double(messageTotal)*60/compressedFrames:0),@"watcher_queue_skips":@(queueSkipped),@"send_failures":@(sendFailures),@"status_failures":@(statusFailures),@"compression_failures":@(compressionFailures),@"oversize_frames":@(oversizeFrames)};}
 void submit(const Bytes &pixels,const Bytes &audio,const std::array<Bytes,SpectatorHistory> &previous,unsigned w,unsigned h,unsigned frame,const std::vector<HSteamNetConnection> &watchers){
  if(watchers.empty())return;auto job=std::make_unique<Job>(Job{pixels,audio,previous,w,h,frame,watchers});
  {std::lock_guard<std::mutex> lock(mutex);if(latest)++replaced;latest=std::move(job);}wake.notify_one();
 }
};
// Ordered, reliable messages. Keep at most 512 KiB outstanding, below the
// host send buffer. Each request retains the original offset wire format.
struct ROMRequests {
 uint64_t next=0;
 template<class Send> void fill(uint64_t received,uint64_t total,Send send){
  while(next<total && next<received+32*SaveTransfer::chunkSize()){
   Bytes request;append(request,next,4);send(request);
   next+=SaveTransfer::chunkSize();
  }
 }
};
#include "direct_exchange.inc"
int runSession(){@autoreleasepool{
 directGuesses=nx_direct::GuessLimiter{};

 std::unique_ptr<SignalWorker> signalWorker;std::shared_ptr<SignalMailbox> signals;
 std::unique_ptr<LobbyWorker> lobbyWorker;std::unique_ptr<VideoEncoder> encoder;std::unique_ptr<SaveWriter> saveWriter;
 emu_runtime *core=nullptr;bool launched=false;std::string reportPath;unsigned completed=0,received=0;std::string lastHash,lastVideo;Bytes lastPixels,pendingAudio;std::array<Bytes,SpectatorHistory> audioHistory;unsigned lastW=0,lastH=0;uint64_t receivedAudioSamples=0,audioGaps=0;std::string lastAudio;
 try{
  for(NSString *key in (standalone()?@[@"rom"]:@[@"endpoint",@"room_id",@"token",@"rom"]))if(![config[key] isKindOfClass:NSString.class])throw std::runtime_error("Missing launch setting");
  if(!standalone())validateLobbyOrigin();
  networkFiniteComplete=false;networkCaptureMaxNS=0;networkRestoreMaxNS=0;networkStepMaxNS=0;networkHashMaxNS=0;networkCoreCPUmaxNS=0;networkCoreOffCPUmaxNS=0;networkPeriodNS=16639000;networkCoreMaxNS=0;networkReplayMaxNS=0;networkInputMaxNS=0;networkPacingResets=0;networkFrames=0;
  reportPath=str(config[@"report"]);bool headless=[config[@"headless"] boolValue];bool serveROM=[config[@"serve_rom"] boolValue];unsigned maxFrames=[config[@"frames"] unsignedIntValue];
  NSURLSessionConfiguration *hc=NSURLSessionConfiguration.ephemeralSessionConfiguration;hc.URLCache=nil;hc.HTTPCookieStorage=nil;hc.URLCredentialStorage=nil;
  if(!standalone())http=[NSURLSession sessionWithConfiguration:hc delegate:[NoRedirect new] delegateQueue:nil];
  NSDictionary *admission=api(@"session",@"GET");participants(admission[@"room"]);connecting("Verifying game and saved session…");std::string role=str(admission[@"room"][@"role"]);host=role=="host";directDetails();directParticipants();if(serveROM && (!host || !headless))throw std::runtime_error("ROM serving requires a headless host");bool watcher=role=="spectator";playback.setWatcher(watcher);
  unsigned playerCount=[admission[@"room"][@"capacity"] unsignedIntValue];if(!playerCount)playerCount=2;
  unsigned localPlayer=host?0:watcher?0:admission[@"room"][@"player_slot"]?[admission[@"room"][@"player_slot"] unsignedIntValue]:1;
  bool multitap=playerCount>2;
  if(playerCount<2 || playerCount>5 || localPlayer>=playerCount || (multitap && !nxRuntime.stepPlayers))throw std::runtime_error("Unsupported player topology");
  auto stepPlayers=[&](const SaveInputs &pads,emu_frame *out){return multitap?emu_step_players(core,pads.data(),playerCount,out):emu_step(core,pads[0],pads[1],out);};
  auto sendPlayers=[&](uint8_t type,const Bytes &b,HSteamNetConnection except=0){if(host){for(auto &[c,p]:peers)if(c!=except && p.authenticated && p.role=="guest")mustSend(c,type,b);}else mustSend(server,type,b);};
  Bytes state;std::string mode;
  NSDictionary *compat=openRuntime(config,playerCount,host,core,state,mode);
  const uint32_t stateSize=uint32_t(state.size());
  // Fixed for the whole session. Both handshake messages refuse any other mode.
  const bool useRollback=mode.compare(0,8,"rollback")==0,padMode=mode=="delay-pad-v1";
  if(multitap && !useRollback)throw std::runtime_error("Unsupported player topology");
  id preparedMode=[config[@"compatibility"] isKindOfClass:NSDictionary.class]?config[@"compatibility"][@"mode"]:nil;
  if(hasText(preparedMode) && str(preparedMode)!=mode)throw std::runtime_error("The network mode changed since this game was prepared. Start or join again.");
  rollbackPlayer=useRollback && !watcher;if(rollbackPlayer)playback.setRollbackPlayer();
  networkPeriodNS=uint64_t(emu_frame_duration_us(core))*1000;
  const std::string inputSystem=runtimeSystem(config),profile=str(compat[@"profile"]);
  const uint16_t maxMask=buttonLimit(inputSystem);
  auto diverged=[&](unsigned frame,const std::string &reason){
   return std::runtime_error(coreName(profile)+" ("+mode+") lost synchronization at frame "+std::to_string(frame)+": "+reason);
  };
  auto stateHash=[&](){check(emu_state_copy(core,state.data(),stateSize));return hash(canonicalState(state));};
  if(standalone())verifyDirectCompatibility(admission[@"room"][@"compatibility"],compat);else if(![compat isEqual:admission[@"room"][@"compatibility"]])throw std::runtime_error("Game or runtime changed since joining the lobby");
  SaveIdentity saveIdentity{str(compat[@"profile"]),saveDigestFromHex(str(compat[@"rom_sha256"])),saveDigestFromHex(str(compat[@"runtime_sha256"])),saveDigestFromHex(str(compat[@"initial_state_sha256"]))};
  SaveJournal journal(maxMask);journal.players=playerCount;journal.identity=saveIdentity;Bytes resumeBytes;SaveTransfer resumeTransfer;
  bool replayActive=false,replayDone=true,readySent=false,guestReady=false,saveRecording=true;
  unsigned baseFrame=0,replayed=0,runIndex=0,runOffset=0;std::string resumeHash=str(compat[@"initial_state_sha256"]);
  auto preparationStarted=Clock::now();
  if(config[@"resume_path"]){if(!useRollback)throw std::runtime_error(coreName(profile)+" uses delay mode and cannot load a saved multiplayer game");if(!host || ![config[@"resume_path"] isKindOfClass:NSString.class])throw std::runtime_error("Only a rollback host can load a saved game");
   resumeBytes=readMultiplayerSave(str(config[@"resume_path"]));journal=SaveJournal::decode(resumeBytes,saveIdentity,SaveLoadPolicy::VerifyReplay,maxMask);if(journal.players!=playerCount)throw std::runtime_error("Saved player count differs");baseFrame=journal.frames();resumeTotal=baseFrame;replayActive=true;replayDone=false;
  }
  // Delay sessions cannot restore, so they keep no resumable journal.
  if(host && useRollback && config[@"autosave_path"]){if(![config[@"autosave_path"] isKindOfClass:NSString.class])throw std::runtime_error("Invalid multiplayer save destination");saveWriter=std::make_unique<SaveWriter>(str(config[@"autosave_path"]));}
  Bytes saveCheckpoint=state;unsigned saveCheckpointFrame=0;
  // Verify the exact file being offered before anyone can request it.
  const std::string mediaSystem=hasText(config[@"system_identifier"])?str(config[@"system_identifier"]):systemFromProfile(profile);
  NSString *driver=host?arcadeDriver(config[@"arcade_driver"],mediaSystem):nil;
  NSString *mediaPath=hasText(config[@"transfer_path"])?config[@"transfer_path"]:config[@"rom"];
  std::unique_ptr<ROMSource> romSource;uint64_t romBytes=0;
  if(host && [config[@"allow_rom_transfer"] isEqual:@YES]){
   romSource=std::make_unique<ROMSource>(str(mediaPath),mediaLimit(mediaSystem));romBytes=romSource->size();
   if(romSource->digest()!=saveIdentity.rom)throw std::runtime_error("The game file changed. Import it again before sharing it.");
  }else if(host)romBytes=[[NSFileManager.defaultManager attributesOfItemAtPath:mediaPath error:nil] fileSize];
  // Declared after journal/checkpoint storage so unwinding still has access to
  // both. Only shutdown restores this trusted local snapshot; no replay output
  // is presented, and storage waits never run during normal gameplay.
  struct FinalSave {std::function<void()> action;void finish(){auto fn=std::move(action);if(fn)fn();}~FinalSave(){try{finish();}catch(...){}}};
  FinalSave finalSave{[&]{if(!saveWriter)return;
   try{
    if(saveRecording && replayDone && journal.frames()){
     check(emu_state_restore(core,saveCheckpoint.data(),uint32_t(saveCheckpoint.size())));
     journal.replayPlayersTail(saveCheckpointFrame,[&](unsigned,const SaveInputs &pads){emu_frame ignored{};check(stepPlayers(pads,&ignored));});
     check(emu_state_copy(core,state.data(),stateSize));journal.finalState=saveDigest(canonicalState(state));saveWriter->submit(journal);
    }
   }catch(const std::exception &e){std::lock_guard<std::mutex> lock(saveStatusMutex);saveError=e.what();}
   try{saveWriter->flush();saveCompletedFrame=saveWriter->completedFrames();auto issue=saveWriter->error();
    if(!issue.empty()){std::lock_guard<std::mutex> lock(saveStatusMutex);saveError=issue;}
   }catch(const std::exception &e){std::lock_guard<std::mutex> lock(saveStatusMutex);saveError=e.what();}
  }};
  SteamNetworkingIdentity localIdentity;localIdentity.Clear();
  if(admission[@"identity"] && !localIdentity.ParseString([admission[@"identity"] UTF8String]))throw std::runtime_error("Invalid lobby identity");
  SteamDatagramErrMsg err;if(!GameNetworkingSockets_Init(localIdentity.IsInvalid()?nullptr:&localIdentity,err))throw std::runtime_error(err);net=SteamNetworkingSockets();
  if(headless && [config[@"local_test_mode"] boolValue] && [config[@"network_debug"] boolValue]) SteamNetworkingUtils()->SetDebugOutputFunction(k_ESteamNetworkingSocketsDebugOutputType_Verbose, [](ESteamNetworkingSocketsDebugOutputType, const char *message){ fprintf(stderr,"GNS: %s\n",message); });
  SteamNetworkingConfigValue_t opt[8];opt[0].SetPtr(k_ESteamNetworkingConfig_Callback_ConnectionStatusChanged,(void*)&connection);opt[1].SetInt32(k_ESteamNetworkingConfig_IP_AllowWithoutAuth,2);opt[2].SetInt32(k_ESteamNetworkingConfig_SendBufferSize,1024*1024);opt[3].SetInt32(k_ESteamNetworkingConfig_RecvBufferSize,2*1024*1024);opt[4].SetInt32(k_ESteamNetworkingConfig_RecvBufferMessages,256);opt[5].SetInt32(k_ESteamNetworkingConfig_RecvMaxMessageSize,300000);opt[6].SetInt32(k_ESteamNetworkingConfig_TimeoutConnected,5000);
  // Multiple ICE handshakes share the room signaling channel. Give setup
  // enough time without extending the gameplay disconnect deadline.
  opt[7].SetInt32(k_ESteamNetworkingConfig_TimeoutInitial,multitap?45000:serveROM?transferConnectMS:10000);
  bool requestICE=!standalone() && config[@"connection"]!=nil;
  std::string preference=serveROM?"direct":config[@"connection"]?str(config[@"connection"]):"automatic";
  if(preference!="automatic" && preference!="direct" && preference!="relay")throw std::runtime_error("Invalid connection preference");
  if(headless && config[@"test_network"]){
   NSDictionary *test=config[@"test_network"];double lag=[test[@"lag_ms"] doubleValue],loss=[test[@"loss_percent"] doubleValue],jitter=[test[@"jitter_ms"] doubleValue],maximum=[test[@"jitter_max_ms"] doubleValue];
   if(!std::isfinite(lag) || !std::isfinite(loss) || !std::isfinite(jitter) || !std::isfinite(maximum) || lag<0 || lag>250 || loss<0 || loss>10 || jitter<0 || jitter>50 || maximum<jitter || maximum>100)throw std::runtime_error("Invalid network test settings");
   SteamNetworkingUtils()->SetGlobalConfigValueInt32(k_ESteamNetworkingConfig_FakePacketLag_Send,int(lag));
   SteamNetworkingUtils()->SetGlobalConfigValueFloat(k_ESteamNetworkingConfig_FakePacketLoss_Send,float(loss));
   if([test[@"both_directions"] boolValue]){SteamNetworkingUtils()->SetGlobalConfigValueInt32(k_ESteamNetworkingConfig_FakePacketLag_Recv,int(lag));SteamNetworkingUtils()->SetGlobalConfigValueFloat(k_ESteamNetworkingConfig_FakePacketLoss_Recv,float(loss));}
   SteamNetworkingUtils()->SetGlobalConfigValueFloat(k_ESteamNetworkingConfig_FakePacketJitter_Send_Avg,float(jitter));SteamNetworkingUtils()->SetGlobalConfigValueFloat(k_ESteamNetworkingConfig_FakePacketJitter_Send_Max,float(maximum));SteamNetworkingUtils()->SetGlobalConfigValueFloat(k_ESteamNetworkingConfig_FakePacketJitter_Send_Pct,100);
   if([test[@"both_directions"] boolValue]){SteamNetworkingUtils()->SetGlobalConfigValueFloat(k_ESteamNetworkingConfig_FakePacketJitter_Recv_Avg,float(jitter));SteamNetworkingUtils()->SetGlobalConfigValueFloat(k_ESteamNetworkingConfig_FakePacketJitter_Recv_Max,float(maximum));SteamNetworkingUtils()->SetGlobalConfigValueFloat(k_ESteamNetworkingConfig_FakePacketJitter_Recv_Pct,100);}
  }
  if(host && requestICE){api(@"launch",@"POST",@{@"transport":@"ice",@"route":ns(preference),@"delay":config[@"delay"]?:@3,@"purpose":serveROM?@"rom-transfer":@"game"});launched=true;}
  if(host && !requestICE){SteamNetworkingIPAddr address;address.Clear();
   if(standalone()){
    // Reply from the same interface whose address is shared with the guest.
    // Wildcard UDP on a Mac with Ethernet and Wi-Fi on the same subnet can
    // send replies from the other address, which GNS correctly rejects.
    if([config[@"direct_local_address"] isKindOfClass:NSString.class]){
     SteamNetworkingIPAddr local;local.Clear();
     if(local.ParseString([config[@"direct_local_address"] UTF8String]) && !local.IsIPv6AllZeros())address=local;
    }
    address.m_port=[config[@"direct_port"] unsignedIntValue];listener=net->CreateListenSocketIP(address,8,opt);
    if(!listener || !net->GetListenSocketAddress(listener,&address))throw std::runtime_error("Cannot bind the Direct Connect UDP port. Choose another port or close the previous host.");
    connecting(("Listening on UDP port "+std::to_string(address.m_port)+" — waiting for your friend…").c_str());
   }else{
   // Bind the advertised interface: wildcard replies can use a different LAN
   // address on a multi-homed Mac and are then rejected by the remote peer.
   std::string advertised=localAddress();if(!address.ParseString(advertised.c_str()))throw std::runtime_error("Invalid local game address");
   for(int attempt=0;attempt<8 && !listener;attempt++){address.m_port=49152+arc4random_uniform(16384);listener=net->CreateListenSocketIP(address,8,opt);}if(!listener || !net->GetListenSocketAddress(listener,&address))throw std::runtime_error("Cannot listen for players");api(@"launch",@"POST",@{@"address":ns(advertised),@"port":@(address.m_port),@"delay":config[@"delay"]?:@3});launched=true;}}
  // Waiting for the host is still an active membership. Renew before waiting
  // and every 15 seconds; otherwise a late start races the 60-second lease.
  // One session poll/second also stays below the lobby request budget.
  api(@"heartbeat",@"POST",@{});
  auto waitStart=Clock::now(),waitHeartbeat=waitStart+std::chrono::seconds(15);NSDictionary *session=nil;
  if(!standalone())connecting("Waiting for the host to start…");
  while(!(session=admission[@"session"]) || session==(id)NSNull.null){
   if(closeRequested())throw std::runtime_error("Game window closed while waiting for host");
   if(Clock::now()-waitStart>std::chrono::minutes(10))throw std::runtime_error("Host has not started this game");
   if(Clock::now()>=waitHeartbeat){api(@"heartbeat",@"POST",@{});waitHeartbeat=Clock::now()+std::chrono::seconds(15);}
   std::this_thread::sleep_for(std::chrono::seconds(1));admission=api(@"session",@"GET");
  }
  NSDictionary *watch=admission[@"watch"];
  auto watchRequest=[&](NSDictionary *request){
   return standalone() && host && watch[@"key"] && [request[@"key"] isEqual:watch[@"key"]] && [request[@"session"] isEqual:watch[@"session"]];
  };
  std::string sessionID=str(session[@"id"]),playKey=str(admission[@"play_key"]),hostKey=str(admission[@"host_key"]);unsigned delay=[session[@"delay"] unsignedIntValue];Lockstep schedule(delay,maxMask);PadLockstep padSchedule(delay);inputDelayMS=useRollback?0:delay*(networkPeriodNS.load()/1e6);
  std::map<unsigned,Clock::time_point> inputSampleTimes;
  bool ice=[session[@"transport"] isEqual:@"ice"];
  if(ice){
   std::string route=str(session[@"route"]);if(serveROM)route="direct";if(preference=="direct" && route=="relay")throw std::runtime_error("This room requires relay; select Automatic or Relay only");if(preference=="relay")route="relay";else if(preference=="direct" && route!="relay")route="direct";
   NSDictionary *settings=connectionSettings(admission,route!="direct",route=="relay");NSArray *stun=settings[@"stun_servers"],*turn=settings[@"turn_servers"];
   if(route=="relay" && !turn.count)throw std::runtime_error("Relay service is not configured for this lobby");
   auto utils=SteamNetworkingUtils();
   utils->SetGlobalConfigValuePtr(k_ESteamNetworkingConfig_Callback_ConnectionStatusChanged,(void*)&connection);
   utils->SetGlobalConfigValueInt32(k_ESteamNetworkingConfig_P2P_Transport_ICE_Implementation,1);
   utils->SetGlobalConfigValueInt32(k_ESteamNetworkingConfig_P2P_Transport_ICE_Enable,(headless && [config[@"test_network"][@"relay_candidates_only"] boolValue])?1:route=="relay"?1:(route=="direct" || !turn.count)?6:7);
   utils->SetGlobalConfigValueString(k_ESteamNetworkingConfig_P2P_STUN_ServerList,[[stun componentsJoinedByString:@","] UTF8String]);
   utils->SetGlobalConfigValueString(k_ESteamNetworkingConfig_P2P_TURN_ServerList,route=="direct"?"" : [[turn componentsJoinedByString:@","] UTF8String]);
   if(turn.count && route!="direct"){
    if([settings[@"turn_expires_at"] isKindOfClass:NSNumber.class])installedTURNExpiresAt=[settings[@"turn_expires_at"] longLongValue];
    if(![settings[@"turn_username"] isKindOfClass:NSString.class] || ![settings[@"turn_password"] isKindOfClass:NSString.class])throw std::runtime_error("Missing relay credentials");
    NSMutableArray *users=[NSMutableArray array],*passwords=[NSMutableArray array];for(NSUInteger i=0;i<turn.count;i++){[users addObject:settings[@"turn_username"]];[passwords addObject:settings[@"turn_password"]];}
    utils->SetGlobalConfigValueString(k_ESteamNetworkingConfig_P2P_TURN_UserList,[[users componentsJoinedByString:@","] UTF8String]);
    utils->SetGlobalConfigValueString(k_ESteamNetworkingConfig_P2P_TURN_PassList,[[passwords componentsJoinedByString:@","] UTF8String]);
   }
   signals=std::make_shared<SignalMailbox>();signalWorker=std::make_unique<SignalWorker>(signals,sessionID,[admission[@"signaling_request_ids"] isEqual:@YES]);
   if(host){listener=net->CreateListenSocketP2P(0,8,opt);if(!listener)throw std::runtime_error("Cannot create P2P listener");}
   else{SteamNetworkingIdentity remote;remote.Clear();if(!remote.ParseString([admission[@"host_identity"] UTF8String]))throw std::runtime_error("Invalid host identity");server=net->ConnectP2PCustomSignaling(new LobbySignaler(signals,str(admission[@"host_identity"])),&remote,0,8,opt);if(!server)throw std::runtime_error("Cannot start ICE connection");peers[server]={};}
  }else if(!host){
   if(preference=="relay")throw std::runtime_error("This room uses LAN transport; relay-only cannot join");
   SteamNetworkingIPAddr address;address.Clear();std::string endpoint=str(session[@"address"])+":"+std::to_string([session[@"port"] unsignedIntValue]);if(standalone()?!parseDirectAddress(address,str(config[@"direct_address"]),[config[@"direct_port"] unsignedIntValue]):!address.ParseString(endpoint.c_str()))throw std::runtime_error("Invalid host address or hostname");server=net->ConnectByIPAddress(address,8,opt);if(!server)throw std::runtime_error("Cannot connect to host");peers[server]={};
  }
  if(!standalone() || !host)connecting("Establishing player connection…");
  if(!standalone())lobbyWorker=std::make_unique<LobbyWorker>(admission);
  if(host)encoder=std::make_unique<VideoEncoder>();
  std::ofstream traceLog;if(!reportPath.empty())traceLog.open(reportPath+".hashes");
  std::vector<SaveInputs> trace;if(config[@"trace"]){std::ifstream f(str(config[@"trace"]));unsigned n,a;while(f>>n){SaveInputs pads{};if(n!=trace.size()+1)throw std::runtime_error("Invalid test frame");for(unsigned p=0;p<playerCount;++p){if(!(f>>a) || a>4095)throw std::runtime_error("Invalid test input");pads[p]=a;}trace.push_back(pads);}}
  std::map<unsigned,std::string> localHashes,remoteHashes;
  std::map<unsigned,std::map<unsigned,std::string>> multiHashes;
  auto compare=[&](){
   if(multitap){for(auto it=multiHashes.begin();it!=multiHashes.end();){auto own=localHashes.find(it->first);if(own==localHashes.end()){++it;continue;}
    for(auto &[slot,h]:it->second)if(h!=own->second)throw diverged(it->first,"player "+std::to_string(slot+1)+" has a different game state");
    if(it->second.size()==(host?playerCount-1:1)){localHashes.erase(own);it=multiHashes.erase(it);}else ++it;
   }if(localHashes.size()>10 || multiHashes.size()>10)throw diverged(completed,"player state checks timed out");return;}
   for(auto it=remoteHashes.begin();it!=remoteHashes.end();){auto own=localHashes.find(it->first);if(own==localHashes.end()){++it;continue;}if(own->second!=it->second)throw diverged(it->first,"the players have different game states");localHashes.erase(own);it=remoteHashes.erase(it);}if(localHashes.size()>10 || remoteHashes.size()>10)throw diverged(completed,"state checks timed out");};
  emu_frame rollbackOutput{};RollbackAudio correctedAudio;std::vector<int16_t> audible;
  auto checkpoint=[&](unsigned f,const Bytes &snapshot){const Bytes shared=canonicalState(snapshot);if(host && saveRecording && saveWriter){saveCheckpoint=snapshot;saveCheckpointFrame=baseFrame+f;journal.finalState=saveDigest(shared);saveWriter->submit(journal);}auto hashBegin=Clock::now();lastHash=hash(shared);networkHashMaxNS=std::max(networkHashMaxNS.load(),uint64_t(std::chrono::duration_cast<std::chrono::nanoseconds>(Clock::now()-hashBegin).count()));localHashes[f]=lastHash;Bytes b;append(b,f,4);b.insert(b.end(),lastHash.begin(),lastHash.end());sendPlayers(4,b);compare();if(traceLog)traceLog<<f<<" state "<<lastHash<<"\n";};
  Rollback rollback(playerCount,localPlayer,[&](){auto begin=Clock::now();Bytes saved(stateSize);check(emu_state_copy(core,saved.data(),stateSize));networkCaptureMaxNS=std::max(networkCaptureMaxNS.load(),uint64_t(std::chrono::duration_cast<std::chrono::nanoseconds>(Clock::now()-begin).count()));return saved;},
   [&](const Bytes &saved){auto begin=Clock::now();check(emu_state_restore(core,saved.data(),uint32_t(saved.size())));networkRestoreMaxNS=std::max(networkRestoreMaxNS.load(),uint64_t(std::chrono::duration_cast<std::chrono::nanoseconds>(Clock::now()-begin).count()));correctedAudio.corrected();},
   [&](unsigned,const SaveInputs &pads,bool replay){auto begin=Clock::now();emu_frame output{};check(replay && nxRuntime.stepReplay ? nxRuntime.stepReplay(core,pads.data(),playerCount,&output) : stepPlayers(pads,&output));networkStepMaxNS=std::max(networkStepMaxNS.load(),uint64_t(std::chrono::duration_cast<std::chrono::nanoseconds>(Clock::now()-begin).count()));if(!replay)rollbackOutput=output;},checkpoint,
   [&](unsigned f,const SaveInputs &pads){if(host && saveRecording){try{journal.append(baseFrame+f,pads);}catch(const std::exception &e){saveRecording=false;std::lock_guard<std::mutex> lock(saveStatusMutex);saveError=e.what();}}},maxMask);
  InputTransport inputTransport(maxMask);uint64_t inputPackets=0,inputSendDrops=0;auto lastInputSend=Clock::time_point{};
  auto sendInputs=[&](){if(!send(host?guest:server,3,inputTransport.packet(),false))++inputSendDrops;++inputPackets;lastInputSend=Clock::now();};
  auto nextFrame=[&](){return useRollback?rollback.next():padMode?padSchedule.next():schedule.next();};
  auto inputsReady=[&](){return useRollback?rollback.ready():padMode?padSchedule.ready():schedule.ready();};
  auto finished=[&](){return !useRollback || watcher || (rollback.confirmed()>=maxFrames && (multitap || inputTransport.drained()));};
  auto telemetryTime=Clock::now();
  auto progress=Clock::now(),pace=progress;unsigned sampled=0;uint16_t sampledMask=0;bool hello=false;auto endWait=Clock::time_point{};auto firstStep=Clock::time_point{},lastStep=firstStep,waitingSince=firstStep;uint64_t coreNS=0,maxCoreNS=0,networkWaitNS=0;unsigned pacingResets=0;
  std::set<std::string> romDownloads;
  preparationStarted=Clock::now();auto romMoved=preparationStarted;
  while(!closeRequested()){@autoreleasepool{
   auto now=Clock::now();if(maxFrames && completed>=maxFrames && (watcher || (finished() && localHashes.empty() && remoteHashes.empty())) && (failed || (endWait!=Clock::time_point{} && now-endWait>std::chrono::seconds(1))))break;if(failed)throw std::runtime_error(connectionFailure.empty()?"Player disconnected; game stopped":connectionFailure);
   // Once a finite validation run has verified its final checkpoint, drain
   // GNS without racing a peer's lobby teardown. Live sessions keep polling.
   bool verifiedEnd=maxFrames && completed>=maxFrames && (watcher || (finished() && localHashes.empty() && remoteHashes.empty()));
   if(verifiedEnd){if(endWait==Clock::time_point{})endWait=now;
    // Request stop without joining HTTP workers on the simulation owner.
    // Their destructors join only after the final GNS/ACK drain loop exits.
    if(signalWorker)signalWorker->stop();if(lobbyWorker)lobbyWorker->stop();}
   else{endWait=Clock::time_point{};
    if(lobbyWorker)admission=lobbyWorker->read();participants(admission[@"room"]);
    if(serveROM && [admission[@"room"][@"rom_request"][@"status"] isEqual:@"received"])break;
    // Allow the full connection setup first. After that both the transfer and
    // the guest's import must keep moving.
    if(serveROM && Clock::now()-romMoved>(romDownloads.empty()?std::chrono::seconds(60):transferStall))throw std::runtime_error("Game transfer stopped: no progress before the import completed");
    if(admission[@"session"]==(id)NSNull.null || ![admission[@"session"][@"id"] isEqual:ns(sessionID)])throw std::runtime_error("Host ended the game");
    if(signalWorker)signalWorker->poll(net,host);
   }
   net->RunCallbacks();std::vector<HSteamNetConnection> connections;for(auto &[c,p]:peers)connections.push_back(c);
   for(auto c:connections){auto it=peers.find(c);if(it==peers.end())continue;Peer &peer=it->second;
    if(host && peer.authenticated){bool allowed=standalone() && peer.role=="spectator" && watch[@"key"] && peer.key==str(watch[@"key"]);for(NSDictionary *p in admission[@"peers"])if(str(p[@"key"])==peer.key && str(p[@"role"])==peer.role)allowed=true;if(!allowed){if(peer.role=="guest")throw std::runtime_error("Player membership expired");net->CloseConnection(c,0,"membership ended",false);peers.erase(c);continue;}}
    if(!peer.authenticated && now-(peer.transferringROM?peer.romProgressed:peer.born)>(peer.transferringROM?transferStall:std::chrono::seconds(ice?(multitap || serveROM?60:30):10))){if(!host)throw std::runtime_error("Handshake timed out");net->CloseConnection(c,0,"timeout",false);peers.erase(c);continue;}
    for(int m=0;m<64;m++){SteamNetworkingMessage_t *msg=nullptr;int count=net->ReceiveMessagesOnConnection(c,&msg,1);if(count<0)break;if(!count)break;Bytes b((uint8_t*)msg->m_pData,(uint8_t*)msg->m_pData+msg->m_cbSize);msg->Release();
     try{
      if(b.empty() || b.size()>300000)throw std::runtime_error("Invalid packet size");unsigned type=b[0];Bytes payload(b.begin()+1,b.end());
      if(host && standalone() && !peer.authenticated && type==30) {
       NSDictionary *request=object(payload);
       bool viewing=watchRequest(request);
       if(!viewing && (![request[@"key"] isEqual:admission[@"play_key"]] || ![request[@"session"] isEqual:ns(sessionID)])){
        SteamNetConnectionInfo_t info{};net->GetConnectionInfo(c,&info);directGuesses.failed(directSource(info),directSeconds());throw nx_direct::AdmissionError(nx_direct::Rejection::Code);
       }
       if(![request[@"stream_version"] isEqual:@8])throw nx_direct::AdmissionError(nx_direct::Rejection::Protocol);
       if(!viewing && (running || guest))throw nx_direct::AdmissionError(nx_direct::Rejection::Busy);
       NSString *art=[config[@"game_artwork"] isKindOfClass:NSString.class] && [config[@"game_artwork"] length]<=49152?config[@"game_artwork"]:@"";
       NSMutableDictionary *details=[@{@"spectator":@(viewing),@"key":viewing?watch[@"host"]:ns(hostKey),@"session":viewing?watch[@"session"]:ns(sessionID),@"compatibility":compat,@"game":directName(config[@"game_name"],@"Host game"),@"system":ns(mediaSystem),@"bytes":@(romBytes),@"allow_downloads":@(!viewing && [config[@"allow_rom_transfer"] boolValue]),@"artwork":art} mutableCopy];
       if(driver)details[@"arcade_driver"]=driver;
       mustSend(c,31,json(details));continue;
      }
      if(host && (type==20 || type==22)) {
       if(!directFileRoute(c))throw std::runtime_error("File transfers require a direct peer connection");
       if(running || ![config[@"allow_rom_transfer"] isEqual:@YES]) {
        mustSend(c,24,json(@{@"error":@"The host has not allowed ROM sharing, or gameplay has already started."}));continue;
       }
       auto allowedPlayer=[&](const std::string &key){for(NSDictionary *p in admission[@"peers"])if(str(p[@"key"])==key && [p[@"role"] isEqual:@"guest"] && (!multitap || ([admission[@"room"][@"rom_request"][@"status"] isEqual:@"approved"] && [admission[@"room"][@"rom_request"][@"slot"] unsignedIntValue]==[p[@"slot"] unsignedIntValue])))return true;return false;};
       if(type==20){
        NSDictionary *h=object(payload);if(![h[@"key"] isKindOfClass:NSString.class] || [h[@"key"] length]>256)throw std::runtime_error("Invalid ROM request key");std::string key=str(h[@"key"]);
        if(peer.authenticated || peer.transferringROM || ![h[@"session"] isEqual:ns(sessionID)] || ![h[@"compatibility"] isEqual:compat] || !allowedPlayer(key) || (!standalone() && romDownloads.count(key)))throw std::runtime_error("ROM transfer not authorized");
        if(!romSource || !romBytes)throw std::runtime_error("The host game is not available for download");
        romDownloads.insert(key);peer.key=key;peer.transferringROM=true;peer.romProgressed=romMoved=progress=preparationStarted=Clock::now();
        // This GNS version uses fixed pacing. Change only the authorized
        // file peer, keeping a more conservative pace outside the LAN.
        SteamNetConnectionInfo_t route{};
        bool fast=net->GetConnectionInfo(c,&route) && ((route.m_nFlags&k_nSteamNetworkConnectionInfoFlags_Fast) || route.m_addrRemote.IsLocalHost());
        const int rate=(fast?32:4)*1024*1024;
        SteamNetworkingUtils()->SetConnectionConfigValueInt32(c,k_ESteamNetworkingConfig_SendRateMax,rate);
        SteamNetworkingUtils()->SetConnectionConfigValueInt32(c,k_ESteamNetworkingConfig_SendRateMin,rate);
        NSMutableDictionary *offer=[@{@"key":ns(hostKey),@"session":ns(sessionID),@"sha256":compat[@"rom_sha256"],@"bytes":@(romBytes),@"system":ns(mediaSystem)} mutableCopy];
        if(driver)offer[@"arcade_driver"]=driver;
        NSString *art=config[@"game_artwork"],*summary=config[@"game_summary"];
        if([art isKindOfClass:NSString.class] && art.length<=32768)offer[@"artwork"]=art;
        if([summary isKindOfClass:NSString.class] && [summary lengthOfBytesUsingEncoding:NSUTF8StringEncoding]<=8192)offer[@"summary"]=summary;
        if(json(offer).size()>60000)[offer removeObjectForKey:@"summary"];
        mustSend(c,21,json(offer));
       }else{
        if(!peer.transferringROM || !allowedPlayer(peer.key))throw std::runtime_error("Player no longer admitted");
        Reader request{payload};uint64_t offset=request.get(4);request.end();
        if(!romSource || offset!=peer.romOffset || offset>=romBytes)throw std::runtime_error("Invalid ROM chunk request");
        const Bytes data=romSource->chunk(offset);
        Bytes chunk;append(chunk,offset,4);chunk.insert(chunk.end(),data.begin(),data.end());mustSend(c,23,chunk);peer.romOffset+=data.size();
        // A long upload is progress for the host too, not idle preparation time.
        peer.romProgressed=romMoved=progress=preparationStarted=Clock::now();
        romProgress(@"Uploading ROM…",peer.romOffset,romBytes);
       }
       continue;
      }
      if(serveROM)throw std::runtime_error("ROM transfer is in progress; wait for the host to Start Game");
      if(peer.transferringROM)throw std::runtime_error("ROM transfer must finish before gameplay reconnects");
      if(type==1 && host && !peer.authenticated){NSDictionary *h=object(payload);
       bool viewing=watchRequest(h) && [h[@"role"] isEqual:@"spectator"];
       if(standalone() && !viewing && (![h[@"session"] isEqual:ns(sessionID)] || ![h[@"key"] isEqual:admission[@"play_key"]])){SteamNetConnectionInfo_t info{};net->GetConnectionInfo(c,&info);directGuesses.failed(directSource(info),directSeconds());throw nx_direct::AdmissionError(nx_direct::Rejection::Code);}if(standalone()){if(![h[@"stream_version"] isEqual:@8])throw nx_direct::AdmissionError(nx_direct::Rejection::Protocol);verifyDirectCompatibility(h[@"compatibility"],compat);}else if(![h[@"stream_version"] isEqual:@8] || ![h[@"session"] isEqual:ns(sessionID)] || ![h[@"compatibility"] isEqual:compat])throw std::runtime_error("Incompatible peer");std::string key=str(h[@"key"]),claimed=str(h[@"role"]);if(claimed=="guest" && ![h[@"netcode"] isEqual:ns(mode)])throw nx_direct::AdmissionError(nx_direct::Rejection::Netcode);bool allowed=false;for(NSDictionary *p in admission[@"peers"])if(str(p[@"key"])==key && str(p[@"role"])==claimed){allowed=true;peer.slot=p[@"slot"]?[p[@"slot"] unsignedIntValue]:1;}
       if(viewing){
        unsigned watching=0;
        for(auto &[other,p]:peers)if(p.authenticated && p.role=="spectator")++watching;
        if(watching>=[watch[@"limit"] unsignedIntValue])throw nx_direct::AdmissionError(nx_direct::Rejection::WatchFull);
        allowed=true;
       }
       if(!allowed || (claimed!="guest" && claimed!="spectator"))throw std::runtime_error("Unadmitted peer");for(auto &[other,p]:peers)if(!viewing && other!=c && p.authenticated && p.key==key)throw std::runtime_error("Duplicate peer");
       if(claimed=="guest" && (running || peer.slot==0 || peer.slot>=playerCount || (!multitap && guest)))throw nx_direct::AdmissionError(nx_direct::Rejection::Busy);peer.key=key;peer.role=claimed;peer.authenticated=true;peer.name=str(directName(h[@"player_name"],host?@"Player 2":@"Player 1"));directParticipants();if(!viewing)connecting("Player connected — synchronizing game…");if(claimed=="guest"){for(auto &[other,p]:peers)if(other!=c && p.authenticated && p.role=="guest" && p.slot==peer.slot)throw std::runtime_error("Duplicate player slot");if(!guest)guest=c;}
       // GNS defaults to 256 KiB/s; compressed LAN video plus stereo PCM
       // exceeds that. Current PCM plus twelve history blocks uses about 28 KiB/frame.
       // 4 MiB/s permits about 68 KiB/frame at 60 Hz, leaving video/packet headroom.
       // Keep the 256 KiB queue bound so a slow watcher cannot accumulate latency.
       // Player connections retain their independent input/control budget.
       if(claimed=="spectator"){SteamNetworkingUtils()->SetConnectionConfigValueInt32(c,k_ESteamNetworkingConfig_SendRateMin,4*1024*1024);SteamNetworkingUtils()->SetConnectionConfigValueInt32(c,k_ESteamNetworkingConfig_SendRateMax,4*1024*1024);}
       if(h[@"preferred_period_ns"] && ![h[@"preferred_period_ns"] isKindOfClass:NSNumber.class])throw std::runtime_error("Invalid requested session cadence");
       if(claimed=="guest" && useRollback){uint64_t native=uint64_t(emu_frame_duration_us(core))*1000;auto period=chooseSessionPeriod(native,[config[@"display_period_ns"] unsignedLongLongValue],[h[@"preferred_period_ns"] unsignedLongLongValue],[h[@"pacing_v1"] isEqual:@YES],playerCount);networkPeriodNS=period;playback.setClockRate(double(native)/period);}
       mustSend(c,2,json(@{@"player_name":directName(config[@"player_name"],@"Player 1"),@"period_ns":@(networkPeriodNS.load()),@"key":viewing?watch[@"host"]:ns(hostKey),@"session":viewing?watch[@"session"]:ns(sessionID),@"compatibility":compat,@"stream_version":@8,@"netcode":ns(mode),@"resume_bytes":@(resumeBytes.size()),@"resume_frames":@(baseFrame),@"resume_sha256":resumeBytes.empty()?@"":ns(saveDigestHex(saveDigest(resumeBytes)))}));continue;
      }
      if(type==2 && !host && !peer.authenticated){NSDictionary *h=object(payload);if(![h[@"stream_version"] isEqual:@8] || ![h[@"key"] isEqual:ns(hostKey)] || ![h[@"session"] isEqual:ns(sessionID)] || ![h[@"compatibility"] isEqual:compat])throw std::runtime_error("Host verification failed");if(!watcher && ![h[@"netcode"] isEqual:ns(mode)])throw nx_direct::AdmissionError(nx_direct::Rejection::Netcode);peer.authenticated=true;peer.name=str(directName(h[@"player_name"],host?@"Player 2":@"Player 1"));directParticipants();connecting("Player connected — synchronizing game…");
       if(!watcher){
        if(h[@"period_ns"] && ![h[@"period_ns"] isKindOfClass:NSNumber.class])throw std::runtime_error("Invalid negotiated session cadence");
        uint64_t native=uint64_t(emu_frame_duration_us(core))*1000,period=h[@"period_ns"]?[h[@"period_ns"] unsignedLongLongValue]:native;
        if(!validSessionPeriod(native,period) || (multitap && period!=native))throw std::runtime_error("Invalid negotiated session cadence");networkPeriodNS=period;playback.setClockRate(double(native)/period);
        if(![h[@"resume_bytes"] isKindOfClass:NSNumber.class] || ![h[@"resume_frames"] isKindOfClass:NSNumber.class] || ![h[@"resume_sha256"] isKindOfClass:NSString.class])throw std::runtime_error("Invalid saved-game offer");
        auto count=[h[@"resume_bytes"] unsignedLongLongValue],frames=[h[@"resume_frames"] unsignedLongLongValue];
        if(count>SaveJournal::MaxBytes || frames>SaveJournal::MaxFrames || bool(count)!=bool(frames) || (!count && [h[@"resume_sha256"] length]))throw std::runtime_error("Invalid saved-game offer bounds");
        if(count && !useRollback)throw std::runtime_error(coreName(profile)+" uses delay mode and cannot resume a saved multiplayer game");
        if(count){resumeTransfer.begin(size_t(count),saveDigestFromHex(str(h[@"resume_sha256"])));resumeTotal=unsigned(frames);replayDone=false;Bytes request;append(request,0,4);mustSend(c,10,request);}
        else{Bytes ready(resumeHash.begin(),resumeHash.end());mustSend(c,6,ready);readySent=true;}
       }else running=true;progress=Clock::now();continue;}
      if(!peer.authenticated)throw std::runtime_error("Message before admission");
      // Only the authenticated player can request journal chunks, and only
      // the authenticated host can supply them. One request in flight bounds
      // queued reliable data; remote bytes are never passed to state_restore.
      if(type==10 && host && peer.role=="guest" && !running && !resumeBytes.empty()){
       Reader request{payload};size_t offset=size_t(request.get(4));request.end();if(offset>=resumeBytes.size() || offset%SaveTransfer::chunkSize())throw std::runtime_error("Invalid saved-game chunk request");
       size_t count=std::min(SaveTransfer::chunkSize(),resumeBytes.size()-offset);Bytes chunk;append(chunk,offset,4);chunk.insert(chunk.end(),resumeBytes.begin()+offset,resumeBytes.begin()+offset+count);mustSend(c,11,chunk);progress=Clock::now();continue;
      }
      if(type==11 && !directFileRoute(c))throw std::runtime_error("Saved-game transfers require a direct peer connection");
      if(type==11 && !host && !watcher && c==server && !running && !replayActive && !replayDone){
       Reader chunk{payload};size_t offset=size_t(chunk.get(4));Bytes bytes(payload.begin()+chunk.pos,payload.end());resumeTransfer.put(offset,bytes);
       if(resumeTransfer.complete()){journal=SaveJournal::decode(resumeTransfer.finish(),saveIdentity,SaveLoadPolicy::VerifyReplay,maxMask);if(journal.players!=playerCount)throw std::runtime_error("Saved player count differs");if(journal.frames()!=resumeTotal)throw std::runtime_error("Saved-game frame count differs from offer");baseFrame=journal.frames();replayActive=true;}
       else{Bytes request;append(request,resumeTransfer.received(),4);mustSend(c,10,request);}progress=Clock::now();continue;
      }
      if(type==6 && host && peer.role=="guest" && !running){
       std::string expected=baseFrame?saveDigestHex(journal.finalState):str(compat[@"initial_state_sha256"]);
       if(payload.size()!=64 || std::string(payload.begin(),payload.end())!=expected)throw std::runtime_error("Player restored a different saved-game state");peer.ready=true;guestReady=true;progress=Clock::now();continue;
      }
      if(type==7 && !host && !watcher && !running){if(!replayDone || !readySent || payload.size()!=64 || std::string(payload.begin(),payload.end())!=resumeHash)throw std::runtime_error("Invalid restored start state");running=true;progress=pace=Clock::now();continue;}
      if(type==3 && !multitap && !watcher && (running || useRollback) && (host?c==guest:c==server)){
       // An unreliable input may overtake reliable START. Authentication and
       // the bounded input window are enough to buffer it before simulation.
       if(useRollback){for(auto [f,mask]:inputTransport.receive(payload,nextFrame()))rollback.putRemote(f,mask);}
       else if(padMode){Reader r{payload};unsigned f=static_cast<unsigned>(r.get(4));uint64_t pad=r.get(8);r.end();if(f<=delay)throw std::runtime_error("Invalid input frame");padSchedule.put(host?1:0,f,pad);}
       else{Reader r{payload};unsigned f=static_cast<unsigned>(r.get(4));uint16_t mask=static_cast<uint16_t>(r.get(2));r.end();if(f<=delay)throw std::runtime_error("Invalid input frame");schedule.put(host?1:0,f,mask);}continue;}
      if(type==13 && multitap && !watcher && (host?peer.role=="guest":c==server)){
       Reader r{payload};unsigned slot=static_cast<unsigned>(r.get(1)),f=static_cast<unsigned>(r.get(4));uint16_t mask=static_cast<uint16_t>(r.get(2));r.end();
       if(slot>=playerCount || slot==localPlayer || (host && slot!=peer.slot))throw std::runtime_error("Invalid input owner");
       rollback.putRemote(slot,f,mask);
       if(host)sendPlayers(13,payload,c);
       continue;
      }
      if(type==4 && !watcher && running && (host?peer.role=="guest":c==server)){Reader r{payload};unsigned f=static_cast<unsigned>(r.get(4));if(!f || f%60 || f>nextFrame()+120 || f+120<nextFrame() || payload.size()!=68)throw std::runtime_error("Invalid state checkpoint");std::string h(payload.begin()+4,payload.end());if(multitap){auto &hashes=multiHashes[f];unsigned slot=host?peer.slot:0;if(hashes.count(slot) && hashes[slot]!=h)throw std::runtime_error("Conflicting player checkpoint");hashes[slot]=h;compare();continue;}if(remoteHashes.count(f) && remoteHashes[f]!=h)throw std::runtime_error("Conflicting checkpoint");remoteHashes[f]=h;compare();continue;}
      if(type==8 && watcher && c==server){auto bundle=decodeStream(payload);unsigned f=bundle.frame,w=bundle.width,h=bundle.height;
       if(f>completed){uint64_t recovered=0,missing=0;Bytes audible=streamAudio(bundle,completed,recovered,missing);recoveredAudio+=recovered;unrecoveredAudio+=missing;bool gap=completed==0 || f!=completed+1;if(completed && gap){++audioGaps;++streamGaps;}++streamFrames;completed=f;lastVideo=hash(bundle.pixels);lastAudio=hash(bundle.audio);receivedAudioSamples+=bundle.audio.size()/4;
        lastPixels=std::move(bundle.pixels);lastW=w;lastH=h;received++;progress=Clock::now();if(firstStep==Clock::time_point{})firstStep=progress;else sessionFPS=(received-1)/std::chrono::duration<double>(progress-firstStep).count();
        std::vector<int16_t> pcm(audible.size()/2);for(size_t i=0;i<pcm.size();i++)pcm[i]=int16_t(uint16_t(audible[2*i])|(uint16_t(audible[2*i+1])<<8));emu_frame sound{};sound.audio=pcm.data();sound.audio_frames=static_cast<uint32_t>(pcm.size()/2);
        presentFrame(lastPixels,lastW,lastH,completed,role,&sound,static_cast<unsigned>(bundle.audio.size()/4));if(traceLog)traceLog<<f<<" video "<<lastVideo<<"\n"<<f<<" audio "<<lastAudio<<"\n";
       }continue;}

      throw std::runtime_error("Role cannot send this message");
     }catch(const std::exception &error){if(!host || peer.role=="guest")throw;
      const auto *admissionError=dynamic_cast<const nx_direct::AdmissionError*>(&error);
      int reason=int(admissionError?admissionError->reason:nx_direct::Rejection::Invalid);
      fprintf(stderr,"Peer admission rejected (%d): %s\n",reason,nx_direct::rejectionMessage(reason));
      net->CloseConnection(c,reason,"admission rejected",false);peers.erase(c);directParticipants();break;}
    }
   }
   if(!host && !hello && peers.count(server) && peers[server].connected && now-peers[server].born>std::chrono::milliseconds(standalone()?0:5000)){mustSend(server,1,json(@{@"player_name":directName(config[@"player_name"],@"Player 2"),@"pacing_v1":@YES,@"preferred_period_ns":config[@"display_period_ns"]?:@0,@"key":ns(playKey),@"role":ns(role),@"session":ns(sessionID),@"compatibility":compat,@"stream_version":@8,@"netcode":ns(mode)}));hello=true;}
   // Rebuild saved state in small slices on the sole emulator owner. HTTP
   // workers keep leases alive and GNS callbacks are serviced between slices.
   // Replayed output never enters the player or spectator presentation queues.
   if(replayActive){
    auto deadline=Clock::now()+std::chrono::milliseconds(2);
    do{const auto &entry=journal.runs().at(runIndex);emu_frame ignored{};check(stepPlayers(entry.inputs(),&ignored));++replayed;++runOffset;
     if(runOffset==entry.frames){++runIndex;runOffset=0;}resumeFrame=replayed;
    }while(replayed<journal.frames() && Clock::now()<deadline && !closeRequested());
    progress=Clock::now();
    if(replayed==journal.frames()){check(emu_state_copy(core,state.data(),stateSize));const Bytes shared=canonicalState(state);journal.adoptVerifiedIdentity(saveIdentity,saveDigest(shared));resumeHash=hash(shared);replayActive=false;replayDone=true;
     if(host && saveWriter){saveCheckpoint=state;saveCheckpointFrame=baseFrame;saveWriter->submit(journal);}
     if(!host){Bytes ready(resumeHash.begin(),resumeHash.end());mustSend(server,6,ready);readySent=true;}
    }
   }
   unsigned readyPlayers=0;for(auto &[c,p]:peers)if(p.authenticated && p.role=="guest" && p.ready)++readyPlayers;
   bool canStart=host && readyPlayers==playerCount-1 && replayDone && !running;
   if(managedLobby && host && !running)lobbyReady=canStart;
   if(canStart && (!managedLobby || __atomic_load_n(mappedInput+129,__ATOMIC_ACQUIRE)==1)){SteamNetConnectionRealTimeStatus_t startStats{};int rtt=net->GetConnectionRealTimeStatus(guest,&startStats,0,nullptr)==k_EResultOK?startStats.m_nPing:-1;
    Bytes start(resumeHash.begin(),resumeHash.end());sendPlayers(7,start);running=true;progress=Clock::now();auto offset=hostStartOffset(rtt);hostStartOffsetMS=offset.count()/1000.0;pace=progress+offset;
   }
   if(managedLobby && running && !lobbyStarted.load()) { lobbyReady=false; lobbyStarted=true; }
   if(!running && Clock::now()-preparationStarted>std::chrono::minutes(10))throw std::runtime_error("Saved-game/session preparation timed out");
   if(!watcher && running && useRollback){auto replayStart=Clock::now();rollback.reconcile();networkReplayMaxNS=std::max(networkReplayMaxNS.load(),uint64_t(std::chrono::duration_cast<std::chrono::nanoseconds>(Clock::now()-replayStart).count()));rollbackCount=rollback.rollbackCount;rollbackFrames=rollback.replayedFrames;rollbackDepth=rollback.maximumDepth;confirmedFrame=rollback.confirmed();}
   if(!watcher && running && (!maxFrames || completed<maxFrames)){
    if(!inputsReady()){if(waitingSince==Clock::time_point{})waitingSince=Clock::now();}
    else if(waitingSince!=Clock::time_point{}){networkWaitNS+=std::chrono::duration_cast<std::chrono::nanoseconds>(Clock::now()-waitingSince).count();waitingSince=Clock::time_point{};}
    unsigned frame=nextFrame();if(inputSampleDue(sampled,frame,now,pace) && (!useRollback || inputsReady())){
     // Convert the local pad once. Everything stored, sent or stepped is in wire order.
     const uint64_t held=liveInput.load();
     uint16_t mask=trace.empty()?uint16_t(wireButtons(inputSystem,uint16_t(held&0x3fff))&maxMask):trace.at(baseFrame+frame-1)[localPlayer];
     unsigned target=useRollback?frame:padMode?padSchedule.sampleFrame():schedule.sampleFrame();inputSampleTimes[target]=Clock::now();
     if(padMode){const uint64_t pad=(trace.empty()?held&~uint64_t(0xffff):0)|mask;padSchedule.put(host?0:1,target,pad);Bytes b;append(b,target,4);append(b,pad,8);mustSend(host?guest:server,3,b);}
     else if(!useRollback){schedule.put(host?0:1,target,mask);Bytes b;append(b,target,4);append(b,mask,2);mustSend(host?guest:server,3,b);}else{rollbackOutput={};if(multitap){Bytes b;append(b,localPlayer,1);append(b,target,4);append(b,mask,2);sendPlayers(13,b);++inputPackets;}else{inputTransport.sample(target,mask);sendInputs();}}sampled=frame;sampledMask=mask;}
    if(inputsReady() && sampled==frame && now>=pace){auto stamp=inputSampleTimes.find(frame);if(stamp!=inputSampleTimes.end()){inputQueueMS=std::chrono::duration<double,std::milli>(Clock::now()-stamp->second).count();networkInputMaxNS=std::max(networkInputMaxNS.load(),uint64_t(inputQueueMS.load()*1e6));inputSampleTimes.erase(stamp);}std::array<uint16_t,2> input{};std::array<uint64_t,2> pads{};if(padMode)pads=padSchedule.take();else if(!useRollback)input=schedule.take();emu_frame output{};auto coreStart=Clock::now();auto coreCPUStart=threadCPUTimeNS();if(firstStep==Clock::time_point{})firstStep=coreStart;
     if(useRollback){rollback.advance(sampledMask);output=rollbackOutput;audible=correctedAudio.forward(output.audio,output.audio_frames);output.audio=audible.data();}else if(padMode)check(nxRuntime.stepPads(core,pads[0],pads[1],&output));else check(emu_step(core,input[0],input[1],&output));completed=frame;progress=lastStep=Clock::now();
     auto elapsed=std::chrono::duration_cast<std::chrono::nanoseconds>(lastStep-coreStart).count();auto cpuEnd=threadCPUTimeNS();if(coreCPUStart && cpuEnd>=coreCPUStart){auto cpu=cpuEnd-coreCPUStart;networkCoreCPUmaxNS=std::max(networkCoreCPUmaxNS.load(),cpu);networkCoreOffCPUmaxNS=std::max(networkCoreOffCPUmaxNS.load(),uint64_t(elapsed)>cpu?uint64_t(elapsed)-cpu:0);}
     coreNS+=elapsed;maxCoreNS=std::max(maxCoreNS,uint64_t(elapsed));networkCoreMaxNS=maxCoreNS;networkFrames=frame;
     // Deadlines advance from the previous deadline, not from work completion.
     // After a long stall, avoid an unbounded catch-up burst.
     const auto interval=std::chrono::nanoseconds(networkPeriodNS.load());pace+=interval;
     if(progress-pace>interval*4){pace=progress+interval;++pacingResets;networkPacingResets=pacingResets;}
     if(frame>1)sessionFPS=(frame-1)/std::chrono::duration<double>(lastStep-firstStep).count();
     lastW=output.width;lastH=output.height;lastPixels.resize(lastW*lastH*2);for(unsigned y=0;y<lastH;y++)memcpy(lastPixels.data()+y*lastW*2,output.video+y*output.pitch,lastW*2);lastVideo=hash(lastPixels);
     if(!useRollback && frame%60==0){lastHash=stateHash();localHashes[frame]=lastHash;Bytes b;append(b,frame,4);b.insert(b.end(),lastHash.begin(),lastHash.end());sendPlayers(4,b);compare();if(traceLog)traceLog<<frame<<" state "<<lastHash<<"\n";}
     if(host){for(unsigned i=0;i<output.audio_frames*2;i++)append(pendingAudio,uint16_t(output.audio[i]),2);}
     if(host){std::vector<HSteamNetConnection> watchers;for(auto &[c,p]:peers)if(p.authenticated && p.role=="spectator")watchers.push_back(c);lastAudio=hash(pendingAudio);encoder->submit(lastPixels,pendingAudio,audioHistory,lastW,lastH,frame,watchers);for(unsigned i=SpectatorHistory-1;i>0;--i)audioHistory[i]=std::move(audioHistory[i-1]);audioHistory[0]=std::move(pendingAudio);pendingAudio.clear();if(traceLog)traceLog<<frame<<" video "<<lastVideo<<"\n"<<frame<<" audio "<<lastAudio<<"\n";}
     presentFrame(lastPixels,lastW,lastH,frame,role,&output);
     if(maxFrames && completed>=maxFrames)networkFiniteComplete=true;
    }
   }
   // Continue redundant delivery and ACKs when prediction is exhausted and
   // while draining a finite run. A dropped final input/ACK cannot deadlock it.
   if(useRollback && !multitap && !watcher && running && Clock::now()-lastInputSend>=std::chrono::milliseconds(16))sendInputs();
   if(Clock::now()-telemetryTime>=std::chrono::seconds(1)){
    telemetryTime=Clock::now();if(saveWriter){saveCompletedFrame=saveWriter->completedFrames();auto issue=saveWriter->error();if(!issue.empty()){std::lock_guard<std::mutex> lock(saveStatusMutex);saveError=issue;}}auto peer=host?guest:server;SteamNetConnectionInfo_t info{};SteamNetConnectionRealTimeStatus_t stats{};
    if(peer && net->GetConnectionInfo(peer,&info) && net->GetConnectionRealTimeStatus(peer,&stats,0,nullptr)==k_EResultOK){selectedRoute=(info.m_nFlags&k_nSteamNetworkConnectionInfoFlags_Relayed)?2:1;networkRTT=stats.m_nPing;networkQuality=stats.m_flConnectionQualityLocal;}
   }
   if(Clock::now()-progress>std::chrono::seconds(running && (!watcher || received)?12:600))throw std::runtime_error("No game progress; session stopped");
   std::this_thread::sleep_for(std::chrono::milliseconds(1));
  }}
  finalSave.finish();
  std::string finalSaveError;{std::lock_guard<std::mutex> lock(saveStatusMutex);finalSaveError=saveError;}
  NSDictionary *performance=@{@"connection_players":ns(connectingPlayers),@"installed_turn_expires_at":@(installedTURNExpiresAt.load()),@"lobby_transient_retries":@(lobbyTransientRetries.load()),@"signal_transient_retries":@(signalTransientRetries.load()),@"lobby_reconnecting":@(lobbyRetrying.load() || signalRetrying.load()),@"save_completed_frame":@(saveCompletedFrame.load()),@"save_error":ns(finalSaveError),@"resume_frame":@(resumeFrame.load()),@"resume_total":@(resumeTotal.load()),@"netcode":ns(mode),@"confirmed_frame":@(rollback.confirmed()),@"input_packets":@(inputPackets),@"input_send_drops":@(inputSendDrops),@"input_receipt_frame":@(inputTransport.received()),@"input_acknowledged_frame":@(inputTransport.acknowledged()),@"input_duplicate_masks":@(inputTransport.duplicateInputs),@"rollback_count":@(rollback.rollbackCount),@"replayed_frames":@(rollback.replayedFrames),@"maximum_rollback_depth":@(rollback.maximumDepth),@"route":selectedRoute==2?@"relay":selectedRoute==1?@"direct":@"unknown",@"rtt_ms":@(networkRTT.load()),@"connection_quality":@(networkQuality.load()),@"simulation_fps":@(watcher?0:sessionFPS.load()),@"received_video_fps":@(watcher?sessionFPS.load():0),@"average_core_ms":@(completed?coreNS/1e6/completed:0),@"maximum_core_ms":@(maxCoreNS/1e6),@"host_start_offset_ms":@(hostStartOffsetMS.load()),@"network_wait_ms":@(networkWaitNS/1e6),@"pacing_resets":@(pacingResets),@"encoder":encoder?encoder->metrics():@{}};
  if(!reportPath.empty()){NSDictionary *r=@{@"result":@"PASS",@"performance":performance,@"role":ns(role),@"frames":@(completed),@"received_video_frames":@(received),@"received_audio_samples":@(receivedAudioSamples),@"audio_discontinuities":@(audioGaps),@"recovered_audio_frames":@(recoveredAudio.load()),@"unrecovered_audio_frames":@(unrecoveredAudio.load()),@"audio_sha256":ns(lastAudio),@"state_sha256":ns(lastHash),@"video_sha256":ns(lastVideo)};auto b=json(r);std::ofstream f(reportPath);f.write((char*)b.data(),b.size());
if(!lastPixels.empty())[[bitmap(lastPixels,lastW,lastH) representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:ns(reportPath+".png") atomically:YES];
}
  encoder.reset();signalWorker.reset();lobbyWorker.reset();
  if(launched){try{api(@"stop",@"POST",@{});}catch(...) {}}
  closeRuntime(core);GameNetworkingSockets_Kill();printf("{\"status\":\"Game ended\"}\n");return 0;
 }catch(const std::exception &e){sessionError=e.what();encoder.reset();signalWorker.reset();lobbyWorker.reset();if(launched){try{api(@"stop",@"POST",@{});}catch(...) {}}closeRuntime(core);if(net)GameNetworkingSockets_Kill();std::string shutdownSaveError;{std::lock_guard<std::mutex> lock(saveStatusMutex);shutdownSaveError=saveError;}auto b=json(@{@"error":ns(e.what()),@"frames":@(completed),@"save_completed_frame":@(saveCompletedFrame.load()),@"save_error":ns(shutdownSaveError)});if([config[@"audio_report"] isKindOfClass:NSString.class]){std::ofstream diagnostic(str(config[@"audio_report"])+".session.json");diagnostic.write((char*)b.data(),b.size());}fwrite(b.data(),1,b.size(),stdout);puts("");if(!reportPath.empty()){std::ofstream f(reportPath);f.write((char*)b.data(),b.size());}return 1;}
}}

// Download before normal gameplay admission. The frontend supplies a new local
// destination, never a peer-controlled path. No emulator sees unverified bytes.
static void romProgress(NSString *phase,uint64_t received,uint64_t total){
 if(![config[@"rom_transfer_progress"] isKindOfClass:NSString.class])return;
 static auto last=Clock::time_point{};auto now=Clock::now();
 if(total && received<total && now-last<std::chrono::milliseconds(100))return;last=now;
 NSData *data=[NSJSONSerialization dataWithJSONObject:@{@"phase":phase,@"received":@(received),@"total":@(total)} options:0 error:nil];
 [data writeToFile:config[@"rom_transfer_progress"] options:NSDataWritingAtomic error:nil];
}
[[maybe_unused]] static int receiveROM(NSDictionary * __strong *metadata=nullptr){@autoreleasepool{
 std::unique_ptr<SignalWorker> signalsWorker;std::unique_ptr<LobbyWorker> lobby;
 try {
  validateLobbyOrigin();
  if(![config[@"receive_rom"] isKindOfClass:NSString.class] || ![config[@"expected_rom_sha256"] isKindOfClass:NSString.class])throw std::runtime_error("Missing ROM transfer settings");
  const auto expected=saveDigestFromHex(str(config[@"expected_rom_sha256"]));
  NSURLSessionConfiguration *hc=NSURLSessionConfiguration.ephemeralSessionConfiguration;hc.URLCache=nil;hc.HTTPCookieStorage=nil;hc.URLCredentialStorage=nil;
  http=[NSURLSession sessionWithConfiguration:hc delegate:[NoRedirect new] delegateQueue:nil];
  NSDictionary *admission=api(@"session",@"GET");
  if(![admission[@"room"][@"role"] isEqual:@"guest"])throw std::runtime_error("Only Player 2 may request a ROM; spectators cannot download");
  NSDictionary *compat=admission[@"room"][@"compatibility"];
  if(![compat[@"rom_sha256"] isEqual:config[@"expected_rom_sha256"]])throw std::runtime_error("Room ROM SHA-256 changed");
  // The host needs time to answer the request. This limit ends with approval.
  const auto deadline=Clock::now()+std::chrono::seconds(180);auto heartbeat=Clock::now();
  auto approved=[&](){
   if(![config[@"require_rom_approval"] boolValue])return true;
   NSString *decision=admission[@"room"][@"rom_request"][@"status"];
   if([decision isEqual:@"declined"])throw std::runtime_error("The host declined the ROM request.");
   return [decision isEqual:@"approved"];
  };
  romProgress(@"Waiting for host approval…");
  while(!approved() || ![admission[@"session"] isKindOfClass:NSDictionary.class]){
   romProgress(approved()?@"Host approved. Waiting for the transfer connection…":@"Waiting for host approval…");
   if(closeRequested() || Clock::now()>deadline)throw std::runtime_error("Timed out waiting for the host to approve and send the ROM");
   if(Clock::now()>=heartbeat){api(@"heartbeat",@"POST",@{});heartbeat=Clock::now()+std::chrono::seconds(15);}
   std::this_thread::sleep_for(std::chrono::seconds(1));admission=api(@"session",@"GET");
  }
  NSDictionary *session=admission[@"session"];
  if(![session[@"transport"] isEqual:@"ice"])throw std::runtime_error("ROM transfer requires Automatic network play");
  std::string sessionID=str(session[@"id"]);
  NSDictionary *settings=connectionSettings(admission,false,false);
  SteamNetworkingIdentity identity;identity.Clear();if(!identity.ParseString([admission[@"identity"] UTF8String]))throw std::runtime_error("Invalid player identity");
  SteamDatagramErrMsg error;if(!GameNetworkingSockets_Init(&identity,error))throw std::runtime_error(error);net=SteamNetworkingSockets();
  auto utils=SteamNetworkingUtils();utils->SetGlobalConfigValuePtr(k_ESteamNetworkingConfig_Callback_ConnectionStatusChanged,(void*)&connection);
  utils->SetGlobalConfigValueInt32(k_ESteamNetworkingConfig_IP_AllowWithoutAuth,2);
  utils->SetGlobalConfigValueInt32(k_ESteamNetworkingConfig_P2P_Transport_ICE_Implementation,1);
  NSArray *turn=settings[@"turn_servers"];
  utils->SetGlobalConfigValueInt32(k_ESteamNetworkingConfig_P2P_Transport_ICE_Enable,6);
  utils->SetGlobalConfigValueString(k_ESteamNetworkingConfig_P2P_STUN_ServerList,[[settings[@"stun_servers"] componentsJoinedByString:@","] UTF8String]);
  utils->SetGlobalConfigValueString(k_ESteamNetworkingConfig_P2P_TURN_ServerList,[[turn componentsJoinedByString:@","] UTF8String]);
  if(turn.count){NSMutableArray *users=[NSMutableArray array],*passwords=[NSMutableArray array];for(NSUInteger i=0;i<turn.count;i++){[users addObject:settings[@"turn_username"]];[passwords addObject:settings[@"turn_password"]];}
   utils->SetGlobalConfigValueString(k_ESteamNetworkingConfig_P2P_TURN_UserList,[[users componentsJoinedByString:@","] UTF8String]);utils->SetGlobalConfigValueString(k_ESteamNetworkingConfig_P2P_TURN_PassList,[[passwords componentsJoinedByString:@","] UTF8String]);}
  auto mailbox=std::make_shared<SignalMailbox>();signalsWorker=std::make_unique<SignalWorker>(mailbox,sessionID,[admission[@"signaling_request_ids"] isEqual:@YES]);lobby=std::make_unique<LobbyWorker>(admission);
  SteamNetworkingIdentity remote;remote.Clear();if(!remote.ParseString([admission[@"host_identity"] UTF8String]))throw std::runtime_error("Invalid host identity");
  SteamNetworkingConfigValue_t timeout;
  timeout.SetInt32(k_ESteamNetworkingConfig_TimeoutInitial,transferConnectMS);
  transferEndReason=0;
  server=net->ConnectP2PCustomSignaling(new LobbySignaler(mailbox,str(admission[@"host_identity"])),&remote,0,1,&timeout);if(!server)throw std::runtime_error("Cannot connect to host for ROM transfer");peers[server]={};
  romProgress(@"Connecting to the host…");
  const std::string system=peerSystem(nil,compat[@"profile"]);const uint64_t limit=mediaLimit(system);
  ROMRequests requests;uint64_t transferTotal=0;bool requested=false,offered=false;ROMTransfer transfer(str(config[@"receive_rom"]),limit);
  auto moved=Clock::now();
  while(!transfer.complete()){@autoreleasepool{
   if(closeRequested())throw std::runtime_error("ROM transfer cancelled");
   // Before the connection exists its own setup timeout reports the reason.
   if(Clock::now()-moved>transferStall+std::chrono::seconds(requested?0:5))throw std::runtime_error("ROM transfer stopped: nothing arrived from the host for 30 seconds");
   admission=lobby->read();if(![admission[@"session"] isKindOfClass:NSDictionary.class] || ![admission[@"session"][@"id"] isEqual:ns(sessionID)])throw std::runtime_error("Host ended the session");
   signalsWorker->poll(net,false);net->RunCallbacks();if(failed){
    // Keep peer-supplied debug strings out of the UI.
    const char *phase=requested?"Direct download interrupted":
     transferEndReason==k_ESteamNetConnectionEnd_Misc_P2P_Rendezvous?"Host did not answer the lobby connection request":
     "Direct connection to host failed";
    throw std::runtime_error(std::string(phase)+" ("+std::to_string(transferEndReason)+"). "+
     (requested?"Leave and rejoin the lobby to request a new transfer.":"Keep the host transfer open and retry Download Game."));
   }
   if(peers.count(server) && peers[server].connected && !directFileRoute(server))throw std::runtime_error("File transfers need a direct connection. Relay transfer is disabled; import the game locally or fix direct connectivity.");
   if(!requested && peers.count(server) && peers[server].connected){mustSend(server,20,json(@{@"key":admission[@"play_key"],@"session":ns(sessionID),@"compatibility":compat}));requested=true;moved=Clock::now();}
   SteamNetworkingMessage_t *message=nullptr;
   if(net->ReceiveMessagesOnConnection(server,&message,1)>0){Bytes b((uint8_t*)message->m_pData,(uint8_t*)message->m_pData+message->m_cbSize);message->Release();
    if(!directFileRoute(server))throw std::runtime_error("File transfer route is no longer direct");
    if(b.empty() || b.size()>65536)throw std::runtime_error("Invalid ROM message");unsigned type=b[0];Bytes payload(b.begin()+1,b.end());
    if(type==24){id reason=object(payload)[@"error"];throw std::runtime_error([reason isKindOfClass:NSString.class] && [reason length]<=512?str(reason):"Host refused ROM transfer");}
    if(type==21 && !offered){NSDictionary *offer=object(payload);if(![offer[@"bytes"] isKindOfClass:NSNumber.class])throw std::runtime_error("Invalid ROM byte count");auto count=[offer[@"bytes"] unsignedLongLongValue];
     if(![offer[@"key"] isEqual:admission[@"host_key"]] || ![offer[@"session"] isEqual:ns(sessionID)] || ![offer[@"sha256"] isEqual:config[@"expected_rom_sha256"]] || !count || count>limit)throw std::runtime_error("Invalid ROM offer or SHA-256 mismatch");
     NSMutableDictionary *details=[@{@"system":ns(peerSystem(offer[@"system"],compat[@"profile"])),@"compatibility":compat,@"summary":offer[@"summary"]?:@"",@"artwork":offer[@"artwork"]?:@""} mutableCopy];
     if(NSString *driver=arcadeDriver(offer[@"arcade_driver"],system))details[@"arcade_driver"]=driver;
     if(metadata)*metadata=[details copy];
     transferTotal=count;transfer.begin(transferTotal,expected);offered=true;moved=Clock::now();romProgress(@"Downloading ROM…",0,transferTotal);
    }else if(type==23 && offered){Reader reader{payload};uint64_t offset=reader.get(4);if(offset!=transfer.received())throw std::runtime_error("Unexpected ROM chunk offset");transfer.put(offset,Bytes(payload.begin()+4,payload.end()));moved=Clock::now();romProgress(@"Downloading ROM…",transfer.received(),transferTotal);}
    else throw std::runtime_error("Unexpected ROM transfer message");
    requests.fill(transfer.received(),transferTotal,[&](const Bytes &request){mustSend(server,22,request);});
    continue;
   }
   std::this_thread::sleep_for(std::chrono::milliseconds(1));
  }}
  romProgress(@"Verifying the downloaded ROM…");
  transfer.finish(); // full SHA-256, then a move that never replaces a file
  SteamNetConnectionInfo_t info{};net->GetConnectionInfo(server,&info);
  auto output=json(@{@"result":@"PASS",@"bytes":@(transferTotal),@"sha256":config[@"expected_rom_sha256"],@"route":(info.m_nFlags&k_nSteamNetworkConnectionInfoFlags_Relayed)?@"relay":@"direct"});
  net->CloseConnection(server,0,"ROM received",true);signalsWorker.reset();lobby.reset();GameNetworkingSockets_Kill();net=nullptr;
  fwrite(output.data(),1,output.size(),stdout);puts("");return 0;
 }catch(const std::exception &e){signalsWorker.reset();lobby.reset();if(net){GameNetworkingSockets_Kill();net=nullptr;}sessionError=e.what();auto output=json(@{@"error":ns(e.what())});fwrite(output.data(),1,output.size(),stdout);puts("");return 1;}
}}

// AppKit and controller sampling stay on the main thread. Audio pulls from
// its ring on the device callback, independently of window event tracking.
// The entire core lifetime (including creation and destruction) stays on its
// single emulation thread. GNS owns its socket I/O thread internally.
int main(){@autoreleasepool{
 try{
  struct sigaction termination{};termination.sa_handler=requestTermination;sigemptyset(&termination.sa_mask);
  if(sigaction(SIGTERM,&termination,nullptr) || sigaction(SIGINT,&termination,nullptr))throw std::runtime_error("Cannot install clean shutdown handlers");
  std::string line;std::getline(std::cin,line);if(line.size()>131072)throw std::runtime_error("Invalid launch configuration");config=object(Bytes(line.begin(),line.end()));
  if([config[@"direct_probe"] boolValue]){
   NSURL *destination=config[@"receive_rom"]?[NSURL fileURLWithPath:config[@"receive_rom"]]:nil;
   auto value=directExchange(config,destination,^(uint64_t received,uint64_t total){
    romProgress(@"Downloading directly from the host",received,total);
   });
   auto output=json(value);fwrite(output.data(),1,output.size(),stdout);puts("");return 0;
  }
  if(config[@"receive_rom"])return receiveROM();
  if([config[@"headless"] boolValue])return runSession();
  managedLobby=standalone() && [config[@"managed_lobby"] boolValue];
  if(managedLobby && ![config[@"input_state_path"] isKindOfClass:NSString.class])throw std::runtime_error("Missing lobby controls");
  if(NSString *path=config[@"input_state_path"]){
   const size_t inputBytes=managedLobby?520:516;
   int fd=open(path.fileSystemRepresentation,O_RDONLY|O_NOFOLLOW);struct stat st{};
   if(fd<0 || fstat(fd,&st) || st.st_size!=static_cast<off_t>(inputBytes) || st.st_uid!=getuid()){if(fd>=0)close(fd);throw std::runtime_error("Cannot open saved controller bindings channel");}
   void *p=mmap(nullptr,inputBytes,PROT_READ,MAP_SHARED,fd,0);close(fd);
   if(p==MAP_FAILED)throw std::runtime_error("Cannot read saved controller bindings channel");mappedInput=(const uint32_t*)p;
  }
  [NSApplication sharedApplication];[NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];[NSApp finishLaunching];
  NSWindow *window=[[GameWindow alloc]initWithContentRect:NSMakeRect(0,0,768,672) styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskResizable backing:NSBackingStoreBuffered defer:NO];window.releasedWhenClosed=NO;window.title=@"Network Play — Connecting";
  GameView *view=[[GameView alloc]initWithFrame:window.contentView.bounds];if(view.rendererFailure)throw std::runtime_error(str(view.rendererFailure));view.autoresizingMask=NSViewWidthSizable|NSViewHeightSizable;window.contentView=view;
  ConnectionAnimationView *connectionArt=[[ConnectionAnimationView alloc]initWithFrame:NSZeroRect];connectionArt.translatesAutoresizingMaskIntoConstraints=NO;[view addSubview:connectionArt];
  NSImage *controllerIcon=[NSImage imageWithSystemSymbolName:@"gamecontroller.fill" accessibilityDescription:@"Network player"];
  for(unsigned i=0;i<2;i++){NSImageView *player=[NSImageView imageViewWithImage:controllerIcon];player.contentTintColor=i?[NSColor colorWithRed:0.15 green:0.8 blue:1 alpha:1]:[NSColor colorWithRed:0.72 green:0.35 blue:1 alpha:1];player.frame=NSMakeRect(i?285:0,25,55,50);[connectionArt addSubview:player];}
  NSTextField *brand=[NSTextField labelWithString:@"OpenEmu-NX"];brand.textColor=NSColor.whiteColor;brand.font=[NSFont systemFontOfSize:28 weight:NSFontWeightSemibold];brand.translatesAutoresizingMaskIntoConstraints=NO;[view addSubview:brand];
  NSTextField *connectionLabel=[NSTextField wrappingLabelWithString:@"Connecting to game…"];connectionLabel.alignment=NSTextAlignmentCenter;connectionLabel.textColor=NSColor.secondaryLabelColor;connectionLabel.font=[NSFont systemFontOfSize:16 weight:NSFontWeightMedium];connectionLabel.translatesAutoresizingMaskIntoConstraints=NO;[view addSubview:connectionLabel];
  [NSLayoutConstraint activateConstraints:@[[connectionArt.widthAnchor constraintEqualToConstant:340],[connectionArt.heightAnchor constraintEqualToConstant:100],[connectionArt.centerXAnchor constraintEqualToAnchor:view.centerXAnchor],[connectionArt.centerYAnchor constraintEqualToAnchor:view.centerYAnchor constant:-12],[brand.centerXAnchor constraintEqualToAnchor:view.centerXAnchor],[brand.bottomAnchor constraintEqualToAnchor:connectionArt.topAnchor constant:-12],[connectionLabel.widthAnchor constraintLessThanOrEqualToAnchor:view.widthAnchor multiplier:0.85],[connectionLabel.centerXAnchor constraintEqualToAnchor:view.centerXAnchor],[connectionLabel.topAnchor constraintEqualToAnchor:connectionArt.bottomAnchor constant:12]]];
  WindowDelegate *wd=[WindowDelegate new];window.delegate=wd;[window center];
  auto showGame=[&](){[window makeKeyAndOrderFront:nil];[window makeFirstResponder:view];[NSApp activateIgnoringOtherApps:YES];};
  bool inLobby=managedLobby;
  if(!inLobby)showGame();
  AVAudioEngine *audio=[AVAudioEngine new];AVAudioFormat *format=[[AVAudioFormat alloc]initStandardFormatWithSampleRate:32040 channels:2];
  mach_timebase_info_data_t timebase;mach_timebase_info(&timebase);double hostSecondsPerTick=double(timebase.numer)/timebase.denom/1e9;
  AVAudioSourceNode *source=[[AVAudioSourceNode alloc]initWithFormat:format renderBlock:^OSStatus(BOOL *silence,const AudioTimeStamp *timestamp,AVAudioFrameCount frames,AudioBufferList *buffers){
   auto first=playback.position();auto trimBefore=playback.trims.load();
   playback.pull((float*)buffers->mBuffers[0].mData,(float*)buffers->mBuffers[1].mData,frames);
   auto last=playback.position();
   // A backlog trim is a discontinuity, not accelerated playback.
   if(playback.trims.load()!=trimBefore)first=last;
   double hostTime=((timestamp->mFlags&kAudioTimeStampHostTimeValid)?timestamp->mHostTime:mach_absolute_time())*hostSecondsPerTick;
   videoClock.publish(hostTime,frames/32040.0,first,last);return noErr;
  }];
  [audio attachNode:source];[audio connect:source to:audio.mainMixerNode format:format];NSError *error=nil;BOOL audioStarted=[audio startAndReturnError:&error];
  std::atomic<bool> done{false};int result=1;
  std::thread simulation([&]{result=runSession();done=true;});unsigned displayed=0;uint64_t displayedFrames=0,skippedPictures=0;auto firstPicture=Clock::time_point{},lastPicture=firstPicture;
  uint64_t conversionNS=0,maximumConversionNS=0;auto nextReport=Clock::now(),titleTime=Clock::now();uint64_t titleDraws=0;std::string displayedRole;
  VideoPhase videoPhase;
  auto lastTick=Clock::time_point{};double maximumTickGapMS=0,videoPosition=0,refreshHz=0,audioHostLead=0;uint64_t delayedTicks=0,displayCallbacks=0,repeatedDisplayFrames=0;
  auto diagnostics=[&](){std::string stage,players;{std::lock_guard<std::mutex> lock(connectingMutex);stage=connectingStage;players=connectingPlayers;}std::string saveIssue;{std::lock_guard<std::mutex> lock(saveStatusMutex);saveIssue=saveError;}NSDictionary *d=@{@"lobby_ready":@(lobbyReady.load()),@"connection_stage":ns(stage),@"connection_players":ns(players),@"installed_turn_expires_at":@(installedTURNExpiresAt.load()),@"lobby_transient_retries":@(lobbyTransientRetries.load()),@"signal_transient_retries":@(signalTransientRetries.load()),@"lobby_reconnecting":@(lobbyRetrying.load() || signalRetrying.load()),@"save_completed_frame":@(saveCompletedFrame.load()),@"save_error":ns(saveIssue),@"resume_frame":@(resumeFrame.load()),@"resume_total":@(resumeTotal.load()),@"rollback_player":@(rollbackPlayer.load()),@"rollback_count":@(rollbackCount.load()),@"replayed_frames":@(rollbackFrames.load()),@"maximum_rollback_depth":@(rollbackDepth.load()),@"confirmed_frame":@(confirmedFrame.load()),@"configured_input_delay_ms":@(inputDelayMS.load()),@"latest_input_queue_ms":@(inputQueueMS.load()),@"host_start_offset_ms":@(hostStartOffsetMS.load()),@"network_route":selectedRoute==2?@"relay":selectedRoute==1?@"direct":@"connecting",@"network_rtt_ms":@(networkRTT.load()),@"network_quality":@(networkQuality.load()),@"audio_engine_started":@(audioStarted),@"minimum_playback_rate":@(playback.minimumRatePPM.load()/1e6),@"maximum_playback_rate":@(playback.maximumRatePPM.load()/1e6),@"received_video_frames":@(streamFrames.load()),@"stream_discontinuities":@(streamGaps.load()),@"recovered_audio_frames":@(recoveredAudio.load()),@"unrecovered_audio_frames":@(unrecoveredAudio.load()),@"received_video_fps":@(sessionFPS.load()),@"displayed_frames":@(displayedFrames),@"skipped_queued_pictures":@(skippedPictures),@"displayed_fps":@(displayedFrames>1?(displayedFrames-1)/std::chrono::duration<double>(lastPicture-firstPicture).count():0),@"drawn_frames":@(view.drawnFrames),@"drawn_fps":@(view.drawnFrames>1?(view.drawnFrames-1)/(view.lastDraw-view.firstDraw):0),@"maximum_draw_gap_ms":@(view.maximumDrawGap*1000),@"maximum_playback_draw_gap_ms":@(view.maximumPlaybackDrawGap*1000),@"playback_draw_stalls":@(view.playbackDrawStalls),@"maximum_ui_tick_gap_ms":@(maximumTickGapMS),@"delayed_ui_ticks":@(delayedTicks),@"display_callbacks":@(displayCallbacks),@"repeated_display_frames":@(repeatedDisplayFrames),@"display_synchronized":@YES,@"display_refresh_hz":@(refreshHz),@"audio_block_ms":@(videoClock.blockDuration()*1000),@"audio_host_lead_ms":@(audioHostLead*1000),@"draw_gaps_over_25ms":@(view.playbackMicrostutters),@"discarded_queued_pictures":@(discardedPictures.load()),@"average_conversion_ms":@(displayedFrames?conversionNS/1e6/displayedFrames:0),@"maximum_conversion_ms":@(maximumConversionNS/1e6),@"rendered_sample_frames":@(playback.rendered.load()),@"underruns":@(playback.underruns.load()),@"backlog_trims":@(playback.trims.load()),@"dropped_sample_frames":@(playback.dropped.load()),@"maximum_buffered_sample_frames":@(playback.maximumBuffered.load())};
   if([config[@"audio_report"] isKindOfClass:NSString.class]){NSData *data=[NSJSONSerialization dataWithJSONObject:d options:NSJSONWritingPrettyPrinted error:nil];[data writeToFile:config[@"audio_report"] atomically:YES];}
  };
  auto lifecycle=[&](){
   if(inLobby && !done && !closeRequested()){
    if(lobbyStarted.load()){inLobby=false;showGame();}
    else if(Clock::now()>=nextReport){diagnostics();nextReport=Clock::now()+std::chrono::milliseconds(250);}
   }
   liveInput=controller();
   BOOL waiting=view.videoFrame==nil;connectionArt.hidden=!waiting;brand.hidden=!waiting;connectionLabel.hidden=!waiting;
   if(waiting)connectionArt.needsDisplay=YES;
   if(waiting){std::lock_guard<std::mutex> lock(connectingMutex);NSString *stage=resumeTotal.load()>resumeFrame.load()?[NSString stringWithFormat:@"Restoring multiplayer game… %u / %u frames",resumeFrame.load(),resumeTotal.load()]:ns(connectingStage);connectionLabel.stringValue=[NSString stringWithFormat:@"%@\n\n%@\n\n%@",ns(connectingDetails),ns(connectingPlayers),stage];}

   if(done || closeRequested()){
    [audio stop];[NSApp stop:nil];
    // stop: takes effect after an event. Wake the outer event loop even when
    // this timer fired with no mouse/key event pending.
    [NSApp postEvent:[NSEvent otherEventWithType:NSEventTypeApplicationDefined location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:0 context:nil subtype:0 data1:0 data2:0] atStart:NO];
   }
  };
  auto tick=[&](CADisplayLink *link){@autoreleasepool{
   lifecycle();if(done || closeRequested())return;
   ++displayCallbacks;if(link.duration>0)refreshHz=1.0/link.duration;
   auto tickNow=Clock::now();if(lastTick!=Clock::time_point{}){double gap=std::chrono::duration<double,std::milli>(tickNow-lastTick).count();maximumTickGapMS=std::max(maximumTickGapMS,gap);if(gap>50)++delayedTicks;}lastTick=tickNow;
   Bytes pixels;unsigned w=0,h=0,frame=0;std::string role;
   {std::lock_guard<std::mutex> lock(presentation.mutex);audioHostLead=videoClock.hostLead(link.targetTimestamp);videoPosition=std::max(videoPosition,videoPhase.position(link.targetTimestamp,videoClock.position(link.targetTimestamp,videoPosition),videoClock.advancing()));auto position=videoPosition;double playerPosition=CACurrentMediaTime();
    while(!presentation.pictures.empty() && (rollbackPlayer?presentation.pictures.front().deadline<=playerPosition:(!audioStarted || presentation.pictures.front().sample<=position))){
     if(!pixels.empty())++skippedPictures;auto picture=std::move(presentation.pictures.front());presentation.pictures.pop_front();pixels=std::move(picture.pixels);w=picture.width;h=picture.height;frame=picture.frame;role=picture.role;
    }
   }
   if(pixels.empty() && displayedFrames)++repeatedDisplayFrames;
   if(!pixels.empty()){++displayedFrames;lastPicture=Clock::now();if(firstPicture==Clock::time_point{})firstPicture=lastPicture;displayed=frame;auto conversionStart=Clock::now();NXVideoFrame *picture=[NXVideoFrame frameWithPixels:(const uint16_t*)pixels.data() width:w height:h pitch:w];auto conversionTime=std::chrono::duration_cast<std::chrono::nanoseconds>(Clock::now()-conversionStart).count();conversionNS+=conversionTime;maximumConversionNS=std::max(maximumConversionNS,uint64_t(conversionTime));view.sourceFrame=frame;view.videoFrame=picture;displayedRole=role;}
   auto uiNow=Clock::now();
   if(uiNow-titleTime>=std::chrono::seconds(1)){double fps=(view.drawnFrames-titleDraws)/std::chrono::duration<double>(uiNow-titleTime).count();titleTime=uiNow;titleDraws=view.drawnFrames;window.title=[NSString stringWithFormat:@"Network Play — %@ — Frame %u — %.1f draw fps · %@ %@%@",ns(displayedRole),displayed,fps,selectedRoute==2?@"Relay":selectedRoute==1?@"Direct":@"Connecting",networkRTT>=0?[NSString stringWithFormat:@"%d ms",networkRTT.load()]:@"",displayedRole=="spectator"?@" · Read-only":(mappedInput?@" · Saved controller settings":@" · Arrows / Z X A S / Q W / Return / Tab")];}
   if(uiNow>=nextReport){diagnostics();nextReport=uiNow+std::chrono::milliseconds(view.videoFrame==nil?500:5000);}

   // Draw here as well as on AppKit's normal display pass: tracking modes
   // may defer that pass while the user holds or resizes the window.
   [view displayIfNeeded];
  }};
  // The view's display link follows the actual monitor, including moving
  // between displays. Avoid a free-running timer beating against vsync.
  DisplayDriver *driver=[DisplayDriver new];driver.update=^(CADisplayLink *link){tick(link);};
  CADisplayLink *displayLink=[view displayLinkWithTarget:driver selector:@selector(display:)];
  [displayLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
  // Display links pause for hidden views. Keep input/shutdown responsive then.
  NSTimer *lifecycleTimer=[NSTimer timerWithTimeInterval:0.008 repeats:YES block:^(NSTimer *){lifecycle();}];
  [NSRunLoop.mainRunLoop addTimer:lifecycleTimer forMode:NSRunLoopCommonModes];
  [NSApp run];
  [displayLink invalidate];driver.update=nil;[lifecycleTimer invalidate];closing=true;
  simulation.join();[audio stop];
  diagnostics();
  [window orderOut:nil];return result;
 }catch(const std::exception &e){auto b=json(@{@"error":ns(e.what())});fwrite(b.data(),1,b.size(),stdout);puts("");return 1;}
}}
