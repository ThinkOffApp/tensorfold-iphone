import StoreKit
import SwiftUI

/// LocalFrontier Premium: one auto-renewing monthly subscription sold through the App Store (StoreKit 2). The free
/// day comes before it, in the app (BridgeDay); an introductory offer set in App Store Connect would show too. The free app (chat, voice, Live Canvas,
/// Connect, model downloads) never needs it. Crew access is an App Store offer code, redeemed in Apple's own sheet;
/// the app has no unlock codes of its own (App Store Review Guideline 3.1.1).
///
/// The entitlement is the App Store's: `Transaction.currentEntitlements`, checked at start, after every purchase,
/// restore or redemption, and on `Transaction.updates`. The last verified answer and its expiry date are kept so a
/// phone that is offline (the point of this app) keeps Premium until the period the App Store vouched for ends.
@MainActor
final class Premium: ObservableObject {
    static let shared = Premium()

    nonisolated static let monthlyID = "app.localfrontier.ios.premium.monthly"
    static let productIDs = [monthlyID]

    nonisolated private static let cacheKey = "premium.entitledUntil"
    /// Days past the vouched-for expiry that an offline phone keeps Premium, for a renewal it could not yet see.
    nonisolated private static let offlineGraceDays = 3.0

    /// Test builds only: Premium counts as active so the Premium-only bridges can be tried before the subscription
    /// exists. Needs the TEST_PREMIUM flag, which only scripts/build_ios.sh sets and only with TEST_PREMIUM=1 (the
    /// store archive never does), and it is off in the store app's own bundle id whatever the flag says.
    nonisolated static let testUnlock: Bool = {
        #if TEST_PREMIUM
        return Bundle.main.bundleIdentifier != "app.localfrontier.ios"
        #else
        return false
        #endif
    }()

    @Published private(set) var isPremium = Premium.testUnlock {
        didSet { if Self.testUnlock && !isPremium { isPremium = true } }
    }
    @Published private(set) var products: [Product] = []
    @Published private(set) var trialEligible = false
    @Published private(set) var busy = false
    @Published var problem: String?
    /// The active subscription's renewal or end date, for the status line.
    @Published private(set) var activeUntil: Date?
    @Published private(set) var willRenew = true

    private var updates: Task<Void, Never>?

    private init() {
        if let until = UserDefaults.standard.object(forKey: Self.cacheKey) as? Date {
            isPremium = until.addingTimeInterval(Self.offlineGraceDays * 86_400) > Date()
            activeUntil = until
        }
        // Renewals, refunds, Ask to Buy approvals and offer codes redeemed outside the app arrive here.
        updates = Task { [weak self] in
            for await result in Transaction.updates {
                if case .verified(let transaction) = result { await transaction.finish() }
                await self?.refresh()
            }
        }
        Task { await refresh() }
        Task { await askWhereFrom() }
    }

    deinit { updates?.cancel() }

    var monthly: Product? { products.first { $0.id == Self.monthlyID } }
    /// Premium as last vouched for by the App Store (the saved period plus the offline grace days), readable off the
    /// main actor: the engine and the tool runner use it to offer Premium-only tools such as Gmail, Calendar and Drive.
    nonisolated static var cachedActive: Bool {
        if testUnlock { return true }
        guard let until = UserDefaults.standard.object(forKey: cacheKey) as? Date else { return false }
        return until.addingTimeInterval(offlineGraceDays * 86_400) > Date()
    }
    /// The end of the paid period as the App Store last said, nil without one.
    nonisolated static var paidUntil: Date? { UserDefaults.standard.object(forKey: cacheKey) as? Date }
    /// The App Store has shown the subscription for sale on this phone, at least once. Before that nothing is locked, no
    /// free day starts and no built-in search is offered.
    nonisolated static var storeShown: Bool {
        get {
            #if PREMIUM_DEV_SERVER
            return true   // a Simulator started without the StoreKit file has no product
            #else
            return UserDefaults.standard.bool(forKey: shownKey)
            #endif
        }
        set { UserDefaults.standard.set(newValue, forKey: shownKey) }
    }
    nonisolated private static let shownKey = "premium.storeShown"

    /// The account bridges (Gmail, Google Calendar, Google Drive, Slack, Outlook) and the built-in web search: one free day
    /// from the first connected account or search, then Premium (22 and 26 Dec 2026). Testers keep them open without the day and are never
    /// asked to subscribe: one build serves TestFlight and the App Store, so the app looks at where it came from.
    /// The BRIDGES_DAY flag gives a test copy the App Store behaviour, to try the day and the Premium screen.
    nonisolated static var bridgesFree: Bool {
        #if BRIDGES_DAY || targetEnvironment(simulator)
        return false
        #else
        return BridgeDay.isTester(receiptName: receiptName,
                                  sandboxStore: UserDefaults.standard.object(forKey: sandboxKey) as? Bool)
        #endif
    }
    nonisolated private static let receiptName = Bundle.main.appStoreReceiptURL?.lastPathComponent
    nonisolated private static let sandboxKey = "premium.sandboxStore"

    /// The App Store's own word on where this install came from, kept for the next start. Only asked in a store or
    /// TestFlight install: a copy from Xcode (it carries a provisioning profile) could get a sign-in prompt.
    private func askWhereFrom() async {
        #if !targetEnvironment(simulator)
        guard Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision") == nil,
              case .verified(let app)? = try? await AppTransaction.shared else { return }
        UserDefaults.standard.set(app.environment == .sandbox, forKey: Self.sandboxKey)
        objectWillChange.send()
        #endif
    }
    /// Whether the bridges may be used, off the main actor (engine, tool runner).
    nonisolated static var bridgesOpen: Bool { open(premium: cachedActive) }
    /// Whether the bridges may be used, for the views (follows isPremium).
    var bridgesOpen: Bool { Self.open(premium: isPremium) }
    nonisolated private static func open(premium: Bool) -> Bool {
        BridgeDay.open(tester: bridgesFree, storeShown: storeShown, premium: premium, day: BridgeDayStore.state())
    }
    /// "Free day: 5 hours left…", "Your free day is over…", or nil with Premium and before Premium is for sale here.
    var bridgeLine: String? { Self.bridgesFree || !Self.storeShown || isPremium ? nil : BridgeDayStore.line() }

    /// Google or Outlook set up with the user's own client ID (`builtIn` false: this build has none) is not part of what
    /// Premium sells, so it is not locked and starts no free day. The Premium screen does not name it either.
    nonisolated static func open(builtIn: Bool) -> Bool { !builtIn || bridgesOpen }
    func open(builtIn: Bool) -> Bool { !builtIn || bridgesOpen }

    /// The app shows the Premium screen when this turns true (a bridge was asked for after the free day, or it ended).
    @Published var asking = false
    private var asks = PremiumAsk()

    /// The user asked something new: it may open the Premium screen again.
    func newQuestion() { asks.newQuestion() }

    /// Opens the Premium screen, once for a question. After that the screen that comes once after the day is not needed.
    func ask(dayEnded: Bool = false) {
        guard asks.take(dayEnded: dayEnded) else { return }
        if BridgeDayStore.state() == .over { _ = BridgeDayStore.askOnce() }
        asking = true
    }

    /// For a tool about to use a bridge: true when it may. After the free day it opens the Premium screen instead.
    nonisolated static func openOrAsk(builtIn: Bool = true) -> Bool {
        if open(builtIn: builtIn) { return true }
        Task { @MainActor in shared.ask() }
        return false
    }

    /// An account was connected or a built-in search ran: the first one starts the free day.
    func bridgeConnected() {
        guard !Self.bridgesFree, Self.storeShown, !isPremium else { return }
        BridgeDayStore.start()
        objectWillChange.send()
    }

    /// The search server says that the free day of this Apple Account is over: it is over here too, for everything.
    func dayUsed() {
        BridgeDayStore.end()
        objectWillChange.send()
    }

    /// When the app comes to the front: the day starts for accounts connected before there was one, and the Premium
    /// screen opens once when it is over, at a time when the App Store gives the price.
    func bridgeDay(connected: Bool) {
        if connected { bridgeConnected() }
        if !bridgesOpen, isAvailable, BridgeDayStore.askOnce() { ask(dayEnded: true) }
    }

    /// True once the App Store has returned the product: the menu row and the paywall show only then.
    var isAvailable: Bool { monthly != nil }

    func load() async {
        guard products.isEmpty else { return }
        do {
            products = try await Product.products(for: Self.productIDs)
        } catch {
            products = []
        }
        if isAvailable { Self.storeShown = true }
        await updateTrialEligibility()
    }

    /// Asks StoreKit which Premium transaction is current. With no connection StoreKit answers from its own cache;
    /// if that has nothing, the saved expiry date stands.
    /// Refreshes can overlap (start, Transaction.updates, after a purchase); only the newest one applies its answer.
    private var generation = 0

    func refresh() async {
        generation += 1
        let mine = generation
        var until: Date?
        var renews = true
        for await result in Transaction.currentEntitlements {
            guard case .verified(let t) = result, Self.productIDs.contains(t.productID), t.revocationDate == nil else { continue }
            let end = t.expirationDate ?? .distantFuture
            if until == nil || end > until! { until = end }
        }
        // The subscription's status says outright whether a period is running; a transaction alone can still carry
        // a future expiry date after the App Store has ended it.
        var ended = false
        if let product = monthly, let statuses = try? await product.subscription?.status, !statuses.isEmpty {
            for status in statuses {
                if case .verified(let info) = status.renewalInfo { renews = info.willAutoRenew }
            }
            ended = !statuses.contains { $0.state == .subscribed || $0.state == .inGracePeriod }
        }
        if ended { until = Date.distantPast }
        // Transaction.latest is asked before anything is applied, so a newer refresh can still take over.
        var lastEnded = false
        if until == nil, let latest = await Transaction.latest(for: Self.monthlyID), case .verified(let t) = latest {
            lastEnded = t.revocationDate != nil || (t.expirationDate ?? .distantFuture) <= Date()
        }
        guard mine == generation else { return }
        willRenew = renews
        if let until, until > Date() {
            UserDefaults.standard.set(until, forKey: Self.cacheKey)
            activeUntil = until
            isPremium = true
        } else if until != nil {
            // The App Store says the last period has ended (expired, cancelled or refunded).
            UserDefaults.standard.removeObject(forKey: Self.cacheKey)
            activeUntil = nil
            isPremium = false
        }
        if until == nil {
            // No current entitlement. If StoreKit still has the last Premium transaction and it has ended (expired,
            // refunded or revoked), Premium is off. If it has no transaction at all (an empty cache on an offline
            // phone), the saved date stands, so a paid period is not lost; it ends with that date plus the grace days.
            if lastEnded {
                UserDefaults.standard.removeObject(forKey: Self.cacheKey)
                activeUntil = nil
                isPremium = false
            } else if let saved = UserDefaults.standard.object(forKey: Self.cacheKey) as? Date {
                isPremium = saved.addingTimeInterval(Self.offlineGraceDays * 86_400) > Date()
            } else {
                isPremium = false
            }
        }
        await updateTrialEligibility()
    }

    /// What the search server is shown instead of a name: the App Store's own signed word on the running subscription, or on
    /// this install during the free day. Nil when StoreKit has none that checks out.
    nonisolated static func searchProof(_ plan: BuiltInSearch.Plan) async -> String? {
        #if PREMIUM_DEV_SERVER
        return plan == .premium ? "dev-premium" : "dev-day-1"
        #else
        switch plan {
        case .premium:
            var best: (proof: String, end: Date)?
            for await result in Transaction.currentEntitlements {
                guard case .verified(let t) = result, t.productID == monthlyID, t.revocationDate == nil else { continue }
                let end = t.expirationDate ?? .distantFuture
                if best == nil || end > best!.end { best = (result.jwsRepresentation, end) }
            }
            return best?.proof
        case .day:
            guard let result = try? await AppTransaction.shared, case .verified = result else { return nil }
            return result.jwsRepresentation
        }
        #endif
    }

    private func updateTrialEligibility() async {
        // Before the product has loaded there is nothing to say; keep the last answer.
        guard let sub = monthly?.subscription else { return }
        guard sub.introductoryOffer != nil else { trialEligible = false; return }
        trialEligible = await sub.isEligibleForIntroOffer
    }

    func buy() async {
        guard let product = monthly, !busy else { return }
        busy = true
        problem = nil
        defer { busy = false }
        do {
            switch try await product.purchase() {
            case .success(.verified(let transaction)):
                await transaction.finish()
                await refresh()
            case .success(.unverified(let transaction, _)):
                await transaction.finish()
                problem = "The App Store could not verify this purchase."
            case .pending:
                problem = "The purchase is waiting for approval."
            case .userCancelled:
                break
            @unknown default:
                break
            }
        } catch {
            problem = error.localizedDescription
        }
    }

    /// "Restore purchases": asks the App Store to sync this Apple Account's transactions (it may ask to sign in).
    func restore() async {
        guard !busy else { return }
        busy = true
        problem = nil
        defer { busy = false }
        do {
            try await AppStore.sync()
            await refresh()
            if !isPremium { problem = "No Premium subscription was found for this Apple Account." }
        } catch {
            problem = error.localizedDescription
        }
    }

    /// Price and trial line for the paywall, in the App Store's own words and currency.
    var offerLine: String {
        guard let product = monthly else { return "" }
        let price = "\(product.displayPrice) per month"
        if trialEligible, let intro = product.subscription?.introductoryOffer, intro.paymentMode == .freeTrial {
            return "\(Self.describe(intro.period)) free, then \(price)"
        }
        return price
    }

    static func describe(_ period: Product.SubscriptionPeriod) -> String {
        let unit: String
        switch period.unit {
        case .day: unit = period.value == 1 ? "day" : "days"
        case .week: unit = period.value == 1 ? "week" : "weeks"
        case .month: unit = period.value == 1 ? "month" : "months"
        case .year: unit = period.value == 1 ? "year" : "years"
        @unknown default: unit = "periods"
        }
        return "\(period.value) \(unit)"
    }
}

/// When the free day of the bridges and the built-in search began and the latest time seen since. In the Keychain, so that deleting the app
/// and installing it again does not give another day; a copy in UserDefaults keeps the frequent reads cheap.
enum BridgeDayStore {
    private static let startKey = "bridge.day.start", latestKey = "bridge.day.latest", askedKey = "bridge.day.asked"
    private static let service = "app.localfrontier.bridgeday"

    /// Read from the Keychain once per launch, when this install has no start of its own yet.
    private static let restored: Void = {
        let d = UserDefaults.standard
        guard d.object(forKey: startKey) == nil, let saved = read() else { return }
        d.set(saved, forKey: startKey)
        d.set(saved, forKey: latestKey)
    }()

    private static var times: (start: Date?, latest: Date?) {
        _ = restored
        let d = UserDefaults.standard
        return (d.object(forKey: startKey) as? Date, d.object(forKey: latestKey) as? Date)
    }

    static func state(now: Date = Date()) -> BridgeDay.State {
        let t = times
        // Kept to the minute, so a look at the badge is not a write every time.
        if t.start != nil, now > (t.latest ?? .distantPast).addingTimeInterval(60) { UserDefaults.standard.set(now, forKey: latestKey) }
        return BridgeDay.state(start: t.start, latest: t.latest, now: now)
    }

    static func line(now: Date = Date()) -> String {
        let t = times
        return BridgeDay.line(state(now: now), hours: BridgeDay.hoursLeft(start: t.start, latest: t.latest, now: now))
    }

    /// Starts the day, once. Connecting again, another account or another search does not restart it.
    static func start(now: Date = Date()) {
        guard times.start == nil else { return }
        UserDefaults.standard.set(now, forKey: startKey)
        UserDefaults.standard.set(now, forKey: latestKey)
        write(now)
        EventLog.add("bridges: the free day has started")
    }

    /// The day is over from now on, whether it had begun here or not.
    static func end(now: Date = Date()) {
        guard state(now: now) != .over else { return }
        let start = BridgeDay.usedUpStart(now: now)
        UserDefaults.standard.set(start, forKey: startKey)
        UserDefaults.standard.set(now, forKey: latestKey)
        write(start)
        EventLog.add("bridges: the free day has been used, the search server says")
    }

    /// True the first time only.
    static func askOnce() -> Bool {
        guard !UserDefaults.standard.bool(forKey: askedKey) else { return false }
        UserDefaults.standard.set(true, forKey: askedKey)
        return true
    }

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "start"]
    }

    private static func read() -> Date? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data,
              let seconds = String(data: data, encoding: .utf8).flatMap(TimeInterval.init) else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    private static func write(_ date: Date) {
        SecItemDelete(query as CFDictionary)
        var q = query
        q[kSecValueData as String] = Data(String(date.timeIntervalSince1970).utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }

    /// Tests only: as if no account had ever been connected.
    static func forget() {
        for k in [startKey, latestKey, askedKey] { UserDefaults.standard.removeObject(forKey: k) }
        SecItemDelete(query as CFDictionary)
    }
}

/// The Premium screen: what it adds, the price and trial as the App Store gives them, Subscribe, Restore purchases,
/// Redeem code (Apple's offer-code sheet) and, once subscribed, Manage subscription. The auto-renewal terms and the
/// Terms of Use and Privacy links are on the screen itself, as App Review requires for subscriptions.
struct PremiumView: View {
    @ObservedObject var premium: Premium
    @Environment(\.dismiss) private var dismiss
    @State private var redeeming = false
    @State private var managing = false

    static let termsURL = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!
    static let privacyURL = URL(string: "https://localfrontier.app/privacy/")!

    /// Only what Premium really adds in this build: the built-in search and the bridges it carries a client ID for. Phone
    /// tools and notes work without it. A testing version never has the built-in search, so it is not named there.
    static var features: [(icon: String, title: String, detail: String)] { features(tester: Premium.bridgesFree) }
    static func features(tester: Bool) -> [(icon: String, title: String, detail: String)] { (tester ? [] : [
        ("globe", "Web search", "The model looks things up online without a key of your own, \(BuiltInSearch.monthLimit) searches a month. The search words go through our server to Brave."),
    ]) + (SlackVault.client.isEmpty ? [] : [
        ("number", "Slack", "Find Slack messages, and send one after you tap Send."),
    ]) + (!GmailKeychain.builtInClientId ? [] : [
        ("envelope", "Gmail (read-only)", "The model searches and reads your mail when you ask, straight from Google to this iPhone."),
        ("calendar", "Google Calendar (read-only)", "The model looks up your events when you ask, straight from Google to this iPhone."),
        ("doc.text", "Google Drive (read-only)", "The model finds and reads your documents when you ask, straight from Google to this iPhone."),
    ]) + (!OutlookKeychain.builtInClientId ? [] : [
        ("envelope.badge", "Outlook (read-only)", "The model searches your Outlook mail and reads upcoming calendar events when you ask, straight from Microsoft to this iPhone."),
    ]) }
    static var row: String { row(tester: Premium.bridgesFree) }
    static func row(tester: Bool) -> String { PremiumText.row(search: !tester, google: GmailKeychain.builtInClientId, slack: !SlackVault.client.isEmpty, outlook: OutlookKeychain.builtInClientId) }

    var body: some View {
        NavigationStack {
            ZStack {
                TFTheme.bg.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack(spacing: 8) {
                            TensorFoldLogoIcon(size: 30)
                            Text("LocalFrontier Premium")
                                .font(.title3.weight(.bold))
                                .foregroundStyle(.white)
                        }
                        .padding(.top, 8)

                        Text("The model still runs on this phone. Chat, voice, Canvas, phone tools, notes and web search with your own key stay free. Premium adds:")
                            .font(.subheadline)
                            .foregroundStyle(TFTheme.textSoft)
                            .fixedSize(horizontal: false, vertical: true)

                        if let line = premium.bridgeLine {
                            Text(line).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        VStack(spacing: 10) {
                            ForEach(Self.features, id: \.title) { f in
                                HStack(alignment: .top, spacing: 12) {
                                    Image(systemName: f.icon)
                                        .font(.system(size: 18, weight: .semibold))
                                        .foregroundStyle(TFTheme.hotpink)
                                        .frame(width: 26)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(f.title).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                                        Text(f.detail).font(.caption).foregroundStyle(TFTheme.textMuted)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(12)
                                .background(TFTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(TFTheme.border, lineWidth: 1))
                            }
                        }

                        if premium.isPremium {
                            subscribedCard
                        } else if premium.isAvailable {
                            subscribeButton
                        } else {
                            Text("Premium is not available right now. Check the connection and try again.")
                                .font(.footnote).foregroundStyle(TFTheme.textMuted)
                        }

                        if let problem = premium.problem {
                            Text(problem).font(.footnote).foregroundStyle(TFTheme.textMuted)
                        }

                        HStack(spacing: 18) {
                            Button("Restore purchases") { Task { await premium.restore() } }
                            Button("Redeem code") { redeeming = true }
                        }
                        .font(.footnote.weight(.semibold))
                        .tint(TFTheme.lavender)
                        .disabled(premium.busy)

                        Text("Payment is charged to your Apple Account at confirmation. The subscription renews automatically each month at the price shown unless it is cancelled at least 24 hours before the end of the current period; your account is charged for the renewal within 24 hours before that. A free trial, if offered, ends when you subscribe. Manage or cancel anytime in your Apple Account settings.")
                            .font(.caption2)
                            .foregroundStyle(TFTheme.textMuted)
                            .fixedSize(horizontal: false, vertical: true)

                        HStack(spacing: 18) {
                            Link("Terms of Use", destination: Self.termsURL)
                            Link("Privacy Policy", destination: Self.privacyURL)
                        }
                        .font(.caption.weight(.semibold))
                        .tint(TFTheme.lavender)
                    }
                    .padding(16)
                }
            }
            .navigationTitle("Premium")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }.tint(TFTheme.hotpink)
                }
            }
            .offerCodeRedemption(isPresented: $redeeming) { _ in
                Task { await premium.refresh() }
            }
            .manageSubscriptionsSheet(isPresented: $managing)
        }
        .preferredColorScheme(.dark)
        .task { await premium.load(); await premium.refresh() }
        .onDisappear { premium.problem = nil }
    }

    private var subscribeButton: some View {
        Button {
            Task { await premium.buy() }
        } label: {
            VStack(spacing: 3) {
                if premium.busy {
                    ProgressView().tint(.white)
                } else {
                    Text(premium.trialEligible ? "Start free trial" : "Subscribe")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text(premium.offerLine)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.85))
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(TFTheme.userBubbleGradient, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(premium.busy)
    }

    private var subscribedCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Premium is on", systemImage: "checkmark.seal.fill")
                .font(.headline)
                .foregroundStyle(.white)
            if let until = premium.activeUntil, until < .distantFuture {
                Text("\(premium.willRenew ? "Renews" : "Ends") \(until.formatted(date: .abbreviated, time: .omitted)).")
                    .font(.footnote)
                    .foregroundStyle(TFTheme.textMuted)
            }
            Button("Manage subscription") { managing = true }
                .font(.footnote.weight(.semibold))
                .tint(TFTheme.lavender)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(TFTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(TFTheme.hotpink.opacity(0.4), lineWidth: 1))
    }
}
