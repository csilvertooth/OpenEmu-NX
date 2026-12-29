// Copyright (c) 2026 Chris Silvertooth. SPDX-License-Identifier: BSD-3-Clause
// Shared Mac/tvOS library transport. TLS protects pairing codes, ROMs and saves.
import Foundation
import Network
import Security
import CryptoKit

// Authenticated lobby snapshots can arrive from both polling and room events.
// A repeated snapshot must never restart a game the player closed.
struct NXGuestLaunch {
    private(set) var sessionID: String?
    private var attempted = Set<String>()
    var pending: String? { sessionID.flatMap { attempted.contains($0) ? nil : $0 } }

    // Older lobby servers include only the room in heartbeat responses.
    static func needsSessionLookup(_ snapshot: [String:Any]) -> Bool {
        guard let room = snapshot["room"] as? [String:Any],
              room["role"] as? String == "guest", room["state"] as? String == "playing" else { return false }
        let session = snapshot["session"] as? [String:Any]
        return (session?["id"] as? String ?? "").isEmpty
    }

    mutating func update(_ snapshot: [String:Any]) {
        guard let room = snapshot["room"] as? [String:Any],
              room["role"] as? String == "guest", room["state"] as? String == "playing",
              let session = snapshot["session"] as? [String:Any],
              (session["purpose"] as? String ?? "game") == "game",
              let id = session["id"] as? String, !id.isEmpty else {
            sessionID = nil
            return
        }
        sessionID = id
    }

    mutating func claim(_ id: String) -> Bool {
        guard id == pending else { return false }
        return attempted.insert(id).inserted
    }
}

struct NXTVFirmwareTarget: Hashable {
    let core: String
    let name: String
    let size: Int
    let md5: String

    static func catalog(_ rows: [[String:Any]]) -> [Self] {
        var targets = [Self]()
        for row in rows {
            guard let core = row["id"] as? String, let files = row["files"] as? [[String:Any]] else { continue }
            for file in files {
                guard let name = file["name"] as? String, let size = file["size"] as? Int,
                      let md5 = file["md5"] as? String else { continue }
                targets.append(Self(core: core, name: name, size: size, md5: md5))
            }
        }
        return targets
    }

    static func match(_ data: Data, in targets: [Self], selectedCore: String?) -> Self? {
        let digest = Insecure.MD5.hash(data: data).map { String(format:"%02x",$0) }.joined()
        let matches = targets.filter { $0.size == data.count && $0.md5 == digest }
        if matches.count == 1 { return matches.first }
        // Never guess if a future catalog shares a BIOS across cores.
        let selected = matches.filter { $0.core == selectedCore }
        return selected.count == 1 ? selected.first : nil
    }
}

// Legacy inventories only carried a display label. Prefer the stable core ID.
enum NXTVConsole {
    static func identifier(_ name:String) -> String? {
        switch name.trimmingCharacters(in:.whitespacesAndNewlines).lowercased() {
        case "snes", "super nintendo", "super nintendo (snes)", "super nintendo entertainment system", "openemu.system.snes": return "openemu.system.snes"
        case "nes", "nintendo", "nintendo (nes)", "nintendo entertainment system", "nintendo entertainment system (nes)", "openemu.system.nes": return "openemu.system.nes"
        default: return nil
        }
    }
    static func name(_ label:String, id:String? = nil) -> String {
        switch id ?? identifier(label) {
        case "openemu.system.snes": return "Super Nintendo (SNES)"
        case "openemu.system.nes": return "Nintendo (NES)"
        default: return label
        }
    }
    static func normalized(_ entry:[String:Any]) -> [String:Any] {
        guard let label=entry["system"] as? String else{return entry}
        var result=entry
        result["system"]=name(label,id:entry["systemIdentifier"] as? String)
        return result
    }
}

enum NXDeviceLink {
    static let service = "_nx-library._tcp"
    static let chunk = 64 * 1024
    // One type byte and a big-endian offset, within the existing frame limit.
    static let binaryChunk = 256 * 1024 - 5
    // Six letters, excluding glyphs easily confused with 0 or 1 on a TV.
    static let pairingAlphabet=Array("ABCDEFGHJKMNPQRSTUVWXYZ")
    static func newPairingCode()->String {
        (0..<6).map{_ in String(pairingAlphabet.randomElement()!)}.joined()
    }
    static func groupedCode(_ input:String,count:Int,group:Int,numeric:Bool=false,lettersOnly:Bool=false)->String {
        let raw=String(input.unicodeScalars.filter { scalar in
            let n=scalar.value
            return (48...57).contains(n) && !lettersOnly || !numeric && ((65...90).contains(n) || (97...122).contains(n))
        }).uppercased().prefix(count)
        return raw.count>group ? String(raw.prefix(group))+"-"+String(raw.dropFirst(group)):String(raw)
    }
    static func pairingCode(_ input:String)->String {groupedCode(input,count:6,group:3,lettersOnly:true)}
    static func inviteCode(_ input:String)->String {groupedCode(input,count:8,group:4)}
    static func directCode(_ input:String)->String {groupedCode(input,count:6,group:3,numeric:true)}
    static func ipInput(_ input:String)->String {String(input.filter{$0.isASCII && ($0.isNumber || $0 == ".")}.prefix(15))}
    static func dnsInput(_ input:String)->String {String(input.lowercased().filter{$0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-")}.prefix(253))}
    static func portInput(_ input:String)->String {String(input.filter{$0.isASCII && $0.isNumber}.prefix(5))}
    // Commit-time normalization only. Never delete invalid characters or truncate
    // an address while a remote keyboard is composing; validation reports them.
    static func completedAddress(_ input:String,dns:Bool)->String {
        let value=input.trimmingCharacters(in:.whitespacesAndNewlines)
        return dns ? value.lowercased():value
    }
    static func validAddress(_ input:String,dns:Bool)->Bool {
        let parts=input.split(separator:".",omittingEmptySubsequences:false)
        if dns {
            return !input.isEmpty && input==dnsInput(input) && parts.allSatisfy{part in
                !part.isEmpty && part.count<=63 && part.first != "-" && part.last != "-"
            }
        }
        return parts.count==4 && input==ipInput(input) && parts.allSatisfy{part in
            !part.isEmpty && part.count<=3 && Int(part).map{(0...255).contains($0)} == true
        }
    }
    static func error(_ message:String)->NSError { NSError(domain:"NXDeviceLink",code:1,userInfo:[NSLocalizedDescriptionKey:message]) }
    static let gameErrorCodeKey="NXGameErrorCode"
    static let remoteReplyKey="NXRemoteReply"
    /// Rebuild a peer's refusal. Returns nil when the reply carries no error text.
    static func replyError(_ reply:[String:Any])->NSError? {
        guard let message=reply["error"] as? String else{return nil}
        if reply["error_kind"] as? String=="authentication"{return authenticationError()}
        var info:[String:Any]=[NSLocalizedDescriptionKey:message,remoteReplyKey:true]
        // Older peers send text only.
        if let code=reply["game_error"] as? String{info[gameErrorCodeKey]=code}
        return NSError(domain:"NXDeviceLink",code:1,userInfo:info)
    }
    /// Mark a local failure to read the game being sent, keeping the original error.
    static func sourceReadError(_ error:Error)->NSError {
        let source=error as NSError
        var info=source.userInfo
        info[gameErrorCodeKey]="sourceRead"
        return NSError(domain:source.domain,code:source.code,userInfo:info)
    }
    static func connectionPermissionError(_ reason:NWPath.UnsatisfiedReason)->NSError? {
        guard reason == .localNetworkDenied else{return nil}
        return NSError(domain:"NXLocalNetwork",code:1,userInfo:[NSLocalizedDescriptionKey:"Local Network access is blocked. Open Local Network Settings, allow OpenEmu-NX, then return here. Your pairing is unchanged."])
    }
    static func networkPermissionDenied(_ error:Error)->Bool {
        if (error as NSError).domain=="NXLocalNetwork"{return true}
        if (error as NSError).domain=="NXLocalNetworkDenied"{return true}
        if case let NWError.dns(code)=error{return code == -65570}
        return false
    }
    static func isAuthenticationFailure(_ error:Error)->Bool {
        if (error as NSError).domain=="NXPairingAuthentication"{return true}
        if case NWError.tls = error{return true}
        return false
    }
    static func authenticationError()->NSError {
        NSError(domain:"NXPairingAuthentication",code:1,userInfo:[NSLocalizedDescriptionKey:"The TV could not verify this pairing or code. Saved pairing data was kept. Check the current code on the TV; pair again only if it was explicitly unpaired."])
    }
    static func hash(_ data:Data)->String { SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined() }
    static func random(_ count:Int)->Data {
        var bytes=[UInt8](repeating:0,count:count)
        precondition(SecRandomCopyBytes(kSecRandomDefault,count,&bytes)==errSecSuccess)
        return Data(bytes)
    }
    static func parameters(keys:[String:Data])->NWParameters {
        let tls=NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions,.TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(tls.securityProtocolOptions,.TLSv12)
        sec_protocol_options_append_tls_ciphersuite(tls.securityProtocolOptions,tls_ciphersuite_t(rawValue:UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
        for (identity,key) in keys {
            let secret=key.withUnsafeBytes{DispatchData(bytes:$0)}
            let name=Data(identity.utf8).withUnsafeBytes{DispatchData(bytes:$0)}
            sec_protocol_options_add_pre_shared_key(tls.securityProtocolOptions,secret as __DispatchData,name as __DispatchData)
        }
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        return NWParameters(tls: tls, tcp: tcp)
    }
    static func credential(_ account:String)->Data? {try? loadCredential(account)}
    static func loadCredential(_ account:String)throws->Data? {
        var result:CFTypeRef?
        let query:[String:Any]=[kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"OpenEmu-NX Device Link",kSecAttrAccount as String:account,kSecReturnData as String:true]
        let status=SecItemCopyMatching(query as CFDictionary,&result)
        if status==errSecItemNotFound{return nil}
        guard status==errSecSuccess else{throw error("Could not access the saved pairing in Keychain. Unlock this device and try again.")}
        return result as? Data
    }
    static func store(_ data:Data?,account:String) throws {
        let query:[String:Any]=[kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"OpenEmu-NX Device Link",kSecAttrAccount as String:account]
        if let data {
            let status=SecItemUpdate(query as CFDictionary,[kSecValueData as String:data] as CFDictionary)
            if status==errSecItemNotFound {
                var add=query;add[kSecValueData as String]=data;add[kSecAttrAccessible as String]=kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                guard SecItemAdd(add as CFDictionary,nil)==errSecSuccess else{throw error("Could not save device pairing in Keychain.")}
            } else if status != errSecSuccess {throw error("Could not update device pairing.")}
        } else {let status=SecItemDelete(query as CFDictionary);guard status==errSecSuccess || status==errSecItemNotFound else{throw error("Could not remove the saved device pairing from Keychain.")}}
    }
}

/// Avoid rebuilding SwiftUI/AppKit progress UI for every 64 KiB packet.
struct NXTransferProgress {
    private var lastTime = -Double.infinity
    private var lastPercent = -1
    mutating func shouldPublish(completed:Int,total:Int,now:Double=ProcessInfo.processInfo.systemUptime)->Bool {
        let percent=Int(100*Double(completed)/Double(max(1,total)))
        guard percent != lastPercent,(lastPercent<0 || completed>=total || now-lastTime>=0.1) else{return false}
        lastPercent=percent;lastTime=now;return true
    }
}

#if os(macOS)
/// Per-manager session. Discovery and diagnostics never need a pairing secret.
/// Only a user action can retry a cancelled or failed Keychain operation.
final class NXPairingSession {
    private var keys = [String: Data]()
    private(set) var blocked = false
    private let read: (String) throws -> Data?
    private let write: (Data?, String) throws -> Void

    init(read: @escaping (String) throws -> Data? = NXDeviceLink.loadCredential,
         write: @escaping (Data?, String) throws -> Void = { try NXDeviceLink.store($0, account: $1) }) {
        self.read = read
        self.write = write
    }

    func retry() { blocked = false }

    func key(_ account: String) throws -> Data? {
        guard !blocked else { throw accessError }
        if let key = keys[account] { return key }
        do {
            guard let key = try read(account), key.count == 32 else { return nil }
            keys[account] = key
            return key
        } catch {
            blocked = true
            throw accessError
        }
    }

    func store(_ data: Data?, account: String) throws {
        guard !blocked else { throw accessError }
        do {
            try write(data, account)
            keys[account] = data
        } catch {
            blocked = true
            throw accessError
        }
    }

    private var accessError: NSError {
        NXDeviceLink.error("Keychain access stopped. Unlock your login keychain and choose Connect to retry.")
    }
}
#endif

/// Pairing is keyed by authenticated device identity, never its mutable Bonjour name.
/// Closures make upgrade, interrupted-commit and deletion behavior testable without real credentials.
enum NXPairing {
    static func canonical(_ id:String)->String? {UUID(uuidString:id).map{"tv:"+$0.uuidString.lowercased()}}
    static func pending(_ id:String)->String? {canonical(id).map{$0+".pending"}}
    static func legacyMatches(_ service:String,id:String)->Bool {
        guard let uuid=UUID(uuidString:id) else{return false}
        let tail=service.components(separatedBy:" · ").last ?? ""
        return tail.uppercased().hasPrefix(String(uuid.uuidString.suffix(8))) && (tail.count==8 || tail.dropFirst(8).hasPrefix(" ("))
    }
    static func accounts(id:String?,service:String,aliases:[String]=[])->[String] {
        var values=[String]()
        if let id,let main=canonical(id),let candidate=pending(id){values += [main,candidate]}
        for value in [service]+aliases where !value.isEmpty && !values.contains(value){values.append(value)}
        return values
    }
    static func candidates(id:String?,service:String,aliases:[String]=[],read:(String)throws->Data?)throws->[(account:String,key:Data)] {
        var result=[(account:String,key:Data)]()
        for account in accounts(id:id,service:service,aliases:aliases){
            if let key=try read(account),key.count==32,!result.contains(where:{$0.key==key}){result.append((account,key))}
        }
        return result
    }
    static func stage(_ key:Data,id:String,write:(Data?,String)throws->Void)throws {
        guard key.count==32,let account=pending(id) else{throw NXDeviceLink.error("Invalid pairing identity or key.")}
        try write(key,account)
    }
    static func commit(_ key:Data,id:String,write:(Data?,String)throws->Void)throws {
        guard key.count==32,let account=canonical(id),let temporary=pending(id) else{throw NXDeviceLink.error("Invalid pairing identity or key.")}
        try write(key,account);try write(nil,temporary)
    }
    static func identity(defaults:UserDefaults,read:()->Data?,write:(Data)throws->Void)->String {
        if let data=read(),let text=String(data:data,encoding:.utf8),let id=UUID(uuidString:text){defaults.set(id.uuidString,forKey:"libraryDeviceID");return id.uuidString}
        let id=(defaults.string(forKey:"libraryDeviceID").flatMap(UUID.init(uuidString:)) ?? UUID()).uuidString
        defaults.set(id,forKey:"libraryDeviceID");try? write(Data(id.utf8));return id
    }
    static let registryAccount="pairedTVRegistry-v1"
    static func registry(_ preferred:[[String:String]],saved:Data?)->[[String:String]] {
        let fallback=saved.flatMap{try? JSONDecoder().decode([[String:String]].self,from:$0)} ?? []
        var result=[[String:String]](),seen=Set<String>()
        for item in preferred+fallback {
            guard let id=item["id"],UUID(uuidString:id) != nil,let service=item["service"],!service.isEmpty,service.count<=255,seen.insert(id.lowercased()).inserted else{continue}
            result.append(item)
            if result.count>=100{break}
        }
        return result
    }
    static func proof(key:Data,id:String)->Data {Data(HMAC<SHA256>.authenticationCode(for:Data(("confirm-pair:"+id.lowercased()).utf8),using:SymmetricKey(data:key)))}
    static func verifies(_ proof:Data,key:Data,id:String)->Bool {HMAC<SHA256>.isValidAuthenticationCode(proof,authenticating:Data(("confirm-pair:"+id.lowercased()).utf8),using:SymmetricKey(data:key))}
}

/// One bounded request at a time; all callbacks are serialized on the main queue.
@MainActor final class NXDeviceChannel {
    let connection:NWConnection
    var handler:(([String:Any]) async throws -> [String:Any])?
    var ended:(()->Void)?
    // Keep the TV awake through the final acknowledgement, including its send.
    var afterReply:(@MainActor ()->Void)?
    // TV handlers process requests serially and reply in order. Only game
    // chunks can be pipelined. Drain all replies before cancel or finish.
    private var chunkEnds: [Int] = []
    private var chunkError: Error?
    private var verification: ((Int)->Void)?
    private var copying=false
    func cancelPendingCopy() {
        if copying && pending != nil {close(CancellationError())}
    }
    func reportVerification(_ percent:Int) {
        if !closed {send(["verifying":percent])}
    }
    private var pending:CheckedContinuation<[String:Any],Error>?
    private var ready:CheckedContinuation<Void,Error>?
    private var timeout:Task<Void,Never>?
    private var closed=false
    init(_ connection:NWConnection){self.connection=connection}
    func start(timeoutSeconds:UInt64=15) async throws {
        guard !closed else{throw NXDeviceLink.error("Connection closed. Try connecting again.")}
        try await withCheckedThrowingContinuation { continuation in
            ready=continuation
            connection.pathUpdateHandler={ [weak self] path in
                MainActor.assumeIsolated {
                    if path.status == .unsatisfied,let error=NXDeviceLink.connectionPermissionError(path.unsatisfiedReason){self?.close(error)}
                }
            }
            connection.stateUpdateHandler={ [weak self] state in
                MainActor.assumeIsolated {
                    guard let self else{return}
                    switch state {
                    case .ready:self.ready?.resume();self.ready=nil;self.armTimeout(300);self.receiveHeader()
                    case .failed(let error):self.close(NXDeviceLink.networkPermissionDenied(error) ? NXDeviceLink.connectionPermissionError(.localNetworkDenied)!:error)
                    case .cancelled:self.close(NXDeviceLink.error("Connection closed."))
                    case .waiting(let error):
                        if NXDeviceLink.networkPermissionDenied(error){self.close(NXDeviceLink.connectionPermissionError(.localNetworkDenied)!)}
                    default:break
                    }
                }
            }
            armTimeout(timeoutSeconds,connecting:true);connection.start(queue:.main)
        }
    }
    func close(_ error:Error=NXDeviceLink.error("Disconnected.")) {
        guard !closed else{return};closed=true;timeout?.cancel();timeout=nil
        ready?.resume(throwing:error);ready=nil;pending?.resume(throwing:error);pending=nil
        connection.cancel();ended?()
    }
    private func armTimeout(_ seconds:UInt64=60,connecting:Bool=false){timeout?.cancel();timeout=Task{[weak self] in
        try? await Task.sleep(nanoseconds:seconds*1_000_000_000);guard !Task.isCancelled,let self else{return}
        if let path=connection.currentPath,path.status == .unsatisfied,let error=NXDeviceLink.connectionPermissionError(path.unsatisfiedReason){close(error);return}
        close(NXDeviceLink.error(connecting ? "The TV did not respond before the connection timed out. Your saved pairing is unchanged. Check Connection can help distinguish permission, discovery and network problems." : "The transfer timed out. Keep OpenEmu-NX open on Apple TV, reconnect and retry."))
    }}
    func request(_ object:[String:Any], verification:((Int)->Void)? = nil) async throws -> [String:Any] {
        guard pending==nil,!closed else{throw NXDeviceLink.error("Device is busy or disconnected.")}
        let action=object["action"] as? String
        copying = action=="finish" || action=="begin"
        self.verification=verification
        defer { copying=false;self.verification=nil }
        return try await withCheckedThrowingContinuation { continuation in
            pending=continuation;armTimeout(copying ? 25:60);send(object)
        }
    }
    // Reads happen between windows, so a failure leaves no reply outstanding.
    private func readSource(_ rom:FileHandle,_ count:Int)throws->Data? {
        do {return try rom.read(upToCount:count)}
        catch {throw NXDeviceLink.sourceReadError(error)}
    }
    func uploadGame(rom: FileHandle, size: Int, artwork: Data, window: Int = 16, binary:Bool=false,
                    acknowledged: (Int) -> Void = { _ in }) async throws {
        guard (1...16).contains(window), size > 0 else { throw NXDeviceLink.error("Invalid upload size.") }
        copying=true
        defer {copying=false}
        let limit=binary ? NXDeviceLink.binaryChunk:NXDeviceLink.chunk
        var romOffset = 0, artOffset = 0
        while romOffset < size || artOffset < artwork.count {
            try Task.checkCancellation()
            guard !closed, pending == nil, handler == nil else { throw NXDeviceLink.error("Device is busy or disconnected.") }
            var packets = [(Data, Int)]()
            for _ in 0..<window {
                let bytes: Data, offset: Int, kind: String
                if romOffset < size {
                    kind = "rom"
                    offset = romOffset
                    guard let data = try readSource(rom, min(limit, size - offset)), !data.isEmpty else {
                        throw NXDeviceLink.sourceReadError(NXDeviceLink.error("The game changed while sending."))
                    }
                    bytes = data
                    romOffset += bytes.count
                } else if artOffset < artwork.count {
                    kind = "art"
                    offset = artOffset
                    artOffset = min(offset + limit, artwork.count)
                    bytes = artwork.subdata(in: offset..<artOffset)
                } else { break }
                var data:Data
                if binary {
                    data=Data([kind=="rom" ? 1:2])
                    var position=UInt32(offset).bigEndian
                    withUnsafeBytes(of:&position){data.append(contentsOf:$0)}
                    data.append(bytes)
                }else{
                    let message:[String:Any]=["action":"chunk","kind":kind,"offset":offset,"data":bytes.base64EncodedString()]
                    data=try JSONSerialization.data(withJSONObject:message,options:.withoutEscapingSlashes)
                }
                packets.append((data, offset + bytes.count))
            }
            // The continuation is resumed only after the last acknowledgement,
            // including on failure, so a late reply cannot satisfy the next request.
            _ = try await withCheckedThrowingContinuation { continuation in
                pending = continuation
                chunkEnds = packets.reversed().map { $0.1 }
                chunkError = nil
                armTimeout(25)
                for (data, _) in packets { sendPacket(data) }
            } as [String: Any]
            acknowledged(romOffset + artOffset)
        }
        try Task.checkCancellation()
        guard try readSource(rom, 1)?.isEmpty != false else { throw NXDeviceLink.sourceReadError(NXDeviceLink.error("The game changed while sending.")) }
    }

    private func send(_ object:[String:Any],completion:(@MainActor ()->Void)?=nil) {
        do {
            sendPacket(try JSONSerialization.data(withJSONObject: object),completion:completion)
        } catch { close(error);completion?() }
    }
    private func sendPacket(_ data: Data,completion:(@MainActor ()->Void)?=nil) {
        do {
            guard data.count<=256*1024 else{throw NXDeviceLink.error("Message exceeds transfer limit.")}
            var length=UInt32(data.count).bigEndian
            var packet=withUnsafeBytes(of:&length){Data($0)};packet.append(data)
            connection.send(content:packet,completion:.contentProcessed{[weak self] error in
                if let error {Task{@MainActor in self?.close(error)}}
                if let completion {Task{@MainActor in completion()}}
            })
        } catch {close(error);completion?()}
    }
    private func receiveHeader(){receive(4){[weak self] data in
        let n=data.reduce(0){($0<<8)|Int($1)}
        guard n>0,n<=256*1024 else{self?.close(NXDeviceLink.error("Invalid transfer message."));return}
        self?.receive(n){[weak self] payload in self?.message(payload)}
    }}
    private func receive(_ length:Int,_ done:@escaping(Data)->Void){
        connection.receive(minimumIncompleteLength:length,maximumLength:length){[weak self] data,_,complete,error in
            MainActor.assumeIsolated {
                guard let self,!self.closed else{return}
                guard error==nil,let data,data.count==length else{self.close(error ?? NXDeviceLink.error("Transfer interrupted; original files are unchanged."));return}
                self.armTimeout(self.pending == nil ? 300 : (self.copying ? 25:60));done(data)
            }
        }
    }
    private func message(_ data:Data){
        let object:[String:Any]
        if handler != nil, data.count>5, data.first==1 || data.first==2 {
            let offset=data.dropFirst().prefix(4).reduce(0){($0<<8)|Int($1)}
            object=["action":"chunk","kind":data.first==1 ? "rom":"art","offset":offset,"bytes":Data(data.dropFirst(5))]
        }else if let decoded=(try? JSONSerialization.jsonObject(with:data)) as? [String:Any] {
            object=decoded
        }else{close(NXDeviceLink.error("Invalid device response."));return}
        if let verification,let percent=object["verifying"] as? Int,(0...100).contains(percent){
            verification(percent)
            receiveHeader()
            return
        }
        if let handler {
            Task {
                var response:[String:Any]
                do {response=try await handler(object)}
                catch {
                    response=["error":error.localizedDescription,"error_kind":NXDeviceLink.isAuthenticationFailure(error) ? "authentication":"operation"]
                    if let code=(error as NSError).userInfo[NXDeviceLink.gameErrorCodeKey] as? String{response["game_error"]=code}
                }
                let completion=afterReply
                afterReply=nil
                send(response,completion:completion)
                receiveHeader()
            }
        } else {
            if let end = chunkEnds.popLast() {
                if chunkError == nil, object["received"] as? Int != end {
                    chunkError = NXDeviceLink.replyError(object) ?? NXDeviceLink.error("The Apple TV returned an unexpected upload offset.")
                }
                if !chunkEnds.isEmpty { receiveHeader(); return }
                if let error = chunkError {
                    armTimeout(300)
                    chunkError = nil
                    let continuation = pending
                    pending = nil
                    continuation?.resume(throwing: error)
                    receiveHeader()
                    return
                }
            }
            armTimeout(300)
            let continuation=pending;pending=nil
            if let error=NXDeviceLink.replyError(object) {continuation?.resume(throwing:error)}else{continuation?.resume(returning:object)}
            receiveHeader()
        }
    }
}

// A bounded, streamed disc media bundle. CUE and GDI tracks stay together and are
// verified individually; no filesystem paths from a peer escape this directory.
enum NXDiscBundle {
    static let maximum=2*1024*1024*1024
    private static let magic=Data("NXTVCD01".utf8)
    struct File:Codable {let name:String,size:Int,sha256:String}
    struct Manifest:Codable {let entry:String,files:[File]}
    struct Prepared:Sendable {let url:URL,sha256:String,size:Int}
    static func hashFile(_ url:URL)throws->String {
        let file=try FileHandle(forReadingFrom:url);defer{try? file.close()};var hash=SHA256()
        while try autoreleasepool(invoking:{try Task.checkCancellation();guard let data=try file.read(upToCount:1024*1024),!data.isEmpty else{return false};hash.update(data:data);return true}){}
        return hash.finalize().map{String(format:"%02x",$0)}.joined()
    }
    private static func safe(_ name:String)->Bool {
        !name.isEmpty && name.count<=180 && name != "." && name != ".." && name != ".nxmanifest" && !name.contains("/") && !name.contains("\\") && !name.contains(":") && !name.unicodeScalars.contains{CharacterSet.controlCharacters.contains($0)}
    }
    static func cueFiles(_ data:Data)throws->[String] {
        guard data.count<=1024*1024,let text=String(data:data,encoding:.utf8) ?? String(data:data,encoding:.isoLatin1) else{throw NXDeviceLink.error("The CUE file could not be read.")}
        let expression=try NSRegularExpression(pattern:#"^\s*FILE\s+(?:"([^"\r\n]+)"|([^\s]+))\s+(?:BINARY|WAVE)\s*$"#,options:.caseInsensitive)
        var files=[String]()
        for line in text.components(separatedBy:.newlines) where line.trimmingCharacters(in:.whitespaces).uppercased().hasPrefix("FILE") {
            let range=NSRange(line.startIndex...,in:line)
            guard let match=expression.firstMatch(in:line,range:range),let found=Range(match.range(at:1).location != NSNotFound ? match.range(at:1):match.range(at:2),in:line) else{throw NXDeviceLink.error("Sega CD accepts CUE tracks in BINARY or WAVE format.")}
            let name=String(line[found]);guard safe(name),["bin","iso","wav"].contains(URL(fileURLWithPath:name).pathExtension.lowercased()) else{throw NXDeviceLink.error("Keep CUE tracks in the same folder, using BIN, ISO or WAV files without folder paths.")}
            if !files.contains(name){files.append(name)}
        }
        guard !files.isEmpty,files.count<=99 else{throw NXDeviceLink.error("The CUE sheet needs between 1 and 99 track files.")};return files
    }
    private static func gdiFiles(_ data:Data)throws->[String] {
        let invalid = NXDeviceLink.error("Invalid Dreamcast GDI track list. Keep BIN and RAW tracks beside the GDI.")
        guard data.count < 16384, let text = String(data:data,encoding:.utf8) else {throw invalid}
        let rows = text.components(separatedBy:.newlines).map{$0.trimmingCharacters(in:.whitespaces)}.filter{!$0.isEmpty}
        guard let first = rows.first, let count = Int(first), (3...99).contains(count),
              first == String(count), rows.count == count+1 else {throw invalid}
        let pattern = try NSRegularExpression(pattern:#"^([0-9]+)[ \t]+([0-9]+)[ \t]+[04][ \t]+(?:2048|2352)[ \t]+("[^"]+"|[^"\s]+)[ \t]+([0-9]+)$"#)
        var names = [String]()
        for (i,row) in rows.dropFirst().enumerated() {
            guard let match = pattern.firstMatch(in:row,range:NSRange(row.startIndex...,in:row)) else {throw invalid}
            func field(_ n:Int)->String {(row as NSString).substring(with:match.range(at:n))}
            let name = field(3).trimmingCharacters(in:CharacterSet(charactersIn:"\""))
            guard Int(field(1)) == i+1, let sector = UInt32(field(2)), sector < 550000,
                  Int32(field(4)) != nil, safe(name),
                  ["bin","raw"].contains(URL(fileURLWithPath:name).pathExtension.lowercased()) else {throw invalid}
            if !names.contains(name) {names.append(name)}
        }
        return names
    }
    private static func validate(_ manifest:Manifest)throws {
        if URL(fileURLWithPath:manifest.entry).pathExtension.lowercased()=="cue",let entry=manifest.files.first(where:{$0.name==manifest.entry}),entry.size>1024*1024{throw NXDeviceLink.error("The CUE sheet is too large.")}
        guard (1...100).contains(manifest.files.count),safe(manifest.entry),["cue","gdi","bin","iso"].contains(URL(fileURLWithPath:manifest.entry).pathExtension.lowercased()),Set(manifest.files.map(\.name)).count==manifest.files.count,manifest.files.contains(where:{$0.name==manifest.entry}),manifest.files.allSatisfy({safe($0.name) && $0.size>0 && $0.size<=maximum && $0.sha256.count==64 && $0.sha256.allSatisfy{"0123456789abcdef".contains($0)}}),manifest.files.reduce(0,{$0+$1.size})<=maximum else{throw NXDeviceLink.error("Invalid or oversized CD media set.")}
    }
    private static func header(_ data:Data)->Data {var size=UInt32(data.count).bigEndian;return magic+withUnsafeBytes(of:&size){Data($0)}+data}
    static func prepare(_ source:URL)throws->Prepared {
        let url=FileManager.default.temporaryDirectory.appendingPathComponent("nx-disc-"+UUID().uuidString+".nxdisc")
        try Data().write(to:url)
        do {
            let output=try FileHandle(forWritingTo:url);defer{try? output.close()}
            let sha=try packageHash(source,output:output)
            return Prepared(url:url,sha256:sha,size:Int(try output.offset()))
        } catch {try? FileManager.default.removeItem(at:url);throw error}
    }
    static func packageHash(_ source:URL,output:FileHandle?=nil)throws->String {
        let ext=source.pathExtension.lowercased()
        guard ["cue","gdi","iso","bin"].contains(ext),safe(source.lastPathComponent) else{throw NXDeviceLink.error("Use a GDI with tracks, an uncompressed CUE with BIN/WAV tracks, or a single ISO/BIN image. CHD is not supported by this TV core yet.")}
        let parent=source.deletingLastPathComponent().resolvingSymlinksInPath()
        if ext=="cue" || ext=="gdi"{guard ((try source.resourceValues(forKeys:[.fileSizeKey])).fileSize ?? Int.max)<=1024*1024 else{throw NXDeviceLink.error("The CUE sheet is too large.")}}
        let names=[source.lastPathComponent]+(ext=="cue" ? try cueFiles(Data(contentsOf:source)):ext=="gdi" ? try gdiFiles(Data(contentsOf:source)):[])
        var files=[File]()
        for name in names{
            let url=parent.appendingPathComponent(name),v=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
            guard v.isRegularFile==true,v.isSymbolicLink != true,let size=v.fileSize,size>0,size<=maximum else{throw NXDeviceLink.error("Missing or unsupported CD file: \(name)")}
            files.append(File(name:name,size:size,sha256:try hashFile(url)))
        }
        let manifest=Manifest(entry:source.lastPathComponent,files:files);try validate(manifest)
        let encoder=JSONEncoder();encoder.outputFormatting = .sortedKeys;let metadata=try encoder.encode(manifest)
        guard metadata.count<=32768 else{throw NXDeviceLink.error("The CD media manifest is too large.")}
        var digest=SHA256()
        let prefix=header(metadata)
        digest.update(data:prefix);try output?.write(contentsOf:prefix)
        for file in files {
            let input=try FileHandle(forReadingFrom:parent.appendingPathComponent(file.name));defer{try? input.close()}
            var remaining=file.size
            while remaining>0 {
                try Task.checkCancellation()
                guard let data=try autoreleasepool(invoking:{try input.read(upToCount:min(1024*1024,remaining))}),!data.isEmpty else{throw NXDeviceLink.error("Disc changed during preparation.")}
                remaining-=data.count
                digest.update(data:data)
                try output?.write(contentsOf:data)
            }
            guard try input.read(upToCount:1)?.isEmpty != false else{throw NXDeviceLink.error("Disc changed during preparation.")}
        }
        return digest.finalize().map{String(format:"%02x",$0)}.joined()
    }
    static func unpack(_ package:URL,to directory:URL,expected:String,progress:(Int)->Void={_ in})throws {
        let input=try FileHandle(forReadingFrom:package);defer{try? input.close()}
        guard try input.read(upToCount:8)==magic,let length=try input.read(upToCount:4),length.count==4 else{throw NXDeviceLink.error("Invalid CD bundle header.")}
        let n=length.reduce(0){($0<<8)|Int($1)};guard n>0,n<=32768,let metadata=try input.read(upToCount:n),metadata.count==n else{throw NXDeviceLink.error("Invalid CD bundle manifest.")}
        let manifest=try JSONDecoder().decode(Manifest.self,from:metadata);try validate(manifest)
        var completed=0,throttle=NXTransferProgress()
        let total=manifest.files.reduce(0){$0+$1.size}
        var packageDigest=SHA256();packageDigest.update(data:magic+length+metadata)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        for file in manifest.files{
            let url=directory.appendingPathComponent(file.name);try Data().write(to:url);let output=try FileHandle(forWritingTo:url);defer{try? output.close()};var remaining=file.size;var digest=SHA256()
            while remaining>0{try autoreleasepool{try Task.checkCancellation();guard let data=try input.read(upToCount:min(1024*1024,remaining)),!data.isEmpty else{throw NXDeviceLink.error("Truncated CD media file.")};try output.write(contentsOf:data);digest.update(data:data);packageDigest.update(data:data);remaining-=data.count
                completed+=data.count
                if throttle.shouldPublish(completed:completed,total:total){progress(100*completed/total)}
            }}
            guard digest.finalize().map({String(format:"%02x",$0)}).joined()==file.sha256 else{throw NXDeviceLink.error("CD track checksum failed.")}
        }
        guard (try input.read(upToCount:1))?.isEmpty != false else{throw NXDeviceLink.error("Unexpected trailing CD data.")}
        guard packageDigest.finalize().map({String(format:"%02x",$0)}).joined()==expected else{throw NXDeviceLink.error("CD transfer checksum failed.")}
        try validateReferences(manifest,in:directory)
        // Publish the manifest only after both the complete bundle and every track pass.
        try metadata.write(to:directory.appendingPathComponent(".nxmanifest"),options:.atomic)
    }
    private static func validateReferences(_ manifest:Manifest,in directory:URL)throws {
        if URL(fileURLWithPath:manifest.entry).pathExtension.lowercased()=="gdi" {
            guard let entry=manifest.files.first(where:{$0.name==manifest.entry}),entry.size<16384 else{throw NXDeviceLink.error("Invalid GDI size.")}
            let tracks = try gdiFiles(Data(contentsOf:directory.appendingPathComponent(manifest.entry)))
            guard Set(tracks + [manifest.entry]) == Set(manifest.files.map(\.name)) else {throw NXDeviceLink.error("GDI tracks do not match the media set.")}
            return
        }
        guard URL(fileURLWithPath:manifest.entry).pathExtension.lowercased()=="cue" else{return}
        guard let entry=manifest.files.first(where:{$0.name==manifest.entry}),entry.size<=1024*1024 else{throw NXDeviceLink.error("The CUE sheet is too large.")}
        let refs=try cueFiles(Data(contentsOf:directory.appendingPathComponent(manifest.entry)))
        guard refs.allSatisfy({name in manifest.files.contains{$0.name==name && $0.name != manifest.entry}}) else{throw NXDeviceLink.error("A CUE track is missing from the media set.")}
    }
    static func verify(_ directory:URL,expected:String,progress:(Int)->Void={_ in})throws->URL {
        var completed=0,throttle=NXTransferProgress()
        let data=try Data(contentsOf:directory.appendingPathComponent(".nxmanifest"));guard data.count<=32768 else{throw NXDeviceLink.error("Invalid CD manifest.")}
        let manifest=try JSONDecoder().decode(Manifest.self,from:data);try validate(manifest);var digest=SHA256();digest.update(data:header(data))
        let total=manifest.files.reduce(0){$0+$1.size}
        for file in manifest.files{
            let url=directory.appendingPathComponent(file.name),v=try url.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey])
            guard v.isRegularFile==true,v.isSymbolicLink != true,v.fileSize==file.size else{throw NXDeviceLink.error("CD media is missing or changed: \(file.name)")}
            let input=try FileHandle(forReadingFrom:url);defer{try? input.close()};while try autoreleasepool(invoking:{try Task.checkCancellation();guard let bytes=try input.read(upToCount:1024*1024),!bytes.isEmpty else{return false};digest.update(data:bytes)
                completed+=bytes.count
                if throttle.shouldPublish(completed:completed,total:total){progress(100*completed/total)}
                return true}){}
        }
        guard digest.finalize().map({String(format:"%02x",$0)}).joined()==expected else{throw NXDeviceLink.error("CD media checksum does not match. Transfer the game again.")}
        try validateReferences(manifest,in:directory)
        return directory.appendingPathComponent(manifest.entry)
    }
}


/// Portable save container. The schema identifies the emulated machine, not its
/// operating system or application build. Native readers still validate payloads.
struct NXSNESCheckpoint: Codable {
    let version:Int
    let gameID:String
    let gameName:String
    let runtimeID:String
    let profile:String
    let created:Date
    let frames:UInt64
    let digest:String
    let state:Data
    static let profileID="snes9x-1.63-general-v2-abi1"
    static let schema="nx-local-state-v1."+profileID
    static let maximum=20*1024*1024
    static func validateState(_ data:Data)throws {
        guard data.count>28,data.count<=16*1024*1024,
              data.prefix(8)==Data("EMUSNES1".utf8),data[13]==0,data[14]==0,data[15]==0 else {
            throw NXDeviceLink.error("This save needs the portable two-controller SNES format. The original is unchanged. Older Mac saves remain playable on Mac; resume and save them with the updated SNES core before transferring.")
        }
        let size=(0..<4).reduce(0){$0 | Int(data[8+$1]) << ($1*8)}
        guard size==data.count-16,data.dropFirst(16).starts(with:Data("#!s9xsnp:".utf8)) else {throw NXDeviceLink.error("The SNES save payload is damaged or unsupported.")}
    }
    func validated()throws->Self {
        guard (version==1 || version==2),gameID.count==64,gameID.allSatisfy({"0123456789abcdef".contains($0)}),
              !gameName.isEmpty,gameName.count<=200,created.timeIntervalSince1970.isFinite,profile==Self.profileID,(version==1 || runtimeID==Self.schema),
              NXDeviceLink.hash(state)==digest else{throw NXDeviceLink.error("The save's game, format or checksum is invalid. Existing saves are unchanged.")}
        try Self.validateState(state);return self
    }
    static func decode(_ data:Data)throws->Self {
        guard data.count<=maximum else{throw NXDeviceLink.error("The save exceeds 20 MB.")}
        return try PropertyListDecoder().decode(Self.self,from:data).validated()
    }
    static func make(gameID:String,name:String,created:Date,state:Data,frames:UInt64=0)throws->Self {
        try Self(version:2,gameID:gameID,gameName:name,runtimeID:schema,profile:profileID,created:created,frames:frames,digest:NXDeviceLink.hash(state),state:state).validated()
    }
}

/// Immutable, content-addressed save backups. Snapshots contain only manifests;
/// unchanged files share verified blobs and no-op refreshes create no snapshot.
struct NXIncrementalSaveBackup {
    let root:URL
    private var objects:URL{root.appendingPathComponent("Objects",isDirectory:true)}
    static func validHash(_ value:String)->Bool{value.count==64 && value.allSatisfy{"0123456789abcdef".contains($0)}}
    func contains(_ hash:String,size:Int?=nil)->Bool {
        guard Self.validHash(hash) else{return false}
        let path=objects.appendingPathComponent(hash)
        guard let values=try? path.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),values.isRegularFile==true,values.isSymbolicLink != true,let count=values.fileSize,count<=64*1024*1024,size==nil || count==size,
              let data=try? Data(contentsOf:path),NXDeviceLink.hash(data)==hash else{return false}
        return true
    }
    func store(_ data:Data,hash:String)throws {
        guard data.count<=64*1024*1024,Self.validHash(hash),NXDeviceLink.hash(data)==hash else{throw NXDeviceLink.error("Save backup checksum does not match.")}
        if contains(hash,size:data.count){return}
        try FileManager.default.createDirectory(at:objects,withIntermediateDirectories:true)
        let path=objects.appendingPathComponent(hash)
        if FileManager.default.fileExists(atPath:path.path){
            let quarantine=root.appendingPathComponent("Unverified Originals",isDirectory:true)
            try FileManager.default.createDirectory(at:quarantine,withIntermediateDirectories:true)
            try FileManager.default.moveItem(at:path,to:quarantine.appendingPathComponent(UUID().uuidString))
        }
        try data.write(to:path,options:.atomic)
    }
    /// Import existing full backups once, verifying each file before reusing it.
    /// Keep the old dated folders intact, including any damaged originals.
    func knownHashes()throws->[String] {
        let fm=FileManager.default,marker=root.appendingPathComponent("Legacy Backups Indexed")
        try fm.createDirectory(at:objects,withIntermediateDirectories:true)
        if !fm.fileExists(atPath:marker.path) {
            let folders=(try? fm.contentsOfDirectory(at:root,includingPropertiesForKeys:[.isDirectoryKey,.isSymbolicLinkKey])) ?? []
            for folder in folders {
                let values=try? folder.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
                guard values?.isDirectory==true,values?.isSymbolicLink != true,!["Objects","Snapshots","Unverified Originals"].contains(folder.lastPathComponent) else{continue}
                let manifest=folder.appendingPathComponent("manifest.json")
                guard let size=(try? manifest.resourceValues(forKeys:[.fileSizeKey]))?.fileSize,size<=2*1024*1024,
                      let data=try? Data(contentsOf:manifest),let files=(try? JSONSerialization.jsonObject(with:data)) as? [[String:Any]],files.count<=1000 else{continue}
                for file in files {
                    guard let hash=file["sha256"] as? String,Self.validHash(hash),!contains(hash),let id=file["id"] as? String,UUID(uuidString:id) != nil,
                          let name=file["name"] as? String,name==URL(fileURLWithPath:name).lastPathComponent else{continue}
                    let source=folder.appendingPathComponent(id+"-"+name)
                    guard let v=try? source.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey]),v.isRegularFile==true,v.isSymbolicLink != true,(v.fileSize ?? Int.max)<=64*1024*1024,
                          let bytes=try? Data(contentsOf:source),NXDeviceLink.hash(bytes)==hash else{continue}
                    try store(bytes,hash:hash)
                }
            }
            try Data("1".utf8).write(to:marker,options:.atomic)
        }
        let names=(try? fm.contentsOfDirectory(atPath:objects.path)) ?? []
        return Array(names.filter{Self.validHash($0) && contains($0)}.sorted().prefix(10000))
    }
    /// A removed remote file changes the manifest, never deletes an older blob.
    @discardableResult func commit(_ files:[[String:Any]])throws->Bool {
        guard files.count<=1000 else{throw NXDeviceLink.error("Too many save backup entries.")}
        var canonical=[[String:Any]]()
        for file in files {
            guard let name=file["name"] as? String,let size=file["size"] as? Int,size>=0,let hash=file["sha256"] as? String,contains(hash,size:size) else{throw NXDeviceLink.error("The incremental backup is incomplete. Previous backups are unchanged.")}
            let path=file["path"] as? String ?? name
            canonical.append(["path":path,"name":name,"size":size,"sha256":hash])
        }
        canonical.sort{($0["path"] as? String ?? "",$0["sha256"] as? String ?? "") < ($1["path"] as? String ?? "",$1["sha256"] as? String ?? "")}
        let data=try JSONSerialization.data(withJSONObject:["version":1,"files":canonical],options:[.sortedKeys,.prettyPrinted])
        let latest=root.appendingPathComponent("Latest.json")
        if (try? Data(contentsOf:latest))==data{return false}
        let folder=root.appendingPathComponent("Snapshots",isDirectory:true).appendingPathComponent(ISO8601DateFormatter().string(from:Date()).replacingOccurrences(of:":",with:"-")+"-"+UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        try data.write(to:folder.appendingPathComponent("manifest.json"),options:.atomic)
        try data.write(to:latest,options:.atomic)
        return true
    }
}
