// Copyright (c) 2026 Chris Silvertooth. SPDX-License-Identifier: BSD-3-Clause
#include "input_transport.h"
#include "multiplayer_save.h"
#include "rollback.h"
#include "lockstep.h"
#include "input_timing.h"
#include "wire.h"
#include <iostream>
#include <functional>
static void require(bool b){if(!b)throw std::runtime_error("test failed");}
static void rejects(std::function<void()> fn){bool threw=false;try{fn();}catch(const std::exception&){threw=true;}require(threw);}
static void wideReplay() {
    using namespace emu;
    SaveJournal legacy;
    legacy.identity.profile="legacy";
    legacy.append(1,0xfff,0);
    rejects([&]{legacy.append(2,0x1000,0);});
    auto original=legacy.encode();
    require(original.size()==24+128+legacy.identity.profile.size()+8+32);
    require(SaveJournal::decode(original,legacy.identity).encode()==original);
    require(SaveJournal::decode(original,legacy.identity,SaveLoadPolicy::ExactRuntime,0x3fff).encode()==original);

    InputTransport sender(0x3fff), receiver(0x3fff);
    SaveJournal journal(0x3fff);
    journal.identity.profile="wide-test";
    std::vector<uint16_t> remote;
    Rollback game(0, []{return Bytes{0};}, [](const Bytes &){},
        [&](unsigned, uint16_t local, uint16_t peer, bool){
            require(local==0x3000);
            remote.push_back(peer);
        }, [](unsigned,const Bytes &){},
        [&](unsigned f,uint16_t a,uint16_t b){journal.append(f,a,b);}, 0x3fff);
    auto deliver=[&]{
        for(auto input:receiver.receive(sender.packet(),game.next()))
            game.putRemote(input.first,input.second);
        game.reconcile();
    };
    sender.sample(1,0x1000);
    deliver();
    game.advance(0x3000);
    game.advance(0x3000);
    sender.sample(2,0x2000);
    deliver();
    require(remote==std::vector<uint16_t>{0x1000,0x1000,0x2000});
    auto bytes=journal.encode();
    rejects([&]{SaveJournal::decode(bytes,journal.identity);});
    auto loaded=SaveJournal::decode(bytes,journal.identity,SaveLoadPolicy::ExactRuntime,0x3fff);
    require(loaded.frames()==2);
    loaded.replay([](unsigned frame,uint16_t local,uint16_t peer){
        require(local==0x3000 && peer==(frame==1?0x1000:0x2000));
    },[](unsigned,unsigned){return true;});
}

static void padSchedule() {
    using namespace emu;
    rejects([]{PadLockstep bad(0);});
    rejects([]{PadLockstep bad(13);});
    constexpr uint64_t pad=0x8001'7fff'0fff'3fffULL;
    for(unsigned delay=1;delay<=12;++delay){
        PadLockstep q(delay);
        auto frame=q.sampleFrame();
        require(frame==delay+1);
        for(unsigned bit:{14,15,28,29,30,31})
            rejects([&]{q.put(0,frame,uint64_t(1)<<bit);});
        rejects([&]{q.put(0,q.next()+PadLockstep::Window+1,0);});
        q.put(0,frame+1,0);
        q.put(0,frame,pad);
        for(unsigned i=0;i<delay;++i)require(q.take()==std::array<uint64_t,2>{0,0});
        require(!q.ready());
        q.put(1,frame+1,pad);
        rejects([&]{q.take();});
        q.put(1,frame,0);
        require(q.take()==std::array<uint64_t,2>{pad,0});
        q.put(0,frame,pad);
        rejects([&]{q.put(0,frame,0);});
        require(q.take()==std::array<uint64_t,2>{0,pad});
        while(q.next()<=frame+PadLockstep::History){
            q.put(0,q.next(),0);
            q.put(1,q.next(),0);
            q.take();
        }
        rejects([&]{q.put(0,frame,pad);});
    }
}

int main() {
 using namespace emu;
 try {
    wideReplay();
    padSchedule();
    Lockstep wide(1,0x3fff);
    wide.take();
    rejects([&]{wide.put(0,2,0x4000);});
    wide.put(0,2,0x1000);
    wide.put(1,2,0x2000);
    require(wide.take()==std::array<uint16_t,2>{0x1000,0x2000});
    using namespace std::chrono;
    auto deadline=steady_clock::time_point{}+milliseconds(100);
    require(!inputSampleDue(0,1,deadline-microseconds(1),deadline));
    require(inputSampleDue(0,1,deadline,deadline));
    require(!inputSampleDue(1,1,deadline+milliseconds(20),deadline));
    require(hostStartOffset(94)==milliseconds(47));
    require(hostStartOffset(-1)==microseconds(0));
    require(hostStartOffset(2001)==microseconds(0));
    // Reordered release/press delivery and duplicate packets must preserve
    // a one-frame steering tap at every supported delay, on both peers.
    for(unsigned delay=1;delay<=12;++delay){
      Lockstep tap(delay);
      tap.put(0,delay+2,0);tap.put(0,delay+1,4);tap.put(0,delay+1,4);
      for(unsigned f=1;f<=delay+2;++f){
        if(f>delay)tap.put(1,f,0);
        require(tap.take()==std::array<uint16_t,2>{uint16_t(f==delay+1?4:0),0});
      }
    }
    rejects([]{Lockstep bad(0);});Lockstep q(3);
    for(int i=1;i<=3;++i){require(q.next()==unsigned(i));require(q.take()==std::array<uint16_t,2>{0,0});}
    require(!q.ready());rejects([&]{q.take();});require(q.next()==4);
    q.put(1,5,32);q.put(0,4,16);require(!q.ready());q.put(1,4,8);q.put(1,4,8);
    rejects([&]{q.put(1,4,9);});require(q.take()==std::array<uint16_t,2>{16,8});
    q.put(0,5,64);require(q.take()==std::array<uint16_t,2>{64,32});
    rejects([&]{q.put(0,127,0);});rejects([&]{q.put(2,6,0);});rejects([&]{q.put(0,6,4096);});
    for(unsigned f=6;f<=250;++f){q.put(1,f,uint16_t(f));q.put(0,f,0);q.take();}
    rejects([&]{q.put(0,4,16);});
    auto b=packet(Kind::Ready,42);Reader r{b};require(header(r,42)==Kind::Ready);r.end();
    for(size_t n=0;n<b.size();++n){Bytes cut(b.begin(),b.begin()+n);rejects([&]{Reader c{cut};header(c,42);});}
    rejects([&]{Reader c{b};header(c,43);});b.push_back(0);rejects([&]{Reader c{b};header(c,42);c.end();});
    b[4]=2;rejects([&]{Reader c{b};header(c,42);});
    std::cout<<"PASS wide rollback and journal replay, pad timing, scheduler stall/reorder/duplicate/bounds/history and wire validation\n";
 }catch(const std::exception &e){std::cerr<<e.what()<<"\n";return 1;}
}
