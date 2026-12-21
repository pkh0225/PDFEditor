import Foundation

/// 문서마다 원본과 별도의 복구 사본을 보관한다.
enum RecoveryStore {
    private struct Metadata: Codable {
        let source: URL?
        let date: Date
    }

    private static let legacyID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
    private static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PDFEditor/Recovery", isDirectory: true)
    }

    private static func folder(_ id: UUID) -> URL {
        id == legacyID ? root : root.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    static func save(_ data: Data, source: URL?, id: UUID) throws {
        let directory = folder(id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let metadata = try JSONEncoder().encode(Metadata(source: source, date: .now))
        try metadata.write(to: directory.appendingPathComponent("Metadata.json"), options: .atomic)
        try data.write(to: directory.appendingPathComponent("Document.pdf"), options: .atomic)
    }

    static func read(_ id: UUID) -> (data: Data, source: URL?, date: Date)? {
        let directory = folder(id)
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("Document.pdf")),
              let metadata = try? JSONDecoder().decode(Metadata.self, from: Data(contentsOf: directory.appendingPathComponent("Metadata.json"))) else { return nil }
        return (data, metadata.source, metadata.date)
    }

    static func availableIDs() -> [UUID] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        let ids = folders.compactMap { UUID(uuidString: $0.lastPathComponent) }
        return ([legacyID] + ids).filter { read($0) != nil }
    }

    static func clear(_ id: UUID) {
        if id == legacyID {
            for name in ["Document.pdf", "Metadata.json"] {
                try? FileManager.default.removeItem(at: root.appendingPathComponent(name))
            }
        }
        else {
            try? FileManager.default.removeItem(at: folder(id))
        }
    }
}
