import Foundation
import Observation
import StoreKit

// Patchy Remote is free to download with a 7-day free trial and a one-time unlock, both in-app
// purchases, as in Sarcio (docs/design/specs/2026-12-30-remote-design.md, "Trial and unlock").
// During the trial everything works. After it, the app is read-only: paired Macs, their sites,
// status and logs stay, and pairing, changes and Preview wait for the unlock. The sample Mac is
// always free.

/// Where someone stands: bought, in the trial, past it, or not started. A pure value so the rule is
/// tested without StoreKit. The trial start is the $0 trial purchase's own date, signed by the App
/// Store: reinstalling or a second device doesn't start it over.
enum AccessState: Equatable, Sendable {
    case notStarted
    case trial(endsAt: Date)
    case expired
    case unlocked

    static let trialLength: TimeInterval = 7 * 86_400

    init(unlocked: Bool, trialStartedAt: Date?, now: Date) {
        if unlocked {
            self = .unlocked
        } else if let trialStartedAt {
            let end = trialStartedAt.addingTimeInterval(Self.trialLength)
            self = now < end ? .trial(endsAt: end) : .expired
        } else {
            self = .notStarted
        }
    }

    /// Whether pairing, changes on the Mac and Preview may run.
    var canRun: Bool {
        switch self {
        case .unlocked, .trial: true
        case .notStarted, .expired: false
        }
    }

    /// Whole days left in the trial, counting a part day as one; nil outside it.
    func daysLeft(now: Date) -> Int? {
        guard case .trial(let end) = self else { return nil }
        return max(1, Int((end.timeIntervalSince(now) / 86_400).rounded(.up)))
    }
}

/// The App Store side: products, purchases and the current `AccessState`.
@MainActor
@Observable
final class Entitlement {
    nonisolated static let trialProductID = "com.87dash.PatchyRemote.trial7"
    nonisolated static let unlockProductID = "com.87dash.PatchyRemote.unlock"

    private(set) var state: AccessState = .notStarted
    private(set) var unlockProduct: Product?
    private(set) var trialProduct: Product?
    /// The unlock sheet is up. Set by anything the gate stopped, and by the welcome screen.
    var isPresentingUnlock = false
    private(set) var isPurchasing = false
    private(set) var lastError: String?
    /// Products are being asked for; the sheet shows progress instead of greyed-out buttons.
    private(set) var isLoadingProducts = false
    /// Asked, and the App Store returned neither product (offline, or not available yet).
    var productsMissing: Bool {
        !isPreview && !alwaysUnlocked && !isLoadingProducts && unlockProduct == nil && trialProduct == nil
    }

    /// Demo launches and UI tests behave as bought, so screenshots and tests never meet the gate.
    private let alwaysUnlocked: Bool
    /// The sheet as a new user sees it, with no App Store behind it: for App Review's purchase
    /// screenshot (`-PatchyRemoteShowUnlock YES`, Debug builds only).
    let isPreview: Bool
    @ObservationIgnored private var trialStartedAt: Date?
    @ObservationIgnored private var unlocked = false
    @ObservationIgnored private var updates: Task<Void, Never>?
    @ObservationIgnored private var expiry: Task<Void, Never>?

    /// `trialDaysLeft` shows the trial with that many days to go (0: ended), with no App Store behind
    /// it: for checking the trial banner (`-PatchyRemoteTrialDays N`, Debug builds only).
    init(alwaysUnlocked: Bool = false, preview: Bool = false, trialDaysLeft: Int? = nil) {
        self.alwaysUnlocked = alwaysUnlocked || preview || trialDaysLeft != nil
        self.isPreview = preview
        if let days = trialDaysLeft {
            state = days > 0 ? .trial(endsAt: .now.addingTimeInterval(Double(days) * 86_400 - 60)) : .expired
        } else if preview {
            state = .notStarted
            isPresentingUnlock = true
        } else if alwaysUnlocked {
            state = .unlocked
        }
    }

    var canRun: Bool { state.canRun }

    /// Call where pairing, a change on the Mac or Preview is about to start. Returns false, and
    /// brings up the unlock sheet, when it may not.
    @discardableResult
    func allowRun() -> Bool {
        if state.canRun { return true }
        isPresentingUnlock = true
        return false
    }

    /// Reads products and current purchases, then keeps listening for new ones.
    func start() {
        guard !alwaysUnlocked, updates == nil else { return }
        updates = Task { [weak self] in
            for await update in Transaction.updates {
                if case .verified(let transaction) = update { await transaction.finish() }
                await self?.refresh()
            }
        }
        Task { await loadProducts(); await refresh() }
    }

    func loadProducts() async {
        guard !alwaysUnlocked, !isLoadingProducts else { return }
        isLoadingProducts = true
        defer { isLoadingProducts = false }
        do {
            let products = try await Product.products(for: [Self.trialProductID, Self.unlockProductID])
            unlockProduct = products.first { $0.id == Self.unlockProductID }
            trialProduct = products.first { $0.id == Self.trialProductID }
        } catch {
            lastError = error.localizedDescription
        }
    }

    func refresh() async {
        guard !alwaysUnlocked else { return }
        var foundUnlock = false
        var foundTrial: Date?
        for await entitlement in Transaction.currentEntitlements {
            guard case .verified(let transaction) = entitlement, transaction.revocationDate == nil else { continue }
            switch transaction.productID {
            case Self.unlockProductID: foundUnlock = true
            case Self.trialProductID: foundTrial = transaction.originalPurchaseDate
            default: break
            }
        }
        unlocked = foundUnlock
        trialStartedAt = foundTrial
        updateState()
    }

    func startTrial() async { await buy(trialProduct) }
    func unlock() async { await buy(unlockProduct) }

    /// Asks the App Store again, for someone who bought on another device.
    func restore() async {
        guard !alwaysUnlocked else { return }
        lastError = nil
        do { try await AppStore.sync() } catch { lastError = error.localizedDescription }
        await refresh()
    }

    private func buy(_ product: Product?) async {
        guard let product, !isPurchasing else { return }
        isPurchasing = true
        lastError = nil
        defer { isPurchasing = false }
        do {
            if case .success(let result) = try await product.purchase(),
               case .verified(let transaction) = result {
                await transaction.finish()
            }
        } catch {
            lastError = error.localizedDescription
        }
        await refresh()
    }

    private func updateState() {
        state = AccessState(unlocked: unlocked, trialStartedAt: trialStartedAt, now: .now)
        if state.canRun { isPresentingUnlock = false }
        // Read-only the moment the trial ends, not at the next launch.
        expiry?.cancel()
        if case .trial(let end) = state {
            expiry = Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(1, end.timeIntervalSinceNow)))
                guard !Task.isCancelled else { return }
                self?.updateState()
            }
        }
    }
}
