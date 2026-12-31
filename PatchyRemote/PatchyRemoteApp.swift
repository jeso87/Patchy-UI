import PatchyRemoteKit
import SwiftUI
import UIKit

@main
struct PatchyRemoteApp: App {
    @State private var store = RemoteStore()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .tint(RemoteTheme.accent)
                .onAppear {
                    store.setActive(scenePhase == .active)
                    store.entitlement.start()
                }
                .unlockSheet(store.entitlement)
                .onChange(of: scenePhase) { _, phase in
                    // Background keeps the connection briefly; only a real background ends it.
                    if phase == .active { store.setActive(true) } else if phase == .background { store.setActive(false) }
                }
        }
    }
}

/// Patchy UI's palette (PatchyUI/Theme.swift), light and dark: native, warm, with one amber accent.
/// The backgrounds behind and around rows are the phone's own, derived from the Mac's surfaces:
/// a warm near-black in dark mode, the Mac's light warm greys in light mode.
enum RemoteTheme {
    static let accent = Color(light: 0xB85207, dark: 0xE38231)
    static let onAccent = Color(light: 0xFFFFFF, dark: 0x1D1206)
    static let link = Color(light: 0xAA4600, dark: 0xF19A4B)
    static let accentSoft = Color(light: 0xFFE6D0, dark: 0x4D2C15)

    static let green = Color(light: 0x2D8949, dark: 0x4EB068)
    static let warning = Color(light: 0xF0BB3B, dark: 0xF0BB3B)
    static let onWarning = Color(light: 0x2A2000, dark: 0x2A2000)
    static let red = Color(light: 0xC9302D, dark: 0xEC5B57)
    static let redText = Color(light: 0xB32322, dark: 0xFA8880)
    static let grey = Color(light: 0xB3ADA6, dark: 0x5F5953)

    static let secondaryText = Color(light: 0x6F6A64, dark: 0xA39D96)
    /// Primary text that stays dark (light) on a selected sidebar row, where `.primary` turns white.
    static let primaryText = Color(light: 0x1F1B18, dark: 0xF4F1EE)
    static let bodyText = Color(light: 0x5F5A54, dark: 0xB3ADA6)

    static let cardBackground = Color(light: 0xF8F6F4, dark: 0x252220)
    static let cardBorder = Color(light: 0xE6E2DD, dark: 0x36322E)
    static let fieldBackground = Color(light: 0xFFFFFF, dark: 0x24211E)
    static let wellBackground = Color(light: 0xF3F1EE, dark: 0x2B2825)
    static let sheetCard = Color(light: 0xFFFFFF, dark: 0x33302C)
    static let logBackground = Color(light: 0xFBFAF8, dark: 0x181614)
    static let realTagBackground = Color(light: 0xFEEDC9, dark: 0x48340E)
    static let realTagText = Color(light: 0x6C4302, dark: 0xF6D389)
    static let warningBox = Color(light: 0xFEF4DF, dark: 0x31240E)

    /// A secondary control's fill and edge: a step off the row in both modes, so buttons read as buttons.
    static let control = Color(light: 0xF3F1EE, dark: 0x37332F)
    static let controlBorder = Color(light: 0xD6D1CB, dark: 0x4A4540)

    /// Behind grouped lists and screens.
    static let background = Color(light: 0xEFECE8, dark: 0x1C1A18)
    /// A row or card in a grouped list.
    static let row = Color(light: 0xFFFFFF, dark: 0x282522)
    /// The iPad sidebar, a step away from the detail column.
    static let sidebar = Color(light: 0xE8E4DF, dark: 0x171513)
    /// Sheets sit above the screen, so they're a step lighter in dark mode.
    static let sheetBackground = Color(light: 0xEFECE8, dark: 0x22201D)
    static let sheetRow = Color(light: 0xFFFFFF, dark: 0x302D29)
}

extension Color {
    init(light: UInt32, dark: UInt32) {
        self.init(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }
}

extension View {
    /// A grouped list or form on the warm background, for a screen (or, with `sheet`, a sheet).
    func themedList(sheet: Bool = false) -> some View {
        scrollContentBackground(.hidden)
            .background(sheet ? RemoteTheme.sheetBackground : RemoteTheme.background)
            // Sheets hold the text fields. A drag puts the keyboard away, as in Settings, and the room
            // below the last footer keeps it readable above the keyboard rather than flush against it.
            .scrollDismissesKeyboard(.interactively)
            .contentMargins(.bottom, sheet ? 40 : 0, for: .scrollContent)
    }
}

/// A filled circle with a mark, like the Mac's health glyphs.
struct HealthGlyph: View {
    enum Kind { case ok, warning, error, off }
    var kind: Kind
    var size: CGFloat = 16

    init(_ health: RemoteSite.Health, size: CGFloat = 16) {
        self.size = size
        switch health {
        case .ok: kind = .ok
        case .warning: kind = .warning
        case .error: kind = .error
        }
    }

    init(kind: Kind, size: CGFloat = 16) {
        self.kind = kind
        self.size = size
    }

    var body: some View {
        let (fill, symbol): (Color, String) = switch kind {
        case .ok: (RemoteTheme.green, "checkmark")
        case .warning: (RemoteTheme.warning, "exclamationmark")
        case .error: (RemoteTheme.red, "xmark")
        case .off: (RemoteTheme.grey, "minus")
        }
        // Drawn in a Canvas, so nothing of it reaches VoiceOver: its row says the status in words. An
        // SF Symbol view here was exposed on its own ("checkmark", read as "Selected") even when hidden.
        let mark = kind == .warning ? RemoteTheme.onWarning : Color.white
        Canvas { context, canvasSize in
            let rect = CGRect(origin: .zero, size: canvasSize)
            context.fill(Path(ellipseIn: rect), with: .color(fill))
            let config = UIImage.SymbolConfiguration(pointSize: canvasSize.width * 0.55, weight: .bold)
            let uiImage = UIImage(systemName: symbol, withConfiguration: config)?.withRenderingMode(.alwaysTemplate) ?? UIImage()
            var symbolImage = context.resolve(Image(uiImage: uiImage).renderingMode(.template))
            symbolImage.shading = .color(mark)
            let side = canvasSize.width * 0.55
            let natural = symbolImage.size
            let scale = min(side / max(natural.width, 1), side / max(natural.height, 1))
            let drawn = CGSize(width: natural.width * scale, height: natural.height * scale)
            context.draw(symbolImage, in: CGRect(x: (canvasSize.width - drawn.width) / 2, y: (canvasSize.height - drawn.height) / 2,
                                                 width: drawn.width, height: drawn.height))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Patchy UI's secondary button: the link amber on the well colour, AA in light and dark.
struct RemoteBorderedButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .foregroundStyle(isEnabled ? RemoteTheme.link : RemoteTheme.secondaryText)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(minHeight: 48)
            .background(RemoteTheme.control, in: Capsule())
            .overlay(Capsule().strokeBorder(RemoteTheme.controlBorder, lineWidth: 0.5))
            .opacity(configuration.isPressed ? 0.65 : 1)
            .contentShape(Capsule())
    }
}

/// The one prominent button on a screen: the accent with the Mac's on-accent text (dark text in dark mode).
struct RemoteProminentButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .foregroundStyle(isEnabled ? RemoteTheme.onAccent : RemoteTheme.secondaryText)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(minHeight: 48)
            .background(isEnabled ? RemoteTheme.accent : RemoteTheme.control, in: Capsule())
            .overlay(Capsule().strokeBorder(RemoteTheme.controlBorder, lineWidth: isEnabled ? 0 : 0.5))
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(Capsule())
    }
}

extension ButtonStyle where Self == RemoteBorderedButtonStyle {
    static var remoteBordered: RemoteBorderedButtonStyle { RemoteBorderedButtonStyle() }
}

extension ButtonStyle where Self == RemoteProminentButtonStyle {
    static var remoteProminent: RemoteProminentButtonStyle { RemoteProminentButtonStyle() }
}
