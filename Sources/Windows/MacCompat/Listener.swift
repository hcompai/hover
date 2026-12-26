import Foundation
import WinSDK

// The part of the Network framework that the browser sign-in uses: one listener on 127.0.0.1, a few short connections.

public enum NWError: Error { case posix(Int32) }
public enum NWEndpoint {
    public enum IPv4: Sendable { case loopback }
    public enum Host: Sendable { case ipv4(IPv4) }
    public struct Port: Sendable, Equatable {
        public let rawValue: UInt16
        public static let any = Port(rawValue: 0)
    }
    case hostPort(host: Host, port: Port)
}
public final class NWParameters {
    public static var tcp: NWParameters { NWParameters() }
    public var requiredLocalEndpoint: NWEndpoint?
}

private let winsock: Bool = {
    var data = WSADATA()
    return WSAStartup(0x0202, &data) == 0
}()

public final class NWListener: @unchecked Sendable {
    public enum State { case setup, waiting(NWError), ready, failed(NWError), cancelled }
    public var stateUpdateHandler: ((State) -> Void)?
    public var newConnectionHandler: ((NWConnection) -> Void)?
    public private(set) var port: NWEndpoint.Port?
    private let lock = NSLock()
    private var socket: SOCKET, closed = false

    public init(using parameters: NWParameters) throws {
        // Only this PC can reach it.
        guard winsock, case .hostPort(.ipv4(.loopback), _)? = parameters.requiredLocalEndpoint else { throw NWError.posix(WSAEINVAL) }
        socket = WinSDK.socket(AF_INET, SOCK_STREAM, IPPROTO_TCP.rawValue)
        guard socket != INVALID_SOCKET else { throw NWError.posix(WSAGetLastError()) }
    }
    deinit { cancel() }

    public func start(queue: DispatchQueue) {
        var alone: Int32 = 1
        // No other program may listen on the same port and get the code instead.
        withUnsafePointer(to: &alone) {
            $0.withMemoryRebound(to: CChar.self, capacity: 4) { _ = setsockopt(socket, SOL_SOCKET, ~SO_REUSEADDR, $0, 4) }
        }
        var address = sockaddr_in()
        address.sin_family = ADDRESS_FAMILY(AF_INET)
        address.sin_addr.S_un.S_addr = UInt32(0x7F00_0001).bigEndian
        var size = Int32(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(socket, $0, size) == 0 && listen(socket, 8) == 0 && getsockname(socket, $0, &size) == 0
            }
        }
        guard bound else {
            let error = WSAGetLastError()
            queue.async { self.stateUpdateHandler?(.failed(.posix(error))) }
            return
        }
        port = .init(rawValue: UInt16(bigEndian: address.sin_port))
        queue.async { self.stateUpdateHandler?(.ready) }
        let socket = socket
        Thread.detachNewThread { [weak self] in
            while true {
                let client = accept(socket, nil, nil)
                guard client != INVALID_SOCKET else { return }
                let connection = NWConnection(client)
                queue.async {
                    guard let self, let handler = self.newConnectionHandler else { connection.cancel(); return }
                    handler(connection)
                }
            }
        }
    }
    public func cancel() {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        closed = true
        closesocket(socket)
    }
}

public final class NWConnection: @unchecked Sendable {
    public enum SendCompletion { case contentProcessed((NWError?) -> Void) }
    private let socket: SOCKET
    private let work = DispatchQueue(label: "hover.connection"), writing = DispatchQueue(label: "hover.connection.write")
    private var queue = DispatchQueue.main
    private let lock = NSLock()
    private var closed = false
    init(_ socket: SOCKET) { self.socket = socket }
    deinit { cancel() }

    public func start(queue: DispatchQueue) { self.queue = queue }

    public func receive(minimumIncompleteLength: Int, maximumLength: Int, completion: @escaping (Data?, Any?, Bool, NWError?) -> Void) {
        work.async { [self] in
            var bytes = [CChar](repeating: 0, count: max(1, maximumLength))
            let n = recv(socket, &bytes, Int32(bytes.count), 0)
            let error = n < 0 ? NWError.posix(WSAGetLastError()) : nil
            let data = n > 0 ? bytes.withUnsafeBytes { Data($0.prefix(Int(n))) } : nil
            queue.async { completion(data, nil, n == 0, error) }
        }
    }
    public func send(content: Data, completion: SendCompletion) {
        writing.async { [self] in
            var sent = 0, error: NWError?
            content.withUnsafeBytes { raw in
                let base = raw.bindMemory(to: CChar.self).baseAddress
                while sent < raw.count {
                    let n = WinSDK.send(socket, base! + sent, Int32(raw.count - sent), 0)
                    if n <= 0 { error = .posix(WSAGetLastError()); break }
                    sent += Int(n)
                }
            }
            shutdown(socket, SD_SEND)
            queue.async { if case .contentProcessed(let done) = completion { done(error) } }
        }
    }
    public func cancel() {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        closed = true
        shutdown(socket, SD_BOTH)
        closesocket(socket)
    }
}

// MARK: addresses, as the Darwin module names them

// swift-format-ignore: TypeNamesShouldBeCapitalized
public typealias addrinfo = WinSDK.ADDRINFOA
// swift-format-ignore: TypeNamesShouldBeCapitalized
public typealias in_addr = WinSDK.in_addr
// swift-format-ignore: TypeNamesShouldBeCapitalized
public typealias in6_addr = WinSDK.in6_addr
// swift-format-ignore: TypeNamesShouldBeCapitalized
public typealias socklen_t = Int32
extension WinSDK.in_addr { public var s_addr: UInt32 { S_un.S_addr } }
public let AF_INET = WinSDK.AF_INET, AF_INET6 = WinSDK.AF_INET6, SOCK_STREAM = WinSDK.SOCK_STREAM
public let NI_MAXHOST = 1025, NI_NUMERICHOST = WinSDK.NI_NUMERICHOST

public func inet_pton(_ family: Int32, _ text: String, _ out: UnsafeMutableRawPointer) -> Int32 { WinSDK.inet_pton(family, text, out) }
public func getaddrinfo(
    _ host: String, _ service: String?, _ hints: UnsafePointer<addrinfo>?, _ out: UnsafeMutablePointer<UnsafeMutablePointer<addrinfo>?>
) -> Int32 { winsock ? WinSDK.getaddrinfo(host, service, hints, out) : -1 }
public func freeaddrinfo(_ list: UnsafeMutablePointer<addrinfo>?) { if let list { WinSDK.freeaddrinfo(list) } }
public func getnameinfo(
    _ address: UnsafePointer<sockaddr>?, _ size: Int, _ host: UnsafeMutablePointer<CChar>?, _ room: socklen_t, _ service: UnsafeMutablePointer<CChar>?,
    _ serviceRoom: socklen_t, _ flags: Int32
) -> Int32 { WinSDK.getnameinfo(address, Int32(size), host, DWORD(room), service, DWORD(serviceRoom), flags) }
