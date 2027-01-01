import SwiftUI

extension Color {
    init(hex: UInt32) { self.init(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255) }
    static let ink = Color(hex: 0x0A0A0A), sheet = Color(hex: 0x141413), card = Color(hex: 0x1F1F1E), raised = Color(hex: 0x2A2A28), line = Color(hex: 0x34342F)
    static let paper = Color(hex: 0xF2F1EE), soft = Color(hex: 0xA9A8A2), faint = Color(hex: 0x8D8C86), iris = Color(hex: 0x9A5BEC),
        irisLight = Color(hex: 0xC2A0EE)
}

extension Font {
    static func hover(_ size: CGFloat, _ weight: Font.Weight = .medium) -> Font { .custom("PlusJakartaSans-Regular", size: size).weight(weight) }
}
