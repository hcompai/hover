#if os(Windows)
    import CHoverWin
    import Foundation

    /// One still from the PC's camera, sharp enough to read a drawing held up to it. The camera runs for about a second (exposure and
    /// focus settle), then stops.
    public enum Camera {
        public enum CameraError: Error, LocalizedError {
            case denied, noCamera, noFrame
            public var errorDescription: String? {
                switch self {
                case .denied: return "Hover may not use the camera (Settings › Privacy & security › Camera, “Let desktop apps access your camera”)."
                case .noCamera: return "No camera found."
                case .noFrame: return "The camera gave no picture. Another app may be using it."
                }
            }
        }

        public static func snapshot(maxWidth: Int = 1600, settle: TimeInterval = 0.9) async throws -> Data {
            guard hv_privacy_allows("webcam") else { throw CameraError.denied }
            let (status, picture) = await Task.detached { () -> (Int32, CGImage?) in
                var pixels: UnsafeMutablePointer<UInt8>?, width: Int32 = 0, height: Int32 = 0
                let status = hv_camera(settle, &pixels, &width, &height)
                guard status == 0, let pixels else { return (status, nil) }
                defer { hv_image_free(pixels) }
                return (0, CGImage.bgra(pixels, width: Int(width), height: Int(height)))
            }.value
            try Task.checkCancellation()
            if status == 1 { throw CameraError.denied }
            if status == 2 { throw CameraError.noCamera }
            guard let picture else { throw CameraError.noFrame }
            let small = picture.width > maxWidth ? picture.scaled(toWidth: maxWidth) : picture
            guard let jpeg = ScreenCapture.encodeJPEG(small) else { throw CameraError.noFrame }
            return jpeg
        }
    }
#endif
