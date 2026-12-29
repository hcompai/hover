#if os(Linux)
    import Foundation

    // The names of the Network framework that the browser sign-in uses. Hover signs in nowhere on Linux: the listener never opens.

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

    public final class NWListener: @unchecked Sendable {
        public enum State { case setup, waiting(NWError), ready, failed(NWError), cancelled }
        public var stateUpdateHandler: ((State) -> Void)?
        public var newConnectionHandler: ((NWConnection) -> Void)?
        public let port: NWEndpoint.Port? = nil
        public init(using parameters: NWParameters) throws { throw NWError.posix(EOPNOTSUPP) }
        public func start(queue: DispatchQueue) {}
        public func cancel() {}
    }

    public final class NWConnection: @unchecked Sendable {
        public enum SendCompletion { case contentProcessed((NWError?) -> Void) }
        public func start(queue: DispatchQueue) {}
        public func receive(minimumIncompleteLength: Int, maximumLength: Int, completion: @escaping (Data?, Any?, Bool, NWError?) -> Void) {
            completion(nil, nil, true, nil)
        }
        public func send(content: Data, completion: SendCompletion) { if case .contentProcessed(let done) = completion { done(nil) } }
        public func cancel() {}
    }
#endif
