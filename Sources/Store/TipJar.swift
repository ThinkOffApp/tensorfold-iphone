import StoreKit
import SwiftUI

/// "Support LocalFrontier": three consumable tips sold through the App Store (StoreKit 2), nothing else.
/// No payment link leaves the app (App Store Review Guideline 3.1.1). When the App Store returns none of the
/// products (not yet set up in App Store Connect, or no connection) the list stays empty and the menu entry is hidden.
@MainActor
final class TipJar: ObservableObject {
    static let productIDs = [
        "app.localfrontier.ios.tip.small",
        "app.localfrontier.ios.tip.medium",
        "app.localfrontier.ios.tip.large",
    ]

    @Published private(set) var products: [Product] = []
    @Published private(set) var purchasing: Product.ID?
    @Published var thanks = false
    @Published var problem: String?

    private var updates: Task<Void, Never>?
    private var loading = false

    init() {
        // A tip that completes outside the sheet (Ask to Buy approved later, an interrupted purchase) arrives here.
        updates = Task { [weak self] in
            for await result in Transaction.updates {
                guard case .verified(let transaction) = result else { continue }
                await transaction.finish()
                if Self.productIDs.contains(transaction.productID) { self?.thanks = true }
            }
        }
    }

    deinit { updates?.cancel() }

    var isAvailable: Bool { !products.isEmpty }

    /// Asks the App Store for the products. Cheap to call again; an empty answer keeps the entry hidden.
    func load() async {
        guard !loading, products.isEmpty else { return }
        loading = true
        defer { loading = false }
        do {
            let found = try await Product.products(for: Self.productIDs)
            products = found.sorted { $0.price < $1.price }
        } catch {
            products = []
        }
    }

    func buy(_ product: Product) async {
        guard purchasing == nil else { return }
        purchasing = product.id
        problem = nil
        defer { purchasing = nil }
        do {
            switch try await product.purchase() {
            case .success(.verified(let transaction)):
                await transaction.finish()
                thanks = true
            case .success(.unverified(let transaction, _)):
                // Not a purchase the App Store could vouch for: no thank-you, but do not leave it pending.
                await transaction.finish()
                problem = "The App Store could not verify this purchase."
            case .pending:
                problem = "The tip is waiting for approval. Thank you!"
            case .userCancelled:
                break
            @unknown default:
                break
            }
        } catch {
            problem = error.localizedDescription
        }
    }
}

struct TipJarView: View {
    @ObservedObject var tipJar: TipJar
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                TFTheme.bg.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 16) {
                        HStack(spacing: 8) {
                            TensorFoldLogoIcon(size: 30)
                            ThinkOffHeartIcon(size: 24)
                        }
                        .padding(.top, 8)

                        Text("LocalFrontier is free and open source, with no ads and no tracking. It is built by an independent developer at ThinkOff, and the test phones, compute and tools behind it are paid out of his own pocket. If the app is useful to you, a small tip helps keep it going.")
                            .font(.subheadline)
                            .foregroundStyle(TFTheme.textSoft)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        if tipJar.thanks {
                            VStack(spacing: 8) {
                                Image(systemName: "heart.fill")
                                    .font(.system(size: 30))
                                    .foregroundStyle(TFTheme.accentGradient)
                                Text("Thank you for supporting LocalFrontier!")
                                    .font(.headline)
                                    .foregroundStyle(.white)
                                Text("Your tip goes straight into keeping the app going.")
                                    .font(.footnote)
                                    .foregroundStyle(TFTheme.textMuted)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(16)
                            .background(TFTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(TFTheme.hotpink.opacity(0.4), lineWidth: 1))
                        }

                        VStack(spacing: 10) {
                            ForEach(tipJar.products, id: \.id) { product in
                                Button {
                                    Task { await tipJar.buy(product) }
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(product.displayName)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.white)
                                            if !product.description.isEmpty {
                                                Text(product.description)
                                                    .font(.caption)
                                                    .foregroundStyle(TFTheme.textMuted)
                                            }
                                        }
                                        Spacer()
                                        if tipJar.purchasing == product.id {
                                            ProgressView().tint(.white)
                                        } else {
                                            Text(product.displayPrice)
                                                .font(.subheadline.weight(.bold))
                                                .foregroundStyle(.white)
                                                .padding(.horizontal, 14).padding(.vertical, 7)
                                                .background(TFTheme.userBubbleGradient, in: Capsule())
                                        }
                                    }
                                    .padding(.horizontal, 14).padding(.vertical, 12)
                                    .background(TFTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(TFTheme.border, lineWidth: 1))
                                }
                                .buttonStyle(.plain)
                                // "Buy" keeps Voice Remote from pressing it for its first word; not every price has a sign.
                                .accessibilityInputLabels(["Buy \(product.displayName)", "\(product.displayName), \(product.displayPrice)"])
                                .disabled(tipJar.purchasing != nil)
                            }
                        }

                        if let problem = tipJar.problem {
                            Text(problem)
                                .font(.footnote)
                                .foregroundStyle(TFTheme.textMuted)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle("Support LocalFrontier")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }.tint(TFTheme.hotpink)
                }
            }
        }
        .preferredColorScheme(.dark)
        .onDisappear { tipJar.thanks = false; tipJar.problem = nil }
    }
}
