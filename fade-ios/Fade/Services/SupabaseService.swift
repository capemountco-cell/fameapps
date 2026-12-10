import Foundation
import Security

enum AppConfig {
    /// Public project URL and anon key (safe to ship; RLS protects data).
    /// The service-role key, OpenAI and ElevenLabs keys live only in
    /// Supabase Edge Function secrets.
    static let supabaseURL = URL(string: "https://qxicmbqqyedtggaowvrr.supabase.co")!
    static let supabaseAnonKey = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InF4aWNtYnFxeWVkdGdnYW93dnJyIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTQxNTM1MDAsImV4cCI6MjEwOTcyOTUwMH0.-Maqm6RtG8nLqHyNa1OPo1kE5yQbgYOwlYatvZsHeV0"

    static var appVersion: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(v) (\(b))"
    }
}

struct AuthSession: Codable, Equatable {
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date
    var userID: String
    var email: String
}

enum SupabaseError: LocalizedError {
    case http(Int, String)
    case notSignedIn
    case decoding(String)

    var errorDescription: String? {
        switch self {
        case .http(let code, let body):
            if let msg = Self.message(from: body) { return msg }
            return "Server error \(code)."
        case .notSignedIn: return "You're signed out. Sign in again."
        case .decoding(let s): return "Unexpected response: \(s)"
        }
    }

    var isAuthError: Bool {
        if case .http(let c, _) = self { return c == 401 || c == 403 }
        if case .notSignedIn = self { return true }
        return false
    }

    static func message(from body: String) -> String? {
        guard let d = body.data(using: .utf8),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        return (j["msg"] ?? j["message"] ?? j["error_description"] ?? j["error"]) as? String
    }
}

/// Small hand-written Supabase client: GoTrue email OTP auth, PostgREST and
/// Edge Functions. No third-party dependencies.
final class SupabaseService: @unchecked Sendable {
    static let shared = SupabaseService()

    private let base = AppConfig.supabaseURL
    private let anon = AppConfig.supabaseAnonKey
    private let urlSession: URLSession
    private let lock = NSLock()
    private var _session: AuthSession?
    private var refreshTask: Task<AuthSession, Error>?

    var session: AuthSession? {
        lock.lock(); defer { lock.unlock() }
        return _session
    }

    init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 20
        cfg.waitsForConnectivity = false
        urlSession = URLSession(configuration: cfg)
        _session = Keychain.load()
    }

    private func setSession(_ s: AuthSession?) {
        lock.lock(); _session = s; lock.unlock()
        if let s { Keychain.save(s) } else { Keychain.delete() }
    }

    // MARK: Auth (email one-time code)

    func sendCode(email: String) async throws {
        var req = request(path: "auth/v1/otp", method: "POST", auth: false)
        req.httpBody = try JSONSerialization.data(withJSONObject: ["email": email, "create_user": true] as [String: Any])
        _ = try await send(req)
    }

    func verify(email: String, code: String) async throws -> AuthSession {
        var req = request(path: "auth/v1/verify", method: "POST", auth: false)
        req.httpBody = try JSONSerialization.data(withJSONObject: ["type": "email", "email": email, "token": code])
        let data = try await send(req)
        let s = try parseSession(data, fallbackEmail: email)
        setSession(s)
        return s
    }

    func signOut() async {
        if session != nil {
            let req = request(path: "auth/v1/logout", method: "POST", auth: true)
            _ = try? await send(req)
        }
        setSession(nil)
    }

    private func parseSession(_ data: Data, fallbackEmail: String) throws -> AuthSession {
        guard let j = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = j["access_token"] as? String,
              let refresh = j["refresh_token"] as? String else {
            throw SupabaseError.decoding(String(data: data, encoding: .utf8) ?? "")
        }
        let expiresIn = (j["expires_in"] as? Double) ?? 3600
        let user = j["user"] as? [String: Any]
        return AuthSession(accessToken: access, refreshToken: refresh,
                           expiresAt: Date().addingTimeInterval(expiresIn - 60),
                           userID: user?["id"] as? String ?? "",
                           email: user?["email"] as? String ?? fallbackEmail)
    }

    /// A valid access token, refreshing it if it is about to expire.
    func validSession() async throws -> AuthSession {
        guard let s = session else { throw SupabaseError.notSignedIn }
        if s.expiresAt > Date() { return s }
        return try await refresh()
    }

    @discardableResult
    func refresh() async throws -> AuthSession {
        if let t = lockRead({ refreshTask }) { return try await t.value }
        guard let current = session else { throw SupabaseError.notSignedIn }
        let task = Task<AuthSession, Error> {
            var req = self.request(path: "auth/v1/token", method: "POST", auth: false, query: [URLQueryItem(name: "grant_type", value: "refresh_token")])
            req.httpBody = try JSONSerialization.data(withJSONObject: ["refresh_token": current.refreshToken])
            do {
                let data = try await self.send(req)
                let s = try self.parseSession(data, fallbackEmail: current.email)
                self.setSession(s)
                return s
            } catch let e as SupabaseError {
                if case .http(let c, _) = e, (400...403).contains(c) {
                    self.setSession(nil)
                    throw SupabaseError.notSignedIn
                }
                throw e
            }
        }
        setRefreshTask(task)
        defer { setRefreshTask(nil) }
        return try await task.value
    }

    private func setRefreshTask(_ t: Task<AuthSession, Error>?) {
        lock.lock(); refreshTask = t; lock.unlock()
    }

    private func lockRead<T>(_ f: () -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return f()
    }

    // MARK: REST / Functions

    func request(path: String, method: String, auth: Bool, query: [URLQueryItem] = [], token: String? = nil) -> URLRequest {
        var comps = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { comps.queryItems = query }
        var req = URLRequest(url: comps.url!)
        req.httpMethod = method
        req.setValue(anon, forHTTPHeaderField: "apikey")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        else if !auth { req.setValue("Bearer \(anon)", forHTTPHeaderField: "Authorization") }
        return req
    }

    @discardableResult
    func send(_ req: URLRequest) async throws -> Data {
        let (data, resp) = try await urlSession.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw SupabaseError.http(code, String(data: data, encoding: .utf8) ?? "")
        }
        return data
    }

    /// Sends an authenticated request, refreshing the token once on 401.
    func authed(path: String, method: String, query: [URLQueryItem] = [], body: Data? = nil, headers: [String: String] = [:]) async throws -> Data {
        var s = try await validSession()
        for attempt in 0..<2 {
            var req = request(path: path, method: method, auth: true, query: query, token: s.accessToken)
            req.httpBody = body
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            do {
                return try await send(req)
            } catch let e as SupabaseError where e.isAuthError && attempt == 0 {
                s = try await refresh()
            }
        }
        throw SupabaseError.notSignedIn
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .custom { date, enc in
            var c = enc.singleValueContainer()
            try c.encode(ISO8601DateFormatter.fade.string(from: date))
        }
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { dec in
            let c = try dec.singleValueContainer()
            let s = try c.decode(String.self)
            if let date = ISO8601DateFormatter.fade.date(from: s) ?? ISO8601DateFormatter.fadeNoFraction.date(from: s) {
                return date
            }
            // Postgres sends microseconds; trim to milliseconds and retry.
            let trimmed = s.replacingOccurrences(of: #"\.(\d{3})\d+"#, with: ".$1", options: .regularExpression)
            if let date = ISO8601DateFormatter.fade.date(from: trimmed) { return date }
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "bad date \(s)")
        }
        return d
    }()

    /// Upserts rows into a table (insert or merge on conflict).
    func upsert<T: Encodable>(_ table: String, _ rows: [T], onConflict: String, ignoreDuplicates: Bool = false) async throws {
        guard !rows.isEmpty else { return }
        let body = try Self.encoder.encode(rows)
        let resolution = ignoreDuplicates ? "ignore-duplicates" : "merge-duplicates"
        try await authed(path: "rest/v1/\(table)", method: "POST",
                         query: [URLQueryItem(name: "on_conflict", value: onConflict)],
                         body: body,
                         headers: ["Prefer": "resolution=\(resolution),return=minimal"])
    }

    func select<T: Decodable>(_ table: String, query: [URLQueryItem]) async throws -> [T] {
        let data = try await authed(path: "rest/v1/\(table)", method: "GET", query: query)
        do { return try Self.decoder.decode([T].self, from: data) }
        catch { throw SupabaseError.decoding(String(describing: error)) }
    }

    func delete(_ table: String, query: [URLQueryItem]) async throws {
        try await authed(path: "rest/v1/\(table)", method: "DELETE", query: query)
    }

    func invoke(_ function: String, body: [String: Any]) async throws -> Data {
        let data = try JSONSerialization.data(withJSONObject: body)
        return try await authed(path: "functions/v1/\(function)", method: "POST", body: data)
    }
}

extension ISO8601DateFormatter {
    static let fade: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    static let fadeNoFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
}

/// Stores the auth session in the Keychain (this device only).
enum Keychain {
    private static let service = "app.fade.coach.session"

    static func save(_ s: AuthSession) {
        guard let data = try? JSONEncoder().encode(s) else { return }
        delete()
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                                kSecValueData as String: data]
        SecItemAdd(q as CFDictionary, nil)
    }

    static func load() -> AuthSession? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return try? JSONDecoder().decode(AuthSession.self, from: d)
    }

    static func delete() {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        SecItemDelete(q as CFDictionary)
    }
}
