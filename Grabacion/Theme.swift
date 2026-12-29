import SwiftUI

// Console channel strip: painted-metal panel, recessed meter wells, one lit label.
extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255
        )
    }

    static let panel = Color(hex: 0x23282A)
    static let well = Color(hex: 0x121617)
    static let padFill = Color(hex: 0x343B3E)
    static let ink = Color(hex: 0xEEF1EC)
    static let muted = Color(hex: 0xAAB3B1)
    static let stripLabel = Color(hex: 0xB9D8E6)
    static let stripInk = Color(hex: 0x14272F)
    static let levelGreen = Color(hex: 0x56C271)
    static let levelAmber = Color(hex: 0xF0B63C)
    static let levelRed = Color(hex: 0xFF5A4D)
}

struct PadStyle: ButtonStyle {
    enum Role { case normal, primary, record, stop }

    var role = Role.normal
    var fill = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let (back, front): (Color, Color) = switch role {
        case .normal: (.padFill, .ink)
        case .primary: (.stripLabel, .stripInk)
        case .record: (.levelRed, .well)
        case .stop: (.ink, .well)
        }
        configuration.label
            .font(.callout.weight(.semibold))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12)
            .frame(maxWidth: fill ? .infinity : nil, minHeight: 48)
            .foregroundStyle(isEnabled ? front : .muted)
            .background(isEnabled ? back : .padFill.opacity(0.6), in: .rect(cornerRadius: 6))
            .brightness(configuration.isPressed ? 0.1 : 0)
    }
}

extension ButtonStyle where Self == PadStyle {
    static func pad(_ role: PadStyle.Role = .normal, fill: Bool = false) -> PadStyle { PadStyle(role: role, fill: fill) }
}
