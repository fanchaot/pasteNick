import SwiftUI

enum AppInfo {
    static let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "PasteNick"
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
}

enum AppTheme: String, CaseIterable, Identifiable {
    case monochrome, green, blue, violet, red, orange, yellow, olive, cyan, magenta, pink, brown, gray

    static let storageKey = "accentTheme"
    static let initial = Self.green

    var id: Self { self }
    var name: String { preset.name }
    var swatch: Color { rgb() }

    func accent(for scheme: ColorScheme) -> Color {
        if self == .monochrome {
            return scheme == .dark ? .white : .black
        }
        // Darken bright presets for readable labels on the light panel.
        return scheme == .dark ? rgb(scale: 0.70, offset: 0.30) : rgb(scale: 0.60)
    }

    private var preset: (name: String, hex: UInt32) {
        switch self {
        case .monochrome: ("黑白", 0x101010)
        case .green: ("青翠", 0x39B436)
        case .blue: ("天蓝", 0x0784FA)
        case .violet: ("姹紫", 0x803DDC)
        case .red: ("嫣红", 0xE6423A)
        case .orange: ("桔橙", 0xFB781D)
        case .yellow: ("明黄", 0xFFB900)
        case .olive: ("橄榄", 0x8EC63F)
        case .cyan: ("湖蓝", 0x32BAEE)
        case .magenta: ("木槿", 0xB63BC7)
        case .pink: ("桃粉", 0xE33290)
        case .brown: ("棕褐", 0xA6683E)
        case .gray: ("烟灰", 0x899DA7)
        }
    }

    private func rgb(scale: Double = 1, offset: Double = 0) -> Color {
        let hex = preset.hex
        func component(_ shift: UInt32) -> Double {
            Double((hex >> shift) & 0xFF) / 255 * scale + offset
        }
        return Color(red: component(16), green: component(8), blue: component(0))
    }
}
