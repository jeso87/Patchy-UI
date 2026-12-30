import PatchyRemoteKit
import SwiftUI

@main
struct PatchyRemoteApp: App {
    @State private var store = RemoteStore()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .onAppear { store.setActive(scenePhase == .active) }
                .onChange(of: scenePhase) { _, phase in
                    // Background keeps the connection briefly; only a real background ends it.
                    if phase == .active { store.setActive(true) } else if phase == .background { store.setActive(false) }
                }
        }
    }
}

/// Colours that match Patchy UI's: native, with one warm amber accent (the asset catalog's AccentColor).
enum RemoteTheme {
    static let green = Color(red: 0.20, green: 0.66, blue: 0.33)
    static let warning = Color(red: 0.96, green: 0.67, blue: 0.12)
    static let red = Color(red: 0.86, green: 0.24, blue: 0.20)
    static let grey = Color(white: 0.6)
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
        Circle()
            .fill(fill)
            .frame(width: size, height: size)
            .overlay(
                Image(systemName: symbol)
                    .font(.system(size: size * 0.55, weight: .bold))
                    .foregroundStyle(kind == .warning ? Color.black.opacity(0.75) : .white)
            )
            .accessibilityHidden(true)
    }
}
