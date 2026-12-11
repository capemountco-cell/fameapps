import Foundation

public struct CueLine: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var text: String
    public var category: String
}

public struct CueCatalog: Codable, Equatable, Sendable {
    public var version: Int
    public var cues: [CueLine]

    public init(version: Int, cues: [CueLine]) {
        self.version = version
        self.cues = cues
    }

    public var ids: Set<String> { Set(cues.map(\.id)) }

    public func line(_ id: String) -> CueLine? { cues.first { $0.id == id } }

    public static func decode(_ data: Data) throws -> CueCatalog {
        try JSONDecoder().decode(CueCatalog.self, from: data)
    }
}
