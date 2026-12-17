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

    /// Recessed areas (transcript, input): a faint fill and a hairline.
    static let well = Color.white.opacity(0.06)
    static let hairline = Color.white.opacity(0.09)
    /// Corner radius of the panel and of cards inside it.
    static let panelRadius: CGFloat = 16
    static let cardRadius: CGFloat = 10
    /// Height shared by every control in the overlay's bars.
    static let controlHeight: CGFloat = 24
}

/// HUD glass backdrop whose opacity scales independently of foreground text contrast.
struct HUDBackground: View {
    var opacity: Double = 0.92

    var body: some View {
        let clamped = min(1.0, max(0.35, opacity))
        ZStack {
            HUDVisualEffectView()
                .opacity(clamped)
            Color.black.opacity(0.18 + 0.34 * clamped)
        }
    }
}

private struct HUDVisualEffectView: NSViewRepresentable {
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

/// Capsule text button. `prominent` fills it with the tint, for the one main action in a bar.
struct ChipButtonStyle: ButtonStyle {
    var tint: Color = OV.text
    var prominent = false
    func makeBody(configuration: Configuration) -> some View {
        ChipBody(label: configuration.label, pressed: configuration.isPressed, tint: tint, prominent: prominent)
    }
}

private struct ChipBody<Label: View>: View {
    let label: Label
    let pressed: Bool
    let tint: Color
    let prominent: Bool
    @Local private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        label
            .font(.system(size: 11.5, weight: prominent ? .semibold : .medium))
            .lineLimit(1)
            .foregroundStyle(prominent ? Color.black.opacity(0.82) : tint)
            .padding(.horizontal, 9)
            .frame(height: OV.controlHeight)
            .background(Capsule(style: .continuous).fill(fill))
            .contentShape(Capsule(style: .continuous))
            .opacity(enabled ? 1 : 0.4)
            .onHoverAlways { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }

    private var fill: Color {
        if prominent { return tint.opacity(pressed ? 0.7 : hovering ? 1 : 0.88) }
        return Color.white.opacity(pressed ? 0.2 : hovering ? 0.14 : 0.08)
    }
}

/// Square icon button with a hover highlight, for the overlay's tool buttons.
struct IconButtonStyle: ButtonStyle {
    var tint: Color = OV.text
    var active = false
    func makeBody(configuration: Configuration) -> some View {
        IconBody(label: configuration.label, pressed: configuration.isPressed, tint: tint, active: active)
    }
}

private struct IconBody<Label: View>: View {
    let label: Label
    let pressed: Bool
    let tint: Color
    let active: Bool
    @Local private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        label
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(active ? OV.accent : tint)
            .frame(width: 26, height: OV.controlHeight)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(fill))
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.35)
            .onHoverAlways { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }

    private var fill: Color {
        if active { return OV.accent.opacity(pressed ? 0.3 : 0.2) }
        return Color.white.opacity(pressed ? 0.2 : hovering ? 0.12 : 0)
    }
}

/// Segmented tab button for the overlay section switcher (`Local facts` | `Introduction` | `Answer`),
/// visually distinct from the primary blue CTA chip.
struct SegmentTabStyle: ButtonStyle {
    var selected: Bool
    func makeBody(configuration: Configuration) -> some View {
        SegmentTabBody(label: configuration.label, pressed: configuration.isPressed, selected: selected)
    }
}

private struct SegmentTabBody<Label: View>: View {
    let label: Label
    let pressed: Bool
    let selected: Bool
    @Local private var hovering = false

    var body: some View {
        label
            .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
            .lineLimit(1)
            .foregroundStyle(selected ? OV.text : OV.dim)
            .padding(.horizontal, 10)
            .frame(height: OV.controlHeight - 2)
            .background(RoundedRectangle(cornerRadius: 6.5, style: .continuous).fill(fill))
            .overlay(RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                .strokeBorder(selected ? Color.white.opacity(0.16) : .clear, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
            .onHoverAlways { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }

    private var fill: Color {
        if selected { return Color.white.opacity(pressed ? 0.22 : 0.15) }
        return Color.white.opacity(pressed ? 0.12 : hovering ? 0.08 : 0)
    }
}

extension View {
    func chip(_ tint: Color = OV.text, prominent: Bool = false) -> some View {
        buttonStyle(ChipButtonStyle(tint: tint, prominent: prominent))
    }

    func segmentTab(selected: Bool) -> some View {
        buttonStyle(SegmentTabStyle(selected: selected))
    }

    func iconButton(_ tint: Color = OV.text, active: Bool = false) -> some View {
        buttonStyle(IconButtonStyle(tint: tint, active: active))
    }

    /// A menu drawn as a chip (Menu ignores button styles unless it uses the button menu style).
    func chipMenu(_ tint: Color = OV.text) -> some View {
        menuStyle(.button).buttonStyle(ChipButtonStyle(tint: tint)).menuIndicator(.hidden).fixedSize()
    }

    /// A small uppercase label, e.g. "SAY FIRST".
    func overlayEyebrow(_ color: Color = OV.accent) -> some View {
        font(.system(size: 9.5, weight: .bold)).kerning(0.6).foregroundStyle(color)
    }

    /// Enables text selection only when `enabled` is true (e.g., suppressed during live sessions to avoid I-beam cursor leaks).
    @ViewBuilder
    func textSelectionIf(_ enabled: Bool) -> some View {
        if enabled {
            textSelection(.enabled)
        } else {
            textSelection(.disabled)
        }
    }
}
