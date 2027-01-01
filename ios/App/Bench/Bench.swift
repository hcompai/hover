import UIKit
import XCTest

/// The hands of Hover in the simulator: serves the screen and the gestures on 127.0.0.1:8765 until the run is stopped.
/// One request per connection: a JSON line, answered with bytes.
final class Bench: XCTestCase {
    override func setUp() { continueAfterFailure = true }

    @MainActor func testServe() throws {
        let server = socket(AF_INET, SOCK_STREAM, 0)
        var on: Int32 = 1; setsockopt(server, SOL_SOCKET, SO_REUSEADDR, &on, 4)
        var address = sockaddr_in()
        address.sin_len = 16; address.sin_family = sa_family_t(AF_INET); address.sin_port = UInt16(8765).bigEndian;
        address.sin_addr.s_addr = UInt32(0x7F00_0001).bigEndian
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(server, $0, 16) } }
        XCTAssertEqual(bound, 0); listen(server, 8)
        while true {
            let client = accept(server, nil, nil)
            guard client >= 0 else { continue }
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
            var line = Data(), byte: UInt8 = 0
            while read(client, &byte, 1) == 1, byte != 10 { line.append(byte) }
            let reply = autoreleasepool { () -> Data in
                guard let ask = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return Data("error: bad request".utf8) }
                do { return try act(ask) } catch { return Data("error: \(error)".utf8) }
            }
            reply.withUnsafeBytes { raw in
                var sent = 0
                while sent < raw.count { let n = write(client, raw.baseAddress! + sent, raw.count - sent); if n <= 0 { break }; sent += n }
            }
            close(client)
        }
    }

    @MainActor private func act(_ a: [String: Any]) throws -> Data {
        let size = UIScreen.main.bounds.size
        func point(_ x: String, _ y: String) -> CGPoint { CGPoint(x: (a[x] as? Double ?? 0) * size.width, y: (a[y] as? Double ?? 0) * size.height) }
        switch a["do"] as? String {
        case "screen": return XCUIScreen.main.screenshot().image.jpegData(compressionQuality: 0.85)!
        case "touch": try Finger.from(point("x", "y"), to: point("toX", "toY"), hold: a["hold"] as? Double ?? 0.06, move: a["move"] as? Double ?? 0)
        case "type": try Finger.type(a["text"] as? String ?? "", replacing: a["all"] as? Bool ?? false)
        case "home": XCUIDevice.shared.press(.home)
        default: return Data("error: unknown".utf8)
        }
        return Data("ok".utf8)
    }
}
