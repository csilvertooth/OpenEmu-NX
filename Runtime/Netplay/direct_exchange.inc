// Copyright (c) 2026 Chris Silvertooth. SPDX-License-Identifier: BSD-3-Clause
// Pre-game direct discovery/download. No lobby, TURN, core, input or audio work.
static NSDictionary *directExchange(NSDictionary *settings,NSURL *destination,void (^progress)(uint64_t,uint64_t)) {
 auto code=nx_direct::normalize(str(settings[@"connection_key"]));
 if(code.size()!=6)throw std::runtime_error("Enter the host's six-digit game code.");
 unsigned port=[settings[@"direct_port"] unsignedIntValue];SteamNetworkingIPAddr address;address.Clear();
 if(port<1024 || port>65535 || !parseDirectAddress(address,str(settings[@"direct_address"]),port))throw std::runtime_error("Enter a valid host address and UDP port.");
 auto derive=[&](const char *purpose){std::string s=code+purpose;return ns(hash(Bytes(s.begin(),s.end())));};
 NSString *session=derive("session"),*playerKey=derive("guest"),*hostKey=derive("host");
 SteamDatagramErrMsg error;if(!GameNetworkingSockets_Init(nullptr,error))throw std::runtime_error(error);
 struct Cleanup {~Cleanup(){GameNetworkingSockets_Kill();}} cleanup;
 auto sockets=SteamNetworkingSockets();auto utils=SteamNetworkingUtils();
 utils->SetGlobalConfigValuePtr(k_ESteamNetworkingConfig_Callback_ConnectionStatusChanged,nullptr);
 utils->SetGlobalConfigValueInt32(k_ESteamNetworkingConfig_IP_AllowWithoutAuth,2);
 SteamNetworkingConfigValue_t options[2];options[0].SetInt32(k_ESteamNetworkingConfig_TimeoutInitial,15000);options[1].SetInt32(k_ESteamNetworkingConfig_TimeoutConnected,15000);
 auto connection=sockets->ConnectByIPAddress(address,2,options);if(!connection)throw std::runtime_error("Could not contact the direct host.");
 auto send=[&](unsigned type,const Bytes &payload){Bytes packet{uint8_t(type)};packet.insert(packet.end(),payload.begin(),payload.end());if(sockets->SendMessageToConnection(connection,packet.data(),uint32_t(packet.size()),k_nSteamNetworkingSend_ReliableNoNagle,nullptr)!=k_EResultOK)throw std::runtime_error("Could not send the direct request.");};
 bool requested=false,offered=false;NSDictionary *manifest=nil;SaveTransfer transfer;ROMRequests requests;size_t total=0;
 auto deadline=Clock::now()+std::chrono::seconds(destination?180:20);
 while(Clock::now()<deadline){@autoreleasepool{
  if(terminationRequested)throw std::runtime_error("Direct transfer cancelled.");
  sockets->RunCallbacks();SteamNetConnectionInfo_t info{};if(!sockets->GetConnectionInfo(connection,&info))throw std::runtime_error("Direct host disconnected.");
  if(info.m_eState==k_ESteamNetworkingConnectionState_ClosedByPeer || info.m_eState==k_ESteamNetworkingConnectionState_ProblemDetectedLocally){auto reason=nx_direct::rejectionMessage(info.m_eEndReason);throw std::runtime_error(reason?reason:"Could not connect to the direct host. Check the address, port and that hosting is still running.");}
  if(info.m_eState!=k_ESteamNetworkingConnectionState_Connected){std::this_thread::sleep_for(std::chrono::milliseconds(2));continue;}
  if(info.m_nFlags&k_nSteamNetworkConnectionInfoFlags_Relayed)throw std::runtime_error("Discovery and files must connect directly. No relay is used.");
  if(!requested){send(30,json(@{@"key":playerKey,@"session":session,@"stream_version":@8}));requested=true;}
  SteamNetworkingMessage_t *message=nullptr;
  if(sockets->ReceiveMessagesOnConnection(connection,&message,1)>0){
   Bytes packet((uint8_t*)message->m_pData,(uint8_t*)message->m_pData+message->m_cbSize);message->Release();
   if(packet.empty() || packet.size()>65536)throw std::runtime_error("Invalid direct host response.");unsigned type=packet[0];Bytes payload(packet.begin()+1,packet.end());
   if(type==24)throw std::runtime_error("The host has not enabled game downloads, or the game has already started.");
   if(type==31 && !manifest){
    NSDictionary *value=object(payload);NSDictionary *compat=value[@"compatibility"];
    if(![value[@"key"] isEqual:hostKey] || ![value[@"session"] isEqual:session] || ![compat isKindOfClass:NSDictionary.class] || ![compat[@"rom_sha256"] isKindOfClass:NSString.class] || [compat[@"rom_sha256"] length]!=64 || ![value[@"game"] isKindOfClass:NSString.class] || [value[@"game"] length]>200 || ![value[@"system"] isKindOfClass:NSString.class] || [value[@"system"] length]>80 || ![value[@"bytes"] isKindOfClass:NSNumber.class])throw std::runtime_error("Invalid host game information.");
    total=[value[@"bytes"] unsignedLongLongValue];if(!total || total>32*1024*1024)throw std::runtime_error("Host game exceeds the supported ROM size.");
    (void)saveDigestFromHex(str(compat[@"rom_sha256"]));manifest=[value copy];
    if(!destination){sockets->CloseConnection(connection,0,"game discovered",true);return manifest;}
    if(![settings[@"expected_rom_sha256"] isEqual:compat[@"rom_sha256"]])throw std::runtime_error("The host changed games. Resolve the host again before downloading.");
    if(![value[@"allow_downloads"] isEqual:@YES])throw std::runtime_error("The host has not enabled game downloads.");
    send(20,json(@{@"key":playerKey,@"session":session,@"compatibility":compat}));
   }else if(type==21 && manifest && !offered){
    NSDictionary *offer=object(payload);
    if(![offer[@"key"] isEqual:hostKey] || ![offer[@"session"] isEqual:session] || ![offer[@"sha256"] isEqual:settings[@"expected_rom_sha256"]] || ![offer[@"bytes"] isKindOfClass:NSNumber.class] || [offer[@"bytes"] unsignedLongLongValue]!=total)throw std::runtime_error("Invalid ROM offer or SHA-256 mismatch.");
    transfer.begin(total,saveDigestFromHex(str(settings[@"expected_rom_sha256"])));offered=true;if(progress)progress(0,total);
    NSMutableDictionary *details=[manifest mutableCopy];
    for(NSString *field in @[@"artwork",@"summary"])if([offer[field] isKindOfClass:NSString.class])details[field]=offer[field];
    manifest=[details copy];
   }else if(type==23 && offered){
    Reader reader{payload};size_t offset=reader.get(4);if(offset!=transfer.received())throw std::runtime_error("Unexpected ROM chunk offset.");transfer.put(offset,Bytes(payload.begin()+4,payload.end()));if(progress)progress(transfer.received(),total);
    if(transfer.complete()){
     const auto &bytes=transfer.finish();NSError *writeError=nil;
     if(![[NSData dataWithBytes:bytes.data() length:bytes.size()] writeToURL:destination options:NSDataWritingWithoutOverwriting error:&writeError])throw std::runtime_error("Could not save the verified download without overwriting a file.");
     sockets->CloseConnection(connection,0,"ROM received",true);return manifest;
    }
   }else throw std::runtime_error("Unexpected direct host response.");
   if(offered)requests.fill(transfer.received(),total,[&](const Bytes &request){send(22,request);});
   continue;
  }
  std::this_thread::sleep_for(std::chrono::milliseconds(1));
 }}
 throw std::runtime_error("Direct host request timed out. Check the host address and that hosting is still running.");
}
