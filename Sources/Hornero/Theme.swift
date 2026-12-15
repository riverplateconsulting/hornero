import AppKit
import CoreText

/// The "Paper" style: paper #f3efe6, card #fffdf8,
/// ink #1d1b17, accents orange #d9480f and blue #1f6feb; Fraunces for display, Inter for body.
enum Theme {
    static let paper = NSColor(hex: 0xF3EFE6)
    static let card = NSColor(hex: 0xFFFDF8)
    static let ink = NSColor(hex: 0x1D1B17)
    static let orange = NSColor(hex: 0xD9480F)
    static let blue = NSColor(hex: 0x1F6FEB)
    static let muted = NSColor(hex: 0x6B6458)
    static let fresh = NSColor(hex: 0x1D1B17, alpha: 0.42)
    static let hairline = NSColor(hex: 0x1D1B17, alpha: 0.14)
    static let calm = NSColor(hex: 0x8A5A3C) // error accent: earthy, not alarm red

    private static var registered = false

    /// Registers the bundled Inter and Fraunces (OFL 1.1) for this process only.
    static func registerFonts() {
        guard !registered else { return }
        registered = true
        var dirs: [URL] = []
        if let r = Bundle.main.resourceURL { dirs.append(r.appendingPathComponent("fonts")) }
        // dev runs from the package folder
        let exe = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        dirs.append(exe.deletingLastPathComponent().appendingPathComponent("../../../Resources/fonts").standardized)
        dirs.append(URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources/fonts"))
        for d in dirs {
            for name in ["Inter.ttf", "Fraunces.ttf"] {
                let u = d.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: u.path) {
                    CTFontManagerRegisterFontsForURL(u as CFURL, .process, nil)
                }
            }
        }
    }

    static func inter(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        registerFonts()
        let name: String
        switch weight {
        case .medium: name = "Inter-Regular_Medium"
        case .semibold: name = "Inter-Regular_SemiBold"
        case .bold: name = "Inter-Regular_Bold"
        default: name = "Inter-Regular"
        }
        return NSFont(name: name, size: size) ?? .systemFont(ofSize: size, weight: weight)
    }

    static func fraunces(_ size: CGFloat, _ weight: NSFont.Weight = .semibold) -> NSFont {
        registerFonts()
        let name = weight == .bold ? "Fraunces-Bold" : (weight == .regular ? "Fraunces-Regular" : "Fraunces-SemiBold")
        return NSFont(name: name, size: size) ?? .systemFont(ofSize: size, weight: weight)
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}
