import Foundation
import MacCompat
import WinSDK

private func ms(_ work: () throws -> Void) rethrows -> Double {
    let t = ProcessInfo.processInfo.systemUptime
    try work()
    return ((ProcessInfo.processInfo.systemUptime - t) * 1000).rounded()
}

private func save(_ image: CGImage, _ name: String) {
    try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "C:\\desk\\\(name).png"))
}

private func lines(_ image: CGImage) throws -> [String] {
    let r = VNRecognizeTextRequest()
    try VNImageRequestHandler(cgImage: image).perform([r])
    return (r.results ?? []).compactMap { $0.topCandidates(1).first?.string }
}

private final class Ear: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let lock = NSLock()
    var pictures = 0, dirty: [CGRect] = []
    func stream(_ s: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of type: SCStreamOutputType) {
        let info = (CMSampleBufferGetSampleAttachmentsArray(b, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first
        lock.withLock {
            pictures += 1
            dirty += (info?[.dirtyRects] as? [NSDictionary])?.compactMap { CGRect(dictionaryRepresentation: $0 as! CFDictionary) } ?? []
        }
    }
    func stream(_ s: SCStream, didStopWithError error: Error) {}
}

/// `app`: Notepad, open and holding `words`.
@MainActor func screenChecks(_ app: NSRunningApplication, words: String) async throws {
    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    let display = content.displays.first { $0.displayID == CGMainDisplayID() }!
    guard let window = content.windows.first(where: { $0.owningApplication?.processID == app.processIdentifier && $0.windowLayer == 0 && $0.frame.width > 200 })
    else { return check(false, "Notepad has a window to capture") }
    let config = SCStreamConfiguration()
    (config.width, config.height) = (display.width, display.height)
    config.showsCursor = false
    let all = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
    let screen = try await SCScreenshotManager.captureImage(contentFilter: all, configuration: config)
    save(screen, "screen")
    let read = try lines(screen).joined(separator: "\n")
    check(read.contains(words), "the words are read on the screenshot")

    // Something clear and as large as the display is over everything, as Hover's own layer is: it covers nothing.
    let overlay = "STATIC".withCString(encodedAs: UTF16.self) {
        CreateWindowExW(
            DWORD(WS_EX_NOREDIRECTIONBITMAP | WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE), $0, nil, DWORD(WS_POPUP) | DWORD(WS_VISIBLE), 0, 0,
            Int32(display.width), Int32(display.height), nil, nil, nil, nil)
    }
    defer { DestroyWindow(overlay) }
    check(overlay.map(DesktopWindow.isOpaque) == false, "a window that draws its own transparency is no cover")

    // Hidden, by window and by app: its words are nowhere, the rest is there.
    for (name, filter) in [
        ("window", SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [window])),
        ("app", SCContentFilter(display: display, excludingApplications: [window.owningApplication!], exceptingWindows: [])),
    ] {
        let without = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        save(without, "hidden-\(name)")
        let left = try lines(without).joined(separator: "\n")
        check(!left.contains(words) && !left.contains("Notepad"), "a hidden \(name) is not in the picture")
        let here = window.frame.insetBy(dx: 4, dy: 4).intersection(display.frame)
        let part = without.cropping(to: here)!,
            c = CGContext(
                data: nil, width: part.width, height: part.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
        c.draw(part, in: CGRect(x: 0, y: 0, width: part.width, height: part.height))
        let p = c.data!.assumingMemoryBound(to: UInt8.self)
        check((0..<part.width * part.height).allSatisfy { p[$0] == p[0] }, "not one pixel of it")
    }

    // On its own, under another window.
    (config.width, config.height) = (Int(window.frame.width), Int(window.frame.height))
    let alone = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: config)
    save(alone, "alone")
    check(try lines(alone).joined(separator: "\n").contains(words), "a window is captured on its own")

    // Live.
    (config.width, config.height) = (display.width, display.height)
    config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
    let ear = Ear(), stream = SCStream(filter: all, configuration: config, delegate: ear)
    try stream.addStreamOutput(ear, type: .screen, sampleHandlerQueue: DispatchQueue(label: "ear"))
    try await stream.startCapture()
    try await Task.sleep(nanoseconds: 1_000_000_000)
    ear.lock.withLock {
        ear.pictures = 0; ear.dirty = []
    }
    for _ in 0..<5 { key(0x07, true); key(0x07, false); try await Task.sleep(nanoseconds: 150_000_000) }  // x
    try await Task.sleep(nanoseconds: 300_000_000)
    let (count, dirty) = ear.lock.withLock { (ear.pictures, ear.dirty) }
    check(count >= 4, "each change gives a picture: \(count)")
    check(!dirty.isEmpty && dirty.allSatisfy { window.frame.insetBy(dx: -20, dy: -20).intersects($0) }, "and says where: \(dirty.prefix(3))")
    try await stream.stopCapture()

    // Codecs.
    let jpeg = NSBitmapImageRep(cgImage: screen).representation(using: .jpeg, properties: [.compressionFactor: 0.72])!
    let back = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(jpeg, nil)!, 0, nil)
    check(back?.width == screen.width && back?.height == screen.height, "a JPEG is read back: \(jpeg.count / 1024) KB")
    let small = CGImageSourceCreateThumbnailAtIndex(CGImageSourceCreateWithData(jpeg, nil)!, 0, [kCGImageSourceThumbnailMaxPixelSize: 256])
    check(small?.width == 256, "and made smaller")
    check(CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(Data("not a picture".utf8), nil)!, 0, nil) == nil, "what is no picture is refused")
    print(
        "  capture \(try ms { try SCScreenshotManager.shootForTest(all, config) }) ms, encode \(ms { _ = NSBitmapImageRep(cgImage: screen).representation(using: .jpeg, properties: [:]) }) ms, read \(try ms { _ = try lines(screen) }) ms"
    )
}

func languageChecks() {
    for (code, text) in [
        ("en", "Place the order for this lamp?"), ("fr", "Voulez-vous passer la commande ?"), ("de", "Soll ich die Bestellung jetzt aufgeben?"),
        ("es", "¿Quieres que haga el pedido ahora?"), ("it", "Vuoi che invii questo messaggio?"), ("pt", "Você quer que eu faça o pedido?"),
        ("nl", "Zal ik deze bestelling nu plaatsen?"), ("pl", "Czy mam złożyć to zamówienie?"), ("sv", "Ska jag skicka det här meddelandet?"),
        ("fi", "Haluatko että lähetän tämän viestin?"), ("ja", "この注文を確定しますか"), ("ko", "이 주문을 할까요"), ("ar", "هل تريد إرسال هذه الرسالة"),
        ("hi", "क्या मैं यह संदेश भेजूं"), ("fr", "ouvre mes mails et réponds à Julie"), ("en", "open my mail and reply to Julie"),
    ] {
        let r = NLLanguageRecognizer()
        r.processString(text)
        check(
            r.dominantLanguage?.rawValue == code,
            "“\(text)” is \(code): \(r.languageHypotheses(withMaximum: 2).map { "\($0.key.rawValue) \(Int($0.value * 100))%" })")
    }
}
