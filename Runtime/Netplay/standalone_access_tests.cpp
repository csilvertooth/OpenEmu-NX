// Copyright (c) 2026 Chris Silvertooth. SPDX-License-Identifier: BSD-3-Clause
#include "standalone_access.h"
#include <cassert>
#include <iostream>
int main(){
 using namespace nx_direct;
 assert(normalize("012-345")=="012345");assert(normalize(" 012345\n")=="012345");
 assert(normalize("000000")=="000000");assert(normalize("12345").empty());assert(normalize("1234567").empty());
 assert(normalize("123x45").empty());assert(normalize("１２３４５６").empty());
 assert(normalize("ABCDEF0123456789ABCDEF0123456789")=="abcdef0123456789abcdef0123456789");
 for(int reason=2101;reason<=2109;++reason)assert(rejectionMessage(reason));
 assert(!rejectionMessage(0));assert(!rejectionMessage(9999));
 assert(std::string(rejectionMessage(int(Rejection::ROM))).find("SHA-256")!=std::string::npos);
 assert(std::string(rejectionMessage(int(Rejection::Code))).find("SHA-256")==std::string::npos);
 AdmissionError error(Rejection::Core);assert(error.reason==Rejection::Core);
 assert(std::string(error.what()).find("core")!=std::string::npos);
 GuessLimiter g;for(int i=0;i<10;++i){assert(g.allowed("a",100));g.failed("a",100);}
 assert(!g.allowed("a",159));assert(g.allowed("b",159));assert(g.allowed("a",160));
 for(int i=0;i<20;++i)g.failed("ip"+std::to_string(i),160);
 assert(!g.allowed("new",160));assert(g.allowed("new",220));
 for(int i=0;i<1000;++i)g.failed("flood"+std::to_string(i),220);
 assert(!g.allowed("new",220));assert(g.allowed("new",280));
 std::cout<<"PASS: numeric code normalization, leading zeros, legacy keys, source/global limits and expiry\n";
}
