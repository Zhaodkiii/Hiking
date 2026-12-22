import Foundation

/// 传输层原始结果：响应体字节与 `HTTPURLResponse`（不做 JSON 解码）。
struct SupportTransportResponse: Sendable {
    let data: Data
    let httpResponse: HTTPURLResponse
}

/// 最底层 HTTP 发送抽象，便于单测注入 mock。
protocol SupportNetworkTransport: Sendable {
    func send(_ urlRequest: URLRequest) async throws -> SupportTransportResponse
}

/// 基于 `URLSession` 的默认实现：只返回字节与状态码，不解析业务 JSON。
struct URLSessionNetworkTransport: SupportNetworkTransport {
    let session: URLSession
    let logger: Logger

    /// 默认使用 `URLSession.shared` 与控制台日志。
    init(session: URLSession = .shared, logger: Logger = ConsoleLogger()) {
        self.session = session
        self.logger = logger
    }

    func send(_ urlRequest: URLRequest) async throws -> SupportTransportResponse {
        let request = urlRequest
        let verb = request.httpMethod ?? "GET"
        let method = ["GET", "HEAD", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"].contains(verb) ? verb : "OTHER"
        let privateRoute = NetworkLogSanitizer.privateRoute(request.url)
        let urlForLog = privateRoute ?? "/api/…"
        let requestId = privateRoute == nil
            ? (request.value(forHTTPHeaderField: "X-Request-ID").flatMap(UUID.init(uuidString:))?.uuidString ?? "-")
            : "-"

        logger.info(
            SupportNetworkingStrings.HTTPClient.outbound(
                method: method,
                url: urlForLog,
                requestId: requestId
            ),
            module: .network
        )

        let roundTripStart = Date()
        do {
            let (data, response) = try await session.data(for: request, delegate: nil)
            guard let httpResponse = response as? HTTPURLResponse else {
                throw SupportNetworkError.invalidResponse
            }
            let cost = Date().timeIntervalSince(roundTripStart)
            let responseByteCount = data.count
            logger.info(
                SupportNetworkingStrings.HTTPClient.inbound(
                    method: method,
                    url: urlForLog,
                    requestId: requestId,
                    statusCode: httpResponse.statusCode,
                    cost: cost,
                    responseByteCount: responseByteCount
                ),
                module: .network
            )
            return SupportTransportResponse(data: data, httpResponse: httpResponse)
        } catch let urlError as URLError {
            logger.warning(
                SupportNetworkingStrings.HTTPClient.failedRequest(
                    method: method,
                    url: urlForLog,
                    reason: "URLError(\(urlError.code.rawValue))"
                ),
                module: .network
            )
            throw SupportNetworkError.transport(urlError)
        } catch {
            logger.error(
                SupportNetworkingStrings.HTTPClient.failedRequest(
                    method: method,
                    url: urlForLog,
                    reason: "request failed"
                ),
                module: .network
            )
            throw error
        }
    }
}

// MARK: - 日志只使用固定路由分类，忽略动态路径、请求头、查询及正文

enum NetworkLogSanitizer {
    /// Never construct raw log strings for token refresh, chat payloads or signed objects.
    static func privateRoute(_ url: URL?) -> String? {
        guard let url else { return "<unknown>" }
        let path = url.pathComponents.map { $0.lowercased() }
        // OTP、设备注册和身份管理同样会携带验证码、设备密钥或新令牌。
        if path.contains(where: { ["auth", "otp", "accounts", "deactivation", "device"].contains($0) }) {
            return "/auth/…"
        }
        if path.contains("oss") || path.contains("files") { return "/oss/…" }
        if path.contains("notifications") { return "/notifications/…" }
        if path.contains("map-chat") { return "/map-chat/…" }
        if url.host?.lowercased().hasSuffix(".aliyuncs.com") == true { return "/oss/…" }
        return nil
    }
}
