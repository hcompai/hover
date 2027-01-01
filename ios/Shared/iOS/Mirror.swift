import CryptoKit
import Foundation

/// iOS lets an app reach its own phone only from outside. The WireGuard app carries Hover's packets to 127.0.0.1, where this answers as
/// a WireGuard peer and sends each one back with its addresses swapped. Nothing leaves the phone.
///
/// It is the answering half of WireGuard (Noise IKpsk2, one known peer), on the loopback only.
public final class Mirror: @unchecked Sendable {
    public struct Keys: Codable, Sendable {
        var mirror: Data, phone: Data
        public static func make() -> Keys {
            Keys(mirror: Curve25519.KeyAgreement.PrivateKey().rawRepresentation, phone: Curve25519.KeyAgreement.PrivateKey().rawRepresentation)
        }
        /// What the WireGuard app imports.
        public func configuration(port: UInt16) throws -> String {
            let mirror = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: mirror).publicKey.rawRepresentation.base64EncodedString()
            return
                "[Interface]\nPrivateKey = \(phone.base64EncodedString())\nAddress = 10.7.1.1/32\nMTU = 1420\n\n[Peer]\nPublicKey = \(mirror)\nAllowedIPs = 10.7.0.1/32\nEndpoint = 127.0.0.1:\(port)\n"
        }
    }

    public static let port: UInt16 = 51821
    /// 10.7.1.1 is the phone, 10.7.0.1 the phone seen from outside.
    private static let phone: [UInt8] = [10, 7, 1, 1], outside: [UInt8] = [10, 7, 0, 1]

    private struct Session { let index: UInt32, theirs: UInt32, receive: SymmetricKey, send: SymmetricKey; var sent: UInt64 = 0 }

    private let me: Curve25519.KeyAgreement.PrivateKey, peer: Curve25519.KeyAgreement.PublicKey
    private let start: (chain: [UInt8], hash: [UInt8]), macIn: [UInt8], macOut: [UInt8]
    /// The latest, and the one before it while the other side changes over.
    private var sessions: [Session] = []
    private var lastStamp: [UInt8] = []
    private let lock = NSLock()
    private var socket: Int32 = -1
    private var answered = false
    /// WireGuard has spoken to this mirror: the connection stays inside the phone.
    public var inUse: Bool { lock.withLock { answered } }

    public init(keys: Keys) throws {
        me = try .init(rawRepresentation: keys.mirror)
        peer = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: keys.phone).publicKey
        let mine = [UInt8](me.publicKey.rawRepresentation)
        let chain = Blake2s.hash(Array("Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s".utf8))
        start = (chain, Blake2s.hash(Blake2s.hash(chain + Array("WireGuard v1 zx2c4 Jason@zx2c4.com".utf8)) + mine))
        macIn = Blake2s.hash(Array("mac1----".utf8) + mine)
        macOut = Blake2s.hash(Array("mac1----".utf8) + [UInt8](peer.rawRepresentation))
    }

    // MARK: socket

    /// Listens on the loopback. Again after iOS has closed the socket of a suspended app; nothing when it still works.
    public func listen(port: UInt16 = Mirror.port) throws {
        lock.lock(); defer { lock.unlock() }
        if socket >= 0 {
            var address = sockaddr_in(), size = socklen_t(MemoryLayout<sockaddr_in>.size)
            let alive = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(socket, $0, &size) } } == 0
            if alive, address.sin_port == port.bigEndian { return }
            shutdown(socket, SHUT_RDWR); close(socket); socket = -1
        }
        let s = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        guard s >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        var on: Int32 = 1, room: Int32 = 1 << 20
        setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &on, 4); setsockopt(s, SOL_SOCKET, SO_RCVBUF, &room, 4); setsockopt(s, SOL_SOCKET, SO_SNDBUF, &room, 4)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian; address.sin_addr.s_addr = UInt32(0x7F00_0001).bigEndian
        guard
            withUnsafePointer(to: &address, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } })
                == 0
        else { let code = errno; close(s); throw POSIXError(.init(rawValue: code) ?? .EIO) }
        socket = s
        let thread = Thread { [weak self] in Self.serve(s) { self?.answer($0) } }
        thread.qualityOfService = .userInteractive; thread.name = "mirror"
        thread.start()
    }

    private static func serve(_ s: Int32, _ answer: ([UInt8]) -> [UInt8]?) {
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            var from = sockaddr_in(), size = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(s, &buffer, buffer.count, 0, $0, &size) }
            }
            if n < 0 { if errno == EINTR || errno == ECONNREFUSED { continue }; return }
            guard n > 0, let reply = answer(Array(buffer[0..<n])) else { if n == 0 { return }; continue }
            _ = withUnsafePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(s, reply, reply.count, 0, $0, size) } }
        }
    }

    // MARK: protocol

    func answer(_ packet: [UInt8]) -> [UInt8]? {
        switch packet.first {
        case 1 where packet.count == 148: return try? handshake(packet)
        case 4 where packet.count >= 32: return reflect(packet)
        default: return nil
        }
    }

    private func handshake(_ m: [UInt8]) throws -> [UInt8]? {
        guard Blake2s.hash(Array(m[0..<116]), key: macIn, size: 16) == Array(m[116..<132]) else { return nil }
        var (chain, hash) = start
        let theirs = Array(m[8..<40]), ephemeral = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: theirs)
        chain = Self.derive(chain, theirs, 1)[0]; hash = Blake2s.hash(hash + theirs)
        var keys = Self.derive(chain, try Self.shared(me, ephemeral), 2)
        guard try Self.open(keys[1], 0, m[40..<88], hash) == [UInt8](peer.rawRepresentation) else { return nil }
        hash = Blake2s.hash(hash + m[40..<88])
        keys = Self.derive(keys[0], try Self.shared(me, peer), 2)
        let stamp = try Self.open(keys[1], 0, m[88..<116], hash)
        hash = Blake2s.hash(hash + m[88..<116])

        lock.lock(); defer { lock.unlock() }
        // An old handshake played again.
        guard lastStamp.lexicographicallyPrecedes(stamp) else { return nil }
        lastStamp = stamp; answered = true

        let mine = Curve25519.KeyAgreement.PrivateKey(), index = UInt32.random(in: 1...UInt32.max), sender = Array(m[4..<8])
        let public_ = [UInt8](mine.publicKey.rawRepresentation)
        var reply: [UInt8] = [2, 0, 0, 0] + Self.bytes(index) + sender + public_
        chain = Self.derive(keys[0], public_, 1)[0]; hash = Blake2s.hash(hash + public_)
        chain = Self.derive(chain, try Self.shared(mine, ephemeral), 1)[0]
        chain = Self.derive(chain, try Self.shared(mine, peer), 1)[0]
        keys = Self.derive(chain, [UInt8](repeating: 0, count: 32), 3)
        hash = Blake2s.hash(hash + keys[1])
        reply += try Self.seal(keys[2], 0, [], hash)
        reply += Blake2s.hash(reply, key: macOut, size: 16) + [UInt8](repeating: 0, count: 16)
        let ends = Self.derive(keys[0], [], 2)
        sessions =
            [Session(index: index, theirs: Self.number(sender), receive: SymmetricKey(data: ends[0]), send: SymmetricKey(data: ends[1]))] + sessions.prefix(1)
        return reply
    }

    private func reflect(_ m: [UInt8]) -> [UInt8]? {
        let index = Self.number(Array(m[4..<8]))
        lock.lock()
        guard let i = sessions.firstIndex(where: { $0.index == index }) else { lock.unlock(); return nil }
        let session = sessions[i], counter = session.sent
        lock.unlock()
        guard let nonce = try? ChaChaPoly.Nonce(data: [0, 0, 0, 0] + m[8..<16]),
            let box = try? ChaChaPoly.SealedBox(nonce: nonce, ciphertext: m[16..<(m.count - 16)], tag: m[(m.count - 16)...]),
            var inner = (try? ChaChaPoly.open(box, using: session.receive)).map({ [UInt8]($0) })
        else { return nil }
        // Only the phone, only towards itself. Swapping the two leaves every checksum right.
        guard inner.count >= 20, inner[0] >> 4 == 4, inner[12..<16].elementsEqual(Self.phone), inner[16..<20].elementsEqual(Self.outside) else { return nil }
        inner.replaceSubrange(12..<20, with: Self.outside + Self.phone)
        // One thread serves the socket: nobody else moved the counter.
        lock.lock(); if sessions.indices.contains(i), sessions[i].index == index { sessions[i].sent += 1 }; lock.unlock()
        guard let out = try? ChaChaPoly.seal(inner, using: session.send, nonce: ChaChaPoly.Nonce(data: [0, 0, 0, 0] + Self.bytes(counter))) else { return nil }
        return [4, 0, 0, 0] + Self.bytes(session.theirs) + Self.bytes(counter) + out.ciphertext + out.tag
    }

    // MARK: pieces

    private static func shared(_ a: Curve25519.KeyAgreement.PrivateKey, _ b: Curve25519.KeyAgreement.PublicKey) throws -> [UInt8] {
        try a.sharedSecretFromKeyAgreement(with: b).withUnsafeBytes { Array($0) }
    }
    private static func open(_ key: [UInt8], _ n: UInt64, _ sealed: ArraySlice<UInt8>, _ hash: [UInt8]) throws -> [UInt8] {
        let box = try ChaChaPoly.SealedBox(nonce: .init(data: [0, 0, 0, 0] + bytes(n)), ciphertext: sealed.dropLast(16), tag: sealed.suffix(16))
        return [UInt8](try ChaChaPoly.open(box, using: SymmetricKey(data: key), authenticating: hash))
    }
    private static func seal(_ key: [UInt8], _ n: UInt64, _ plain: [UInt8], _ hash: [UInt8]) throws -> [UInt8] {
        let box = try ChaChaPoly.seal(plain, using: SymmetricKey(data: key), nonce: .init(data: [0, 0, 0, 0] + bytes(n)), authenticating: hash)
        return [UInt8](box.ciphertext + box.tag)
    }
    private static func derive(_ chain: [UInt8], _ input: [UInt8], _ count: Int) -> [[UInt8]] {
        let secret = Blake2s.hmac(chain, input)
        var out: [[UInt8]] = []
        for i in 1...count { out.append(Blake2s.hmac(secret, (out.last ?? []) + [UInt8(i)])) }
        return out
    }
    private static func bytes<T: FixedWidthInteger>(_ v: T) -> [UInt8] { withUnsafeBytes(of: v.littleEndian) { Array($0) } }
    private static func number(_ b: [UInt8]) -> UInt32 { b.reversed().reduce(0) { $0 << 8 | UInt32($1) } }
}

/// RFC 7693, which CryptoKit does not have.
enum Blake2s {
    private static let iv: [UInt32] = [0x6A09_E667, 0xBB67_AE85, 0x3C6E_F372, 0xA54F_F53A, 0x510E_527F, 0x9B05_688C, 0x1F83_D9AB, 0x5BE0_CD19]
    private static let order: [[Int]] = [
        [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15], [14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3],
        [11, 8, 12, 0, 5, 2, 15, 13, 10, 14, 3, 6, 7, 1, 9, 4], [7, 9, 3, 1, 13, 12, 11, 14, 2, 6, 5, 10, 4, 0, 15, 8],
        [9, 0, 5, 7, 2, 4, 10, 15, 14, 1, 11, 12, 6, 8, 3, 13], [2, 12, 6, 10, 0, 11, 8, 3, 4, 13, 7, 5, 15, 14, 1, 9],
        [12, 5, 1, 15, 14, 13, 4, 10, 0, 7, 6, 3, 9, 2, 8, 11], [13, 11, 7, 14, 12, 1, 3, 9, 5, 0, 15, 4, 8, 6, 2, 10],
        [6, 15, 14, 9, 11, 3, 0, 8, 12, 2, 13, 7, 1, 4, 10, 5], [10, 2, 8, 4, 7, 6, 1, 5, 15, 11, 9, 14, 3, 12, 13, 0],
    ]

    static func hash(_ input: [UInt8], key: [UInt8] = [], size: Int = 32) -> [UInt8] {
        var h = iv
        h[0] ^= 0x0101_0000 ^ UInt32(key.count) << 8 ^ UInt32(size)
        let data = (key.isEmpty ? [] : key + [UInt8](repeating: 0, count: 64 - key.count)) + input
        var at = 0
        repeat {
            let end = min(at + 64, data.count), last = end == data.count
            var m = [UInt32](repeating: 0, count: 16)
            for i in at..<end { m[(i - at) / 4] |= UInt32(data[i]) << (8 * UInt32((i - at) % 4)) }
            var v = h + iv
            v[12] ^= UInt32(truncatingIfNeeded: end); v[13] ^= UInt32(truncatingIfNeeded: end >> 32)
            if last { v[14] = ~v[14] }
            func mix(_ a: Int, _ b: Int, _ c: Int, _ d: Int, _ x: UInt32, _ y: UInt32) {
                func turn(_ w: UInt32, _ n: UInt32) -> UInt32 { w >> n | w << (32 - n) }
                v[a] = v[a] &+ v[b] &+ x; v[d] = turn(v[d] ^ v[a], 16); v[c] = v[c] &+ v[d]; v[b] = turn(v[b] ^ v[c], 12)
                v[a] = v[a] &+ v[b] &+ y; v[d] = turn(v[d] ^ v[a], 8); v[c] = v[c] &+ v[d]; v[b] = turn(v[b] ^ v[c], 7)
            }
            for s in order {
                mix(0, 4, 8, 12, m[s[0]], m[s[1]]); mix(1, 5, 9, 13, m[s[2]], m[s[3]]); mix(2, 6, 10, 14, m[s[4]], m[s[5]]); mix(3, 7, 11, 15, m[s[6]], m[s[7]])
                mix(0, 5, 10, 15, m[s[8]], m[s[9]]); mix(1, 6, 11, 12, m[s[10]], m[s[11]]); mix(2, 7, 8, 13, m[s[12]], m[s[13]]);
                mix(3, 4, 9, 14, m[s[14]], m[s[15]])
            }
            for i in 0..<8 { h[i] ^= v[i] ^ v[i + 8] }
            at = end
        } while at < data.count
        return Array(h.flatMap { w in (0..<4).map { UInt8(truncatingIfNeeded: w >> (8 * UInt32($0))) } }.prefix(size))
    }

    static func hmac(_ key: [UInt8], _ input: [UInt8]) -> [UInt8] {
        let key = key + [UInt8](repeating: 0, count: 64 - key.count)
        return hash(key.map { $0 ^ 0x5C } + hash(key.map { $0 ^ 0x36 } + input))
    }
}
