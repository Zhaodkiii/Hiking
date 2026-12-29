@preconcurrency import GoogleSignIn
import UIKit
import CryptoKit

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

    @MainActor static func handle(_ url: URL) -> Bool {
        guard let id = clientID, url.scheme == scheme(id) else { return false }
        return GIDSignIn.sharedInstance.handle(url)
    }

    @MainActor static func authorize() async throws -> GoogleAuthorization {
        guard let id = clientID,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive && $0.keyWindow != nil }),
              var presenter = scene.keyWindow?.rootViewController else { throw URLError(.badURL) }
        while let next = presenter.presentedViewController { presenter = next }
        let device = try SupportKeychain.getOrCreatePersistentDeviceID()
        let verifier = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).base64EncodedString() }
        let binding = [Bundle.main.bundleIdentifier ?? "", device, verifier].joined(separator: ":")
        let nonce = Data(SHA256.hash(data: Data(binding.utf8))).base64EncodedString()
        let sdk = GIDSignIn.sharedInstance
        sdk.configuration = GIDConfiguration(clientID: id)
        do {
            let result = try await sdk.signIn(withPresenting: presenter, hint: nil,
                                              additionalScopes: nil, nonce: nonce)
            // Keep only the application's own session after the exchange.
            defer { sdk.signOut() }
            guard let token = result.user.idToken?.tokenString, !token.isEmpty else {
                throw URLError(.badServerResponse)
            }
            return GoogleAuthorization(idToken: token, codeVerifier: verifier)
        } catch let error as NSError where error.domain == GIDSignInError.errorDomain &&
            error.code == GIDSignInError.canceled.rawValue {
            throw CancellationError()
        }
    }
}
