import SwiftUI

/// A key combination drawn as keycaps, like the shortcuts in Apple's menus and help.
struct KeyCaps: View {
    let display: String
    var size: CGFloat = 11

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(KeyCaps.split(display).enumerated()), id: \.offset) { _, key in
                Text(key)
                    .font(.system(size: size, weight: .medium, design: .rounded))
                    .frame(minWidth: size + 7)
                    .padding(.horizontal, 3)
                    .padding(.vertical, 1.5)
                    .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(.quaternary))
                    .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(.quaternary, lineWidth: 0.5))
            }
        }
        .accessibilityLabel(display)
    }

    /// "⇧⌘A" → ["⇧", "⌘", "A"]: one cap per modifier symbol, the rest as the key.
    static func split(_ display: String) -> [String] {
        let modifiers: Set<Character> = ["⌃", "⌥", "⇧", "⌘"]
        var caps: [String] = []
        var key = ""
        for c in display {
            if modifiers.contains(c) && key.isEmpty { caps.append(String(c)) } else { key.append(c) }
        }
        if !key.isEmpty { caps.append(key) }
        return caps
    }
}

/// A one-click section switcher for a window's content (replaces `TabView`, whose tabs
/// collapse into an overflow menu when they don't fit).
struct SectionTabs<Item: Hashable & Identifiable>: View {
    let items: [Item]
    @Binding var selection: Item
    let title: (Item) -> String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            picker
            ScrollView(.horizontal, showsIndicators: false) {
                picker
            }
        }
    }

    private var picker: some View {
        Picker("Section", selection: $selection) {
            ForEach(items) { Text(title($0)).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }
}

/// The large icon, title and summary at the top of a settings pane, as in System Settings.
struct PaneHeader: View {
    let symbol: String
    let tint: Color
    let title: String
    let summary: String

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            SettingsIcon(symbol: symbol, tint: tint, size: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.title3.weight(.semibold))
                Text(summary).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }
}

/// White glyph on a colored rounded square, the System Settings sidebar style.
struct SettingsIcon: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 22

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous).fill(tint.gradient))
    }
}

/// A status line under a setting: a colored symbol and a short message.
struct StatusLine: View {
    enum Kind { case progress, ok, warning, failure, neutral }
    let kind: Kind
    let text: String

    var body: some View {
        HStack(spacing: 5) {
            switch kind {
            case .progress: ProgressView().controlSize(.mini)
            case .ok: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            case .warning: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            case .failure: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
            case .neutral: Image(systemName: "circle.dashed").foregroundStyle(.secondary)
            }
            Text(text).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled).help(text)
        }
        .font(.caption)
    }
}

/// Sidebar text in fixed label colors instead of the sidebar's vibrant styles, which can draw
/// dark-on-dark in iView's windows. White on a selected row.
struct SidebarText: ViewModifier {
    var secondary = false
    @Environment(\.backgroundProminence) private var prominence

    func body(content: Content) -> some View {
        content.foregroundStyle(prominence == .increased
                                ? Color.white
                                : Color(nsColor: secondary ? .secondaryLabelColor : .labelColor))
    }
}

extension View {
    func sidebarText(secondary: Bool = false) -> some View { modifier(SidebarText(secondary: secondary)) }
}

/// A multi-line text field that looks like the system's: framed, padded, with a focus ring and a
/// placeholder that sits exactly where typing starts (`TextEditor` has neither frame nor prompt).
struct TextArea: View {
    @Binding var text: String
    var placeholder = ""
    var fontSize: CGFloat = 12
    var minHeight: CGFloat = 70
    var maxHeight: CGFloat?
    @FocusState private var focused: Bool

    /// Space between the frame and the text view.
    private static let inset = EdgeInsets(top: 6, leading: 3, bottom: 6, trailing: 3)
    /// AppKit draws text this far in from the text view's leading edge (`lineFragmentPadding`).
    private static let linePadding: CGFloat = 5

    var body: some View {
        TextEditor(text: $text)
            .font(.system(size: fontSize))
            .scrollContentBackground(.hidden)
            .focused($focused)
            .padding(Self.inset)
            .overlay(alignment: .topLeading) {
                if text.isEmpty && !placeholder.isEmpty {
                    Text(placeholder)
                        .font(.system(size: fontSize))
                        .foregroundStyle(.tertiary)
                        .padding(.top, Self.inset.top)
                        .padding(.leading, Self.inset.leading + Self.linePadding)
                        .padding(.trailing, Self.inset.trailing + Self.linePadding)
                        .allowsHitTesting(false)
                }
            }
            .frame(minHeight: minHeight, maxHeight: maxHeight)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(focused ? Color.accentColor.opacity(0.8) : Color.secondary.opacity(0.28), lineWidth: focused ? 2 : 1))
            .animation(.easeOut(duration: 0.12), value: focused)
    }
}

/// What an empty section shows instead of a blank area: what belongs here and how to add it.
struct EmptySection<Actions: View>: View {
    let symbol: String
    let title: String
    let message: String
    @ViewBuilder var actions: Actions

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            Text(message)
        } actions: {
            actions
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Shows active overlay notices inside management windows when the overlay is hidden.
struct WindowNoticeBanner: View {
    @Environment(AppState.self) private var state

    var body: some View {
        if let notice = state.notice, state.overlayHidden || notice.kind != .info {
            HStack(spacing: 8) {
                Image(systemName: icon(for: notice.kind))
                    .foregroundStyle(color(for: notice.kind))
                Text(notice.text)
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button { state.notice = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Dismiss notice")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(color(for: notice.kind).opacity(0.12))
            .overlay(alignment: .bottom) { Divider() }
        }
    }

    private func icon(for kind: NoticeKind) -> String {
        switch kind {
        case .info: "info.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .error: "xmark.octagon.fill"
        }
    }

    private func color(for kind: NoticeKind) -> Color {
        switch kind {
        case .info: .accentColor
        case .warning: .orange
        case .error: .red
        }
    }
}
