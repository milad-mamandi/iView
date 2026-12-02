import SwiftUI
import AppKit

/// Tooltips drawn inside the overlay.
///
/// The overlay floats at screen-saver level, above the windows macOS uses for `.help` tooltips,
/// so native tips appear behind it (and only after a long delay). Overlay controls use `.tip(_:)`
/// instead: the tip shows after a short pause, instantly when moving between controls, and is
/// drawn by `TipLayer` on top of the panel's content.
@MainActor @Observable
final class OverlayTips {
    /// The overlay has one tip layer, so one shared state.
    static let shared = OverlayTips()
    /// The coordinate space anchors are measured in: the overlay's root view.
    nonisolated static let space = "overlayTips"
    static let delay: Duration = .milliseconds(700)

    private(set) var text: String?
    private(set) var anchor: CGRect = .zero
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var hiddenAt = Date.distantPast

    func enter(_ text: String, at anchor: CGRect) {
        pending?.cancel()
        // Moving from one control to the next keeps tips flowing without another wait.
        if self.text != nil || Date().timeIntervalSince(hiddenAt) < 0.5 {
            show(text, at: anchor)
            return
        }
        pending = Task { [weak self] in
            try? await Task.sleep(for: Self.delay)
            guard !Task.isCancelled else { return }
            self?.show(text, at: anchor)
        }
    }

    func exit() {
        pending?.cancel()
        if text != nil { hiddenAt = Date() }
        text = nil
    }

    func show(_ text: String, at anchor: CGRect) {
        self.text = text
        self.anchor = anchor
    }
}

/// Draws the current tip under (or, near the bottom edge, above) its control, kept inside the panel.
struct TipLayer: View {
    @Local private var size: CGSize = .zero
    private let tips = OverlayTips.shared

    var body: some View {
        GeometryReader { geo in
            if let text = tips.text {
                let a = tips.anchor
                let x = min(max(8, a.midX - size.width / 2), max(8, geo.size.width - size.width - 8))
                let below = a.maxY + 6
                let y = below + size.height > geo.size.height - 6 ? a.minY - size.height - 6 : below
                Text(text)
                    .font(.system(size: 11))
                    .foregroundStyle(OV.text)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: min(280, geo.size.width - 16), alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color(white: 0.1).opacity(0.96))
                        .shadow(color: .black.opacity(0.4), radius: 6, y: 2))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(OV.hairline))
                    .fixedSize()
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
                    .opacity(size == .zero ? 0 : 1)
                    .offset(x: x, y: y)
                    .id(text)
            }
        }
        .ignoresSafeArea() // same origin as the overlay's root, where anchors are measured
        .allowsHitTesting(false)
    }
}

private struct TipModifier: ViewModifier {
    let text: String
    @Local private var frame: CGRect = .zero

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(OverlayTips.space)) } action: { frame = $0 }
            .onHoverAlways { inside in
                if inside { OverlayTips.shared.enter(text, at: frame) } else { OverlayTips.shared.exit() }
            }
            .accessibilityHint(text)
    }
}

/// Hover tracking that also works while another app is active (the overlay never takes focus),
/// without intercepting clicks.
private struct HoverTracker: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> TrackingView {
        let view = TrackingView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: TrackingView, context: Context) { view.onChange = onChange }

    final class TrackingView: NSView {
        var onChange: ((Bool) -> Void)?

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero,
                                           options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                           owner: self))
        }

        override func mouseEntered(with event: NSEvent) { onChange?(true) }
        override func mouseExited(with event: NSEvent) { onChange?(false) }
        override func hitTest(_ point: NSPoint) -> NSView? { nil } // clicks go to the control
    }
}

extension View {
    /// A tooltip for overlay controls (use `.help` in regular windows).
    func tip(_ text: String) -> some View { modifier(TipModifier(text: text)) }

    /// Like `onHover`, but also while iView isn't the active app.
    func onHoverAlways(_ action: @escaping (Bool) -> Void) -> some View {
        background(HoverTracker(onChange: action))
    }
}
