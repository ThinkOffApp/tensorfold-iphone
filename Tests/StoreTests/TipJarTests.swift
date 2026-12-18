import StoreKitTest
import SwiftUI
import XCTest
@testable import TensorFold

/// The tip jar against StoreKit's local test store (Resources/StoreKit/Tips.storekit): no App Store account, no money.
@MainActor
final class TipJarTests: XCTestCase {
    func testThreeTipsLoadShowAndThank() async throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Tips", withExtension: "storekit"))
        let session = try SKTestSession(contentsOf: url)
        session.clearTransactions()
        session.resetToDefaultState()
        session.disableDialogs = true

        let jar = TipJar()
        await jar.load()
        guard !jar.products.isEmpty else { return XCTFail("the test store returned no products") }
        XCTAssertEqual(jar.products.map(\.id), TipJar.productIDs, "three tips, cheapest first")
        XCTAssertEqual(jar.products.map(\.price), [3, 10, 20])

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let root = try XCTUnwrap(scene.windows.first?.rootViewController)
        // A fresh simulator shows the welcome sheet first; the tips go on top of whatever is up.
        try await Task.sleep(nanoseconds: 2_000_000_000)
        var top = root
        while let next = top.presentedViewController { top = next }
        let tips = UIHostingController(rootView: TipJarView(tipJar: jar))
        top.present(tips, animated: false)
        XCTAssertTrue(top.presentedViewController === tips, "the tip screen is up")
        defer { tips.dismiss(animated: false) }
        // TIP_HOLD (seconds) keeps the screen up for a screenshot: TEST_RUNNER_TIP_HOLD=20 xcodebuild test ...
        let hold = Double(ProcessInfo.processInfo.environment["TIP_HOLD"] ?? "") ?? 0
        if hold > 0 {
            print("TIP SCREEN SHOWN")
            try await Task.sleep(nanoseconds: UInt64(hold * 1_000_000_000))
        }

        await jar.buy(jar.products[0])
        XCTAssertNil(jar.problem)
        XCTAssertTrue(jar.thanks, "a finished tip says thank you")
        XCTAssertNil(jar.purchasing)
        if hold > 0 {
            print("THANKS SHOWN")
            try await Task.sleep(nanoseconds: UInt64(hold * 1_000_000_000))
        }
    }
}
