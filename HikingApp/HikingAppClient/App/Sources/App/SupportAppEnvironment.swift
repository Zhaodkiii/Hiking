typealias AppEnvironment = SupportAppEnvironment

import Foundation

enum SupportAppEnvironment: String, CaseIterable, Sendable {
    case debug
    case staging
    case production

    static let current: SupportAppEnvironment = {
        #if DEBUG
        return .debug
        #elseif STAGING
        return .staging
        #else
        return .production
        #endif
    }()

    var apiBaseURL: URL {
        switch self {
        case .debug:
            #if DEBUG
            if let raw = ProcessInfo.processInfo.environment["HIKING_API_BASE_URL"],
               let url = URL(string: raw), url.host != nil, ["http", "https"].contains(url.scheme ?? "") {
                return url
            }
            #endif
            return URL(string: "https://diary-dev.dreamwhale.top/hiking")!
        case .staging, .production:
            return URL(string: "https://api.dreamwhale.top")!
        }
    }

    var siteBaseURL: URL {
        switch self {
        case .debug:
            return URL(string: "https://www.dreamhua.top")!
        case .staging, .production:
            return URL(string: "https://www.dreamhua.top")!
        }
    }

    var privacyPolicyURL: URL { siteBaseURL.appending(path: "legal/privacy/") }
    var termsOfServiceURL: URL { siteBaseURL.appending(path: "legal/terms/") }

    var logLevel: LogLevel {
        switch self {
        case .debug, .staging: return .verbose
        case .production: return .error
        }
    }

    var subsystem: String {
        switch self {
        case .debug: return "HikingApp.Debug"
        case .staging: return "HikingApp.Staging"
        case .production: return "HikingApp"
        }
    }


}
