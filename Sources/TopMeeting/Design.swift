import SwiftUI

/// Shared semantic colours for the meeting workspace, settings and listening panel.
enum MeetingStyle {
    @MainActor static func applyAppearance() {
        // Set this before any window is created so native menus, fields and the HUD inherit it.
        NSApplication.shared.appearance = NSAppearance(named: .aqua)
    }

    private static func color(_ rgb: Int) -> Color {
        Color(.sRGB, red: Double((rgb >> 16) & 255) / 255,
              green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }

    static let ink = color(0x172033)
    static let detail = color(0x566174)
    static let accent = color(0x315BD7)
    static let surface = color(0xF9FAFE)
    static let canvas = color(0xF1F4F7)
    static let sidebar = color(0xE9EDF5)
    static let selected = color(0xE5ECFF)
    static let border = color(0xD6DBE8)
    static let warning = color(0x966022)
    static let chrome = color(0xEFF2FA)
    static let gutter: CGFloat = 24
    static let bodyText: CGFloat = 14
    static let panelTitle = Font.system(size: 17, weight: .semibold)
    static let metadata = Font.system(size: 11, weight: .medium)
    private static let people = [accent, color(0x5B4EB0), color(0x6848AA), color(0x395C9E), color(0x426A81)]

    static func personColor(_ identity: String) -> Color {
        let index = identity.unicodeScalars.reduce(0) { ($0 + Int($1.value)) % people.count }
        return people[index]
    }

}

struct MeetingBadge: View {
    let title: String
    var symbol: String = "circle.fill"
    var tint: Color = MeetingStyle.accent
    var body: some View {
        Label(L10n.tr(title), systemImage: symbol)
            .font(MeetingStyle.metadata).foregroundStyle(tint)
    }
}

struct MeetingCard: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(14).background(MeetingStyle.surface, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(MeetingStyle.border))
    }
}

struct MeetingPrimaryButtonStyle: ButtonStyle {
    var tint: Color = MeetingStyle.accent
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white).padding(.horizontal, 15).frame(minHeight: 35)
            .background(tint, in: RoundedRectangle(cornerRadius: 8))
            .brightness(configuration.isPressed ? -0.08 : 0)
            .opacity(enabled ? 1 : 0.5)
            .contentShape(RoundedRectangle(cornerRadius: 8))
    }
}

struct MeetingSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12, weight: .semibold))
            .foregroundStyle(MeetingStyle.ink).padding(.horizontal, 11).frame(minHeight: 30)
            .background(configuration.isPressed ? MeetingStyle.selected : MeetingStyle.surface, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(MeetingStyle.border))
            .opacity(enabled ? 1 : 0.5).contentShape(Rectangle())
    }
}

struct MeetingEmptyState: View {
    let symbol: String
    let title: String
    let detail: String
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 23, weight: .regular))
                .foregroundStyle(MeetingStyle.accent).frame(width: 54, height: 54)
                .background(MeetingStyle.selected, in: RoundedRectangle(cornerRadius: 16))
                .accessibilityHidden(true)
            Text(L10n.tr(title)).font(.system(size: 17, weight: .semibold)).foregroundStyle(MeetingStyle.ink)
            Text(L10n.tr(detail)).font(.system(size: 12)).foregroundStyle(MeetingStyle.detail)
                .multilineTextAlignment(.center).lineSpacing(3).frame(maxWidth: 235)
        }.padding(20).frame(maxWidth: .infinity)
    }
}

struct MeetingAvatar: View {
    let name: String
    let identity: String
    var size: CGFloat = 28
    var body: some View {
        let tint = MeetingStyle.personColor(identity)
        Group {
            if name.hasPrefix("说话人") || name == "未标记" || name == "未知说话人" || name == "说话人待确认" {
                Image(systemName: "person")
            } else {
                Text(String(name.prefix(1)))
            }
        }.font(.system(size: size * 0.46, weight: .semibold)).foregroundStyle(tint)
            .frame(width: size, height: size).background(tint.opacity(0.12), in: Circle())
            .accessibilityHidden(true)
    }
}

struct MeetingQuietButtonStyle: ButtonStyle {
    var selected = false
    func makeBody(configuration: Configuration) -> some View {
        Surface(label:configuration.label,pressed:configuration.isPressed,selected:selected)
    }
    private struct Surface<Content:View>: View {
        let label:Content
        let pressed:Bool
        let selected:Bool
        @Environment(\.isEnabled) private var enabled
        @ViewState private var hovered = false
        var body: some View {
            label.foregroundStyle(selected ? MeetingStyle.accent : MeetingStyle.ink)
                .background(pressed ? MeetingStyle.accent.opacity(0.15) : hovered && enabled ? MeetingStyle.accent.opacity(0.07) : selected ? MeetingStyle.selected : Color.clear,
                            in:RoundedRectangle(cornerRadius:7))
                .contentShape(RoundedRectangle(cornerRadius:7))
                .opacity(enabled ? 1 : 0.48).onHover { hovered = $0 }
        }
    }
}
