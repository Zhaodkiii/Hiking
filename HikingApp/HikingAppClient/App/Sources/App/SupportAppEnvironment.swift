typealias AppEnvironment = SupportAppEnvironment

import Foundation

enum SupportAppEnvironment: String, CaseIterable, Sendable {
    case debug
    case staging
    case production

    /// 图片预览开关：.quickLook 系统弹窗，.secondCamera 相机风格全屏。修改后重新运行。
    static let imagePreviewStyle: ImagePreviewStyle = .secondCamera

    /// 地点页找同行：.timeline2D 换装形象时间轴，.game3D 原互动广场。修改后重新运行。
    static let destinationPlazaStyle: DestinationPlazaStyle = .timeline2D

    enum DestinationPlazaStyle: Sendable {
        case timeline2D
        case game3D
    }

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
            return URL(string: "https://diary-dev.dreamwhale.top/hiking")!
        case .staging, .production:
            return URL(string: "https://diary-dev.dreamwhale.top/hiking")!

//            return URL(string: "https://api.dreamwhale.top")!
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
