#if os(Linux)
    import Foundation

    /// The text of http.h and image.h: Linux's `wchar_t` holds a whole Unicode scalar where Windows' holds UTF-16. The shared files
    /// name this encoding where Windows names UTF-16.
    enum WideText {}

    extension String {
        func withCString<R>(encodedAs: WideText.Type, _ body: (UnsafePointer<wchar_t>) throws -> R) rethrows -> R {
            let scalars = unicodeScalars.map { wchar_t(bitPattern: $0.value) } + [0]
            return try scalars.withUnsafeBufferPointer { try body($0.baseAddress!) }
        }

        init(decodingCString text: UnsafePointer<wchar_t>, as: WideText.Type) {
            var scalars = String.UnicodeScalarView(), i = 0
            while text[i] != 0 {
                if let scalar = UnicodeScalar(UInt32(bitPattern: text[i])) { scalars.append(scalar) }
                i += 1
            }
            self = String(scalars)
        }
    }
#endif
