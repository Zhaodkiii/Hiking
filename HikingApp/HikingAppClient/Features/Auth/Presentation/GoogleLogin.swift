import AuthenticationServices
import CryptoKit
import SwiftUI

struct LoginMarket {
    let country: String
    var phone: Bool { country == "CN" }
    // Explicit rollout markets; an unknown region must never enable a provider.
    private static let googleMarkets = Set("""
    AD AE AL AM AR AT AU AZ BA BD BE BG BH BN BO BR BT BW BZ CA CH CL CO CR CY CZ DE DK DO DZ
    EC EE EG ES FI FR GB GE GH GR GT HK HN HR HU ID IE IL IN IS IT JO JP KE KH KR KW KZ LA LB
    LI LK LT LU LV MA MC MD ME MK MN MO MT MU MV MX MY NG NL NO NP NZ OM PA PE PH PK PL PT PY
    QA RO RS SA SE SG SI SK SV TH TN TR TW UA US UY UZ VN ZA
    """.split(whereSeparator: { $0.isWhitespace }).map(String.init))
    var google: Bool { Self.googleMarkets.contains(country) && GoogleLogin.clientID != nil }
}

enum GoogleLogin {
    static var clientID: String? {
        guard let id = Bundle.main.object(forInfoDictionaryKey: "GoogleIOSClientID") as? String,
              id.hasSuffix(".apps.googleusercontent.com"),
              let types = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]],
              types.contains(where: { ($0["CFBundleURLSchemes"] as? [String])?.contains(scheme(id)) == true })
        else { return nil }
        return id
    }

    private static func scheme(_ id: String) -> String {
        id.split(separator: ".").reversed().joined(separator: ".")
    }

    private static func encoded(_ bytes: Data) -> String {
        bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private static func random() -> String {
        SymmetricKey(size: .bits256).withUnsafeBytes { encoded(Data($0)) }
    }

    @MainActor static func authorize(using browser: WebAuthenticationSession) async throws -> GoogleAuthorization {
        guard let id = clientID else { throw URLError(.badURL) }
        let callback = scheme(id)
        let verifier = random(), state = random(), nonce = random()
        var url = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        url.queryItems = [
            URLQueryItem(name: "client_id", value: id),
            URLQueryItem(name: "redirect_uri", value: callback + ":/oauth2redirect"),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "openid"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "nonce", value: nonce),
            URLQueryItem(name: "code_challenge", value: encoded(Data(SHA256.hash(data: Data(verifier.utf8))))),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "prompt", value: "select_account")
        ]
        guard let start = url.url else { throw URLError(.badURL) }
        let result = try await browser.authenticate(using: start, callbackURLScheme: callback)
        guard result.scheme == callback, result.host == nil, result.path == "/oauth2redirect",
              let items = URLComponents(url: result, resolvingAgainstBaseURL: false)?.queryItems,
              items.filter({ $0.name == "state" }).map(\.value) == [state],
              !items.contains(where: { $0.name == "error" }),
              let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty
        else { throw URLError(.badServerResponse) }
        return GoogleAuthorization(authorizationCode: code, codeVerifier: verifier, nonce: nonce)
    }
}
