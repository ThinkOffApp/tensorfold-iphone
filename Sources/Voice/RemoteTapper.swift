#if os(iOS) && VOICE_REMOTE
import Accessibility
import SwiftUI
import UIKit

/// Presses a button by its name for Voice Remote (RemoteTap decides which one is meant). In this app through what iOS
/// offers to assistive technology; in another app, whose screen no app can see, with iOS's own search for buttons.
/// Names and what was said are never logged, only how many buttons there were.
@MainActor
enum RemoteTapper {
    /// The order in what was said, or nil. `atChat`: said at the chat's own microphone, where it is a question for the chat
    /// when there is no such button.
    static func order(for said: String, inFront: Bool, atChat: Bool = false) -> PendantHIDCore.RemoteOrder? {
        guard let order = RemoteTap.order(for: said) else { return nil }
        // Behind other apps a longer name is more often talk in the room ("press the matter further").
        guard inFront else { return order.isClear && order.name.split(separator: " ").count <= 2 ? .tap(order) : nil }
        if case .none = RemoteTap.match(order, among: buttons().map(\.what)) { return atChat || !order.isClear ? nil : .tap(order) }
        return .tap(order)
    }

    /// What came of it, for the remote's note; "🖱" at the start means that it worked. nil: switched off in the middle.
    static func press(_ order: RemoteTap.Order) async -> String? {
        UIApplication.shared.applicationState == .active ? await pressHere(order) : await pressElsewhere(order)
    }

    // MARK: This app

    private struct Found {
        let what: RemoteTap.Button
        let press: () -> Bool
    }

    private static func pressHere(_ order: RemoteTap.Order) async -> String {
        var all = buttons(), match = RemoteTap.match(order, among: all.map(\.what))
        // SwiftUI may begin its list only when it is asked for the first time.
        for _ in 0..<2 where match == .none {
            try? await Task.sleep(for: .milliseconds(250))
            all = buttons()
            match = RemoteTap.match(order, among: all.map(\.what))
        }
        var listed = false
        if #available(iOS 27.0, *) { listed = AccessibilitySettings.isApplicationAccessibilityEnabled }
        EventLog.add("voice remote: \(all.count) buttons by name, list \(listed ? "on" : "off or unknown")")
        switch match {
        case .none: return listed ? "No button with that name is on the screen." : "No button with that name was found. Turn on AssistiveTouch to press more buttons by name."
        case .several: return "More than one button here has that name. Nothing was pressed."
        case .needsFullName: return "Say the full name of a button that sends, deletes, buys or shares."
        case .found(let same):
            // The same button can be there twice, as iOS's element and as the bar's own item: the first that answers.
            if same.contains(where: { all[$0].press() }) { return "🖱 Pressed the button" }
            // A bar's button with a picture answers only as the bar's item, which may have no name.
            let place = all[same[0]].what.frame
            if let item = barItems().first(where: { barFrame($0).contains(CGPoint(x: place.midX, y: place.midY)) }), press(item) { return "🖱 Pressed the button" }
            // The buttons of an alert or an open menu.
            return "This button cannot be pressed by name. Move the pointer onto it and say “tap”."
        }
    }

    private static var windows: [UIWindow] {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.filter { $0.activationState == .foregroundActive }
            .flatMap(\.windows).filter { !$0.isHidden }
    }

    /// The buttons on the screen, without those that are switched off, hidden from assistive technology or behind a sheet.
    /// SwiftUI draws a whole page in one view, so what it draws over a button of the same page is not noticed: the covered
    /// part needs accessibilityHidden, as in CanvasView. SwiftUI lists its own only while an assistive technology such as
    /// AssistiveTouch is on, which the board's pointer needs anyway; without it the bars' buttons are left ("Done").
    private static func buttons() -> [Found] {
        var out: [Found] = [], seen = Set<ObjectIdentifier>()
        func look(_ o: NSObject, in window: UIWindow, host above: UIView, depth: Int) {
            guard depth < 80, seen.count < 5_000, seen.insert(ObjectIdentifier(o)).inserted else { return }
            let view = o as? UIView, host = view ?? above
            if let view, view.isHidden || view.alpha < 0.01 { return }
            if o.isAccessibilityElement, isButton(o), isInFront(o.accessibilityFrame, host, window) {
                let names = ([o.accessibilityLabel].compactMap { $0 } + (o.accessibilityUserInputLabels ?? [])).filter { !$0.isEmpty }
                if !names.isEmpty { out.append(Found(what: .init(names: names, frame: o.accessibilityFrame)) { o.accessibilityActivate() }) }
            }
            var inside = (o.accessibilityElements ?? []) + (o.automationElements ?? [])
            let count = o.accessibilityElementCount()
            if count != NSNotFound, (1..<1_000).contains(count) { inside += (0..<count).compactMap(o.accessibilityElement(at:)) }
            for case let next as NSObject in inside + (view?.subviews ?? []) { look(next, in: window, host: host, depth: depth + 1) }
        }
        for w in windows { look(w, in: w, host: w, depth: 0) }
        for item in barItems() {
            let names = [item.title, item.accessibilityLabel].compactMap { $0 }.filter { !$0.isEmpty }
            if !names.isEmpty { out.append(Found(what: .init(names: names, frame: barFrame(item))) { press(item) }) }
        }
        return out
    }

    private static func isButton(_ o: NSObject) -> Bool {
        let traits = o.accessibilityTraits
        guard !traits.contains(.notEnabled), !traits.contains(.keyboardKey) else { return false }
        return traits.contains(.button) || traits.contains(.link) || traits.contains(.toggleButton) || o is UIControl
    }

    /// The buttons behind an open sheet are listed as well: a touch in the middle has to reach this one's own view.
    private static func isInFront(_ frame: CGRect, _ host: UIView, _ window: UIWindow) -> Bool {
        guard !frame.isEmpty, let screen = window.windowScene?.screen else { return false }
        let middle = window.convert(CGPoint(x: frame.midX, y: frame.midY), from: screen.coordinateSpace)
        guard window.bounds.contains(middle), let hit = window.hitTest(middle, with: nil) else { return false }
        return hit.isDescendant(of: host) || host.isDescendant(of: hit)
    }

    /// The buttons in the bars of what is in front, a sheet before the page behind it.
    private static func barItems() -> [UIBarButtonItem] {
        guard var top = (windows.first(where: \.isKeyWindow) ?? windows.first)?.rootViewController else { return [] }
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        var out: [UIBarButtonItem] = []
        func look(_ c: UIViewController) {
            guard c.viewIfLoaded?.window != nil else { return }   // a page further back in the navigation
            let n = c.navigationItem
            let groups = (n.leadingItemGroups + n.centerItemGroups + n.trailingItemGroups).flatMap(\.barButtonItems)
            for item in (n.leftBarButtonItems ?? []) + (n.rightBarButtonItems ?? []) + groups + (c.toolbarItems ?? [])
            where item.isEnabled && !item.isHidden && !out.contains(where: { $0 === item }) { out.append(item) }
            c.children.forEach(look)
        }
        look(top)
        return out
    }

    private static func barFrame(_ item: UIBarButtonItem) -> CGRect {
        guard let window = windows.first(where: \.isKeyWindow) ?? windows.first, let screen = window.windowScene?.screen,
              let frame = item.frame(in: window) else { return .null }
        return window.convert(frame, to: screen.coordinateSpace)
    }

    private static func press(_ item: UIBarButtonItem) -> Bool {
        if let action = item.primaryAction { action.performWithSender(item, target: nil); return true }
        guard let action = item.action else { return false }
        return UIApplication.shared.sendAction(action, to: item.target, from: item, for: nil)
    }

    // MARK: Another app (try-out)

    static let elsewhereKey = "tf.remoteTapElsewhere"

    /// iOS's Full Keyboard Access has a search for buttons: Tab and F, the name, Enter. Apple documents Tab and F; that
    /// Enter then presses the button was read in iOS 27.0, not seen (27 Dec 2026), and no app can tell whether the setting is
    /// on. Without it the name and an Enter go into whatever text field has the cursor, hence a switch that begins off.
    /// Removing this function, RemoteTapSwitch and RemoteTap.elsewhere takes the try-out away.
    private static func pressElsewhere(_ order: RemoteTap.Order) async -> String? {
        guard UserDefaults.standard.bool(forKey: elsewhereKey) else { return "In other apps, move the pointer onto the button and say “tap”." }
        guard RemoteTap.elsewhere.contains(order.name) else {
            return "In other apps, only \(RemoteTap.elsewhere.map(\.capitalized).formatted()) can be pressed by name so far. For another button, move the pointer onto it and say “tap”."
        }
        func board(_ action: String, _ text: String) async -> Bool {
            if text == "tab+f" { return (try? await PendantHIDBridge.shared.send("key tab+f"))?.ok == true }   // no key of the chat's tool
            let call = AgentToolsCore.Call(name: PendantHIDCore.toolName, args: ["action": action, "text": text])
            return await PendantHIDBridge.shared.run(call).shown.hasPrefix("🖱")
        }
        // iOS moves to the button 0.15 s after the last letter.
        for (action, text, wait) in [("key", "tab+f", 500), ("type", order.name, 600), ("key", "enter", 0)] {
            guard VoiceRemote.shared.on else { return nil }
            // This app is on the screen again, or a panel over it: the name and Enter would go into the chat.
            guard UIApplication.shared.applicationState == .background else { return "Stopped: no other app is in front now." }
            guard await board(action, text) else { return "The board did not answer." }
            try? await Task.sleep(for: .milliseconds(wait))
        }
        return "🖱 Looked for the button. If nothing happened, turn on Full Keyboard Access in iPhone Settings, Accessibility, Keyboards & Typing."
    }
}

/// The switch for the try-out in other apps, for the Voice Remote section of PendantHIDView.
struct RemoteTapSwitch: View {
    @AppStorage(RemoteTapper.elsewhereKey) private var on = false

    var body: some View {
        Text("In this app, “tap Done” presses the button with that name.")
            .font(.footnote).foregroundStyle(.secondary)
        Toggle("Tap buttons by name in other apps (try-out)", isOn: $on)
        Text("Works for \(RemoteTap.elsewhere.map(\.capitalized).formatted()). First turn on Full Keyboard Access in iPhone Settings, Accessibility, Keyboards & Typing. Without it the name is typed as text and Enter is pressed, which can send it as a message.")
            .font(.footnote).foregroundStyle(.secondary)
    }
}
#endif
