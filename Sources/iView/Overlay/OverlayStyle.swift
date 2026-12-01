import SwiftUI
import AppKit

/// Shared look for the overlay: a dark HUD material with readable, high-contrast text.
enum OV {
    static let accent = Color(red: 0.45, green: 0.72, blue: 1.0)
    static let sourced = Color(red: 0.50, green: 0.78, blue: 1.0)    // facts from your documents
    static let invented = Color(red: 1.0, green: 0.74, blue: 0.40)   // creatively filled-in details
    static let you = Color(red: 0.55, green: 0.90, blue: 0.60)
    static let them = Color(red: 0.95, green: 0.80, blue: 0.45)
    static let danger = Color(red: 1.0, green: 0.42, blue: 0.40)
    static let dim = Color.white.opacity(0.55)
    static let text = Color.white.opacity(0.95)
}

struct HUDBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        v.appearance = NSAppearance(named: .vibrantDark)
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

struct ChipButtonStyle: ButtonStyle {
    var tint: Color = .white
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 7).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(configuration.isPressed ? 0.22 : 0.10)))
    }
}

extension View {
    func chip(_ tint: Color = .white) -> some View { buttonStyle(ChipButtonStyle(tint: tint)) }
}
