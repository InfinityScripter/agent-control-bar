import Foundation

// Every outgoing request is intercepted, including an unexpected hostname.
final class CursorResponse: URLProtocol {
    static let apiKey = "test-only-durable-key"
    static let token = "test-only-exchanged-token"
    static var replies: [(Int, String)] = []
    static var count = 0

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let exchange = Self.count == 0
        Self.count += 1
        let endpoint = exchange ? "/auth/exchange_user_api_key" : "/aiserver.v1.DashboardService/GetCurrentPeriodUsage"
        precondition(request.url?.absoluteString == "https://api2.cursor.sh" + endpoint)
        precondition(request.httpMethod == "POST")
        precondition(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        precondition(request.value(forHTTPHeaderField: "Accept") == "application/json")
        let authorization = exchange ? Self.apiKey : Self.token
        precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + authorization)
        precondition(request.value(forHTTPHeaderField: "Connect-Protocol-Version") == (exchange ? nil : "1"))
        precondition(request.value(forHTTPHeaderField: "X-Cursor-Client-Type") == (exchange ? nil : "cli"))
        if !exchange {
            precondition(!(request.allHTTPHeaderFields ?? [:]).values.contains { $0.contains(Self.apiKey) })
        }
        let bytes: Data
        if let body = request.httpBody {
            bytes = body
        } else {
            let stream = request.httpBodyStream!
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 32)
            let n = stream.read(&buffer, maxLength: buffer.count)
            precondition(n >= 0)
            bytes = Data(buffer.prefix(n))
        }
        precondition(bytes == Data("{}".utf8))
        let (code, json) = Self.replies.removeFirst()
        let response = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!
        client!.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client!.urlProtocol(self, didLoad: Data(json.utf8))
        client!.urlProtocolDidFinishLoading(self)
    }
}

let config = URLSessionConfiguration.ephemeral
config.protocolClasses = [CursorResponse.self]
let session = URLSession(configuration: config)
let exchanged = (200, #"{"accessToken":"test-only-exchanged-token"}"#)
let cases: [([(Int, String)], ModelServiceUsageError?)] = [
    ([exchanged, (200, #"{"planUsage":{"totalPercentUsed":42}}"#)], nil),
    ([(401, "{}")], .unauthorized),
    ([exchanged, (403, "{}")], .unauthorized),
    ([(200, #"{"accessToken":"bad\ntoken"}"#)], .invalidResponse),
    ([exchanged, (200, "not json")], .invalidResponse),
    ([(307, "{}")], .unavailable),
]
for (replies, error) in cases {
    CursorResponse.replies = replies
    CursorResponse.count = 0
    do {
        let result = try await ServiceUsage.fetchUsage(for: .cursor, key: CursorResponse.apiKey, session: session)
        precondition(error == nil && result.metrics.first?.value == "42% used")
    } catch let actual as ModelServiceUsageError {
        precondition(actual == error)
    }
    precondition(CursorResponse.replies.isEmpty)
}
session.invalidateAndCancel()
print("Cursor usage transport checks passed (\(cases.count) cases).")
