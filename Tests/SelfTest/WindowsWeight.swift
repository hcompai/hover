#if os(Windows)
    import AppKit
    import Foundation
    import WinSDK
    @testable import DiveKit

    /// `SelfTest --weigh`: the memory and the handles each part keeps when it is used again and again on the desktop.
    func weigh() async -> Int32 {
        func held() -> (memory: Int, handles: Int) {
            var counters = PROCESS_MEMORY_COUNTERS_EX(), handles: DWORD = 0
            let size = DWORD(MemoryLayout<PROCESS_MEMORY_COUNTERS_EX>.size)
            withUnsafeMutablePointer(to: &counters) {
                _ = $0.withMemoryRebound(to: PROCESS_MEMORY_COUNTERS.self, capacity: 1) { K32GetProcessMemoryInfo(GetCurrentProcess(), $0, size) }
            }
            GetProcessHandleCount(GetCurrentProcess(), &handles)
            return (Int(counters.PrivateUsage), Int(handles))
        }
        var leaks: Int32 = 0
        func repeated(_ name: String, _ times: Int = 120, _ work: () async throws -> Void) async {
            do {
                // The first uses load what is kept for good.
                for _ in 0..<times / 2 { try await work() }
                let before = held()
                for _ in 0..<times { try await work() }
                let after = held(), each = (after.memory - before.memory) / times / 1024
                if each > 8 || after.handles - before.handles > times / 4 { leaks += 1 }
                print("\(name): \(each) KB each time, \(after.handles - before.handles) handles in \(times)")
            } catch { print("\(name): \(error)") }
        }
        guard let frame = try? await ScreenCapture.capture(display: Displays.working()), let image = FrameDiff.image(frame.jpeg) else {
            print("no capture"); return 1
        }
        await repeated("capture") { _ = try await ScreenCapture.capture(display: Displays.working()) }
        await repeated("read a JPEG") { _ = FrameDiff.image(frame.jpeg) }
        await repeated("write a JPEG") { _ = ScreenCapture.encodeJPEG(image) }
        await repeated("read the words", 200) { _ = ScreenText.read(frame.jpeg) }
        await repeated("hidden windows") { _ = HiddenWindows.look() }
        await repeated("apps by display") { _ = Displays.appsByDisplay() }
        if let front = NSWorkspace.shared.frontmostApplication {
            await repeated("controls of \(front.localizedName ?? "?")", 30) { _ = PageTable.read(pid: front.processIdentifier, seconds: 2) }
        }
        await repeated("a request nobody answers", 12) {
            var request = URLRequest(url: URL(string: "http://127.0.0.1:9/")!)
            request.timeoutInterval = 3
            _ = try? await URLSession.shared.data(for: request)
        }
        return leaks
    }
#endif
