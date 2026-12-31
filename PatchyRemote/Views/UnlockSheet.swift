import StoreKit
import SwiftUI

/// Start the free trial, unlock Patchy Remote, or restore a purchase. Raised by anything the gate
/// stops (`Entitlement.allowRun`), from the welcome screen, and from the Mac screen's menu.
struct UnlockSheet: View {
    let entitlement: Entitlement
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(headline).font(.title2.bold())
                        Text(explanation).foregroundStyle(RemoteTheme.secondaryText)
                    }
                    .padding(.vertical, 4)
                }
                .listRowBackground(RemoteTheme.sheetRow)

                Section {
                    if case .notStarted = entitlement.state {
                        Button {
                            Task { await entitlement.startTrial() }
                        } label: {
                            Label("Start 7-Day Free Trial", systemImage: "clock")
                        }
                        .disabled((entitlement.trialProduct == nil && !entitlement.isPreview) || entitlement.isPurchasing)
                    }
                    if entitlement.state != .unlocked {
                        Button {
                            Task { await entitlement.unlock() }
                        } label: {
                            Label(unlockTitle, systemImage: "lock.open")
                        }
                        .disabled((entitlement.unlockProduct == nil && !entitlement.isPreview) || entitlement.isPurchasing)
                    }
                } footer: {
                    Text("One payment unlocks Patchy Remote on your iPhone and iPad. No subscription. The sample Mac is always free.")
                }
                .listRowBackground(RemoteTheme.sheetRow)

                Section {
                    Button("Restore Purchases") { Task { await entitlement.restore() } }
                        .disabled(entitlement.isPurchasing)
                }
                .listRowBackground(RemoteTheme.sheetRow)

                if entitlement.productsMissing {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("The App Store didn’t answer, so the trial and the unlock can’t be shown yet. Check that this device is online, then try again.")
                                .foregroundStyle(RemoteTheme.secondaryText)
                            Button("Try Again") { Task { await entitlement.loadProducts() } }
                        }
                    }
                    .listRowBackground(RemoteTheme.sheetRow)
                }

                if let error = entitlement.lastError {
                    Section { Text(verbatim: error).foregroundStyle(RemoteTheme.secondaryText) }
                        .listRowBackground(RemoteTheme.sheetRow)
                }
            }
            .themedList(sheet: true)
            .navigationTitle("Patchy Remote")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(entitlement.state == .unlocked ? "Done" : "Not Now") { dismiss() }
                }
            }
            .overlay {
                if entitlement.isPurchasing || entitlement.isLoadingProducts { ProgressView() }
            }
            .task {
                if entitlement.unlockProduct == nil || entitlement.trialProduct == nil { await entitlement.loadProducts() }
            }
            .onChange(of: entitlement.canRun) { _, canRun in
                if canRun { dismiss() }
            }
        }
    }

    private var headline: String {
        switch entitlement.state {
        case .notStarted: String(localized: "Try everything free for 7 days")
        case .expired: String(localized: "Your free trial has ended")
        case .trial: String(localized: "You’re on the free trial")
        case .unlocked: String(localized: "Patchy Remote is unlocked")
        }
    }

    private var explanation: String {
        switch entitlement.state {
        case .notStarted:
            String(localized: "Pair with your Mac and use everything: the server, new sites, sharing and Preview. Afterwards you can still see your sites, or unlock Patchy Remote once to keep making changes.")
        case .expired:
            String(localized: "Your Macs and their sites are still here. Unlock Patchy Remote once to pair, make changes and preview sites again.")
        case .trial(let end):
            String(localized: "Everything works until \(end.formatted(date: .abbreviated, time: .shortened)). Unlock any time to keep it that way.")
        case .unlocked:
            String(localized: "Thank you for buying Patchy Remote.")
        }
    }

    private var unlockTitle: String {
        if let price = entitlement.unlockProduct?.displayPrice { return String(localized: "Unlock Patchy Remote for \(price)") }
        return entitlement.isPreview ? String(localized: "Unlock Patchy Remote for $9.99") : String(localized: "Unlock Patchy Remote")
    }
}

extension View {
    /// The unlock sheet, raised whenever the gate stops something.
    func unlockSheet(_ entitlement: Entitlement) -> some View {
        sheet(isPresented: Binding(
            get: { entitlement.isPresentingUnlock },
            set: { entitlement.isPresentingUnlock = $0 }
        )) {
            UnlockSheet(entitlement: entitlement)
                .presentationBackground(RemoteTheme.sheetBackground)
        }
    }
}
