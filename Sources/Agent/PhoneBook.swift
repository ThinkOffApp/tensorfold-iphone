#if os(iOS)
import Contacts
import UIKit

/// The iPhone's contacts for "call Margit" (CallCore decides who is meant). Read at the moment of the request, kept
/// nowhere, and never in the log.
enum PhoneBook {
    /// Only an iPhone has a phone; an iPad's "Call" would go nowhere.
    static var canCall: Bool { UIDevice.current.userInterfaceIdiom == .phone }

    enum Access { case open, some, refused, notAsked }
    static var access: Access {
        let s = CNContactStore.authorizationStatus(for: .contacts)
        if #available(iOS 18.0, *), s == .limited { return .some }
        switch s {
        case .authorized: return .open
        case .notDetermined: return .notAsked
        default: return .refused
        }
    }

    /// Asks once; iOS remembers the answer.
    static func ask() async -> Access {
        if access == .notAsked { _ = try? await CNContactStore().requestAccess(for: .contacts) }
        return access
    }

    static func entries() async -> [CallCore.Entry] {
        await Task.detached(priority: .userInitiated) {
            var out: [CallCore.Entry] = []
            let keys: [CNKeyDescriptor] = [CNContactFormatter.descriptorForRequiredKeys(for: .fullName), CNContactNicknameKey as CNKeyDescriptor,
                                           CNContactOrganizationNameKey as CNKeyDescriptor, CNContactPhoneNumbersKey as CNKeyDescriptor]
            try? CNContactStore().enumerateContacts(with: CNContactFetchRequest(keysToFetch: keys)) { c, _ in
                guard !c.phoneNumbers.isEmpty else { return }
                let person = (CNContactFormatter.string(from: c, style: .fullName) ?? "").trimmingCharacters(in: .whitespaces)
                let name = person.isEmpty ? c.organizationName : person   // a company has no person's name
                for n in c.phoneNumbers {
                    out.append(CallCore.Entry(id: c.identifier, name: name, nick: c.nickname, number: n.value.stringValue,
                                              kind: CallCore.kindOf(n.label ?? "")))
                }
            }
            return out
        }.value
    }

    static func nobody(_ who: String, _ access: Access) -> String {
        switch access {
        case .refused, .notAsked: return "I can't see your contacts. You can allow it in Settings, Apps, LocalFrontier."
        case .some: return "I didn't find \(who) in the contacts you let me see."
        case .open: return "I didn't find \(who) in your contacts."
        }
    }
}
#endif
