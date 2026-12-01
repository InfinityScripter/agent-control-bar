import Foundation
import Security

enum ServiceUsage {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 8
        config.urlCredentialStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()

    static func key(for service: ModelService) throws -> String? {
        var query = try keychainQuery(for: service)
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let key = String(data: data, encoding: .utf8) else {
            throw ModelServiceUsageError.keychainUnavailable
        }
        return key
    }

    static func saveKey(_ key: String, for service: ModelService) throws {
        let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw ModelServiceUsageError.keyMissing }
        guard value.utf8.count <= 4096, value.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw ModelServiceUsageError.unauthorized
        }
        let query = try keychainQuery(for: service)
        let attributes = [kSecValueData as String: Data(value.utf8)]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw ModelServiceUsageError.keychainUnavailable }
        var item = query
        item[kSecValueData as String] = Data(value.utf8)
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
            throw ModelServiceUsageError.keychainUnavailable
        }
    }

    static func removeKey(for service: ModelService) throws {
        let query = try keychainQuery(for: service)
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw ModelServiceUsageError.keychainUnavailable
        }
    }

    static func fetch(for service: ModelService,
                      completion: @escaping @MainActor @Sendable (Result<ModelServiceUsage, ModelServiceUsageError>) -> Void) {
        @Sendable func finish(_ result: Result<ModelServiceUsage, ModelServiceUsageError>) {
            DispatchQueue.main.async { completion(result) }
        }
        let token: String
        do {
            guard let value = try key(for: service) else { finish(.failure(.keyMissing)); return }
            token = value
        } catch {
            finish(.failure(.keychainUnavailable))
            return
        }
        Task {
            do {
                finish(.success(try await fetchUsage(for: service, key: token, session: session)))
            } catch let error as ModelServiceUsageError {
                finish(.failure(error))
            } catch {
                finish(.failure(.unavailable))
            }
        }
    }

    static func fetchUsage(for service: ModelService, key: String, session: URLSession) async throws -> ModelServiceUsage {
        func request(_ endpoint: String, authorization: String, post: Bool = false,
                     connect: Bool = false) async throws -> Data {
            var request = URLRequest(url: URL(string: endpoint)!)
            request.httpMethod = post ? "POST" : "GET"
            request.setValue(authorization, forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            if post {
                request.httpBody = Data("{}".utf8)
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            if connect {
                request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
                request.setValue("cli", forHTTPHeaderField: "X-Cursor-Client-Type")
            }
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw ModelServiceUsageError.unavailable }
            if [401, 403].contains(http.statusCode) { throw ModelServiceUsageError.unauthorized }
            guard http.statusCode == 200 else { throw ModelServiceUsageError.unavailable }
            guard data.count <= 1_048_576 else { throw ModelServiceUsageError.invalidResponse }
            return data
        }

        let data: Data
        switch service {
        case .deepseek:
            data = try await request("https://api.deepseek.com/user/balance", authorization: "Bearer " + key)
        case .zai:
            data = try await request("https://api.z.ai/api/monitor/usage/quota/limit", authorization: key)
        case .cursor:
            let base = "https://api2.cursor.sh"
            let exchanged = try await request(base + "/auth/exchange_user_api_key",
                                              authorization: "Bearer " + key, post: true)
            struct Exchange: Decodable { let accessToken: String }
            guard let token = try? JSONDecoder().decode(Exchange.self, from: exchanged).accessToken,
                  !token.isEmpty, token.utf8.allSatisfy({ (33...126).contains($0) })
            else { throw ModelServiceUsageError.invalidResponse }
            data = try await request(base + "/aiserver.v1.DashboardService/GetCurrentPeriodUsage",
                                     authorization: "Bearer " + token, post: true, connect: true)
        default:
            throw ModelServiceUsageError.unavailable
        }
        return try ModelServiceUsage.decode(data, for: service)
    }

    private static func keychainQuery(for service: ModelService) throws -> [String: Any] {
        guard ServiceUsageBoard.services.contains(service), let bundleID = Bundle.main.bundleIdentifier else {
            throw ModelServiceUsageError.keychainUnavailable
        }
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: bundleID + ".model-services",
            kSecAttrAccount as String: service.rawValue,
        ]
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
