import Foundation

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

enum SupabaseError: LocalizedError {
    case http(Int, String)
    case decoding(String)

    var errorDescription: String? {
        switch self {
        case .http(let code, let body):
            if let msg = Self.message(from: body) { return msg }
            return "Server error \(code)."
        case .decoding(let s): return "Unexpected response: \(s)"
        }
    }


    static func message(from body: String) -> String? {
        guard let d = body.data(using: .utf8),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        return (j["msg"] ?? j["message"] ?? j["error_description"] ?? j["error"]) as? String
    }
}

/// Small hand-written Supabase client: PostgREST and Edge Functions.
/// Internal MVP: no sign-in; every request uses the public anon key and the
/// fade_ tables allow the anon role. No third-party dependencies.
final class SupabaseService: @unchecked Sendable {
    static let shared = SupabaseService()

    private let base = AppConfig.supabaseURL
    private let anon = AppConfig.supabaseAnonKey
    private let urlSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 20
        cfg.waitsForConnectivity = false
        return URLSession(configuration: cfg)
    }()

    // MARK: REST / Functions

    func request(path: String, method: String, query: [URLQueryItem] = []) -> URLRequest {
        var comps = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { comps.queryItems = query }
        var req = URLRequest(url: comps.url!)
        req.httpMethod = method
        req.setValue(anon, forHTTPHeaderField: "apikey")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(anon)", forHTTPHeaderField: "Authorization")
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

    func authed(path: String, method: String, query: [URLQueryItem] = [], body: Data? = nil, headers: [String: String] = [:]) async throws -> Data {
        var req = request(path: path, method: method, query: query)
        req.httpBody = body
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        return try await send(req)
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
