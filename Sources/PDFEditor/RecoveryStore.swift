import Foundation

/// 원본 파일과 별도로 마지막 편집 사본을 보관한다.
enum RecoveryStore {
    private struct Metadata: Codable {
        let source: URL?
        let date: Date
    }

    private static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PDFEditor/Recovery", isDirectory: true)
    }

    private static var pdf: URL { folder.appendingPathComponent("Document.pdf") }
    private static var info: URL { folder.appendingPathComponent("Metadata.json") }

    static func save(_ data: Data, source: URL?) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let metadata = try JSONEncoder().encode(Metadata(source: source, date: .now))
        try metadata.write(to: info, options: .atomic)
        try data.write(to: pdf, options: .atomic)
    }

    static func read() -> (data: Data, source: URL?, date: Date)? {
        guard let data = try? Data(contentsOf: pdf),
              let metadata = try? JSONDecoder().decode(Metadata.self, from: Data(contentsOf: info)) else { return nil }
        return (data, metadata.source, metadata.date)
    }

    static func clear() {
        try? FileManager.default.removeItem(at: folder)
    }
}
