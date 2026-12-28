import Foundation

/// Why a request got no answer.
public enum NetCore {
    /// True when the phone itself has no connection. A slow or unreachable service is not that.
    public static func noConnection(_ error: Error) -> Bool {
        switch (error as? URLError)?.code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff, .callIsActive: return true
        default: return false
        }
    }
}
