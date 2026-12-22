import AppKit
import PDFKit
import XCTest
@testable import PDFEditor

/// 암호 PDF 열기, 암호 설정·해제, 저장 후 보호 유지
@MainActor
final class ProtectionTests: XCTestCase {
    // MARK: - 열기

    func testWrongPasswordIsAskedAgain() throws {
        let model = PDFEditorModel()
        let url = try file(Fixture.aes256)
        answer([.type(["wrong"], "열기"), .type(["open"], "열기")]) { model.open(url: url) }
        XCTAssertEqual(model.entries.count, 2)
        XCTAssertEqual(model.entries.first?.page.string?.contains("SECRET1"), true)
        XCTAssertFalse(model.isEdited)
    }

    func testCancelledPasswordKeepsCurrentDocument() throws {
        let model = PDFEditorModel()
        let url = try file(Fixture.aes256)
        answer([.click("취소")]) { model.open(url: url) }
        XCTAssertNil(model.document)
    }

    /// 앱을 켜면서 연 암호 PDF를 취소해도 앱이 꺼지지 않아야 한다.
    func testCancellingAtLaunchDoesNotQuit() throws {
        let coordinator = DocumentCoordinator()
        let url = try file(Fixture.aes256)
        answer([.click("취소")]) { coordinator.open(url, in: nil) }
        XCTAssertFalse(coordinator.applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))

        // 문서 창을 열었다가 모두 닫으면 종료한다.
        coordinator.newTab(in: nil)
        XCTAssertFalse(coordinator.applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))
        let window = try XCTUnwrap(NSApp.windows.first { $0.delegate === coordinator && $0.isVisible })
        window.close()
        XCTAssertTrue(coordinator.applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))
    }

    func testKoreanPasswordFileStaysClosed() throws {
        let model = PDFEditorModel()
        let url = try file(Fixture.korean)
        answer([.type(["암호"], "열기"), .click("취소")]) { model.open(url: url) }
        XCTAssertNil(model.document)
    }

    // MARK: - 그냥 저장

    /// PDFKit은 AES-256 문서를 열기 암호로 열어 저장하면 암호를 풀어 버린다.
    func testPlainSaveKeepsPassword() throws {
        // PDFKit이 직접 만든 RC4 문서
        let plain = PDFDocument()
        plain.insert(try XCTUnwrap(ImagePageFactory.makeBlankPage()), at: 0)
        plain.insert(try XCTUnwrap(ImagePageFactory.makeBlankPage()), at: 1)
        let rc4 = try XCTUnwrap(plain.dataRepresentation(options: [
            PDFDocumentWriteOption.userPasswordOption: "open", PDFDocumentWriteOption.ownerPasswordOption: "owner",
        ]))
        let cases: [(String, Data, String, Bool)] = [
            ("rc4 open", rc4, "open", false), ("rc4 owner", rc4, "owner", false),
            ("aes128 open", try data(Fixture.aes128), "open", false), ("aes128 owner", try data(Fixture.aes128), "owner", false),
            ("aes256 open", try data(Fixture.aes256), "open", true), ("aes256 owner", try data(Fixture.aes256), "owner", true),
        ]
        for (name, source, password, rewrites) in cases {
            let (model, url) = try opened(source, password: password)
            // 두 번째 저장도 확인한다. 이때는 방식이 바뀐다는 안내를 다시 하지 않는다.
            for round in 0..<2 {
                model.rotateRight(try XCTUnwrap(model.entries.first))
                overwrite(model, notice: rewrites && round == 0)
                XCTAssertFalse(model.isEdited, name)
                let saved = try XCTUnwrap(PDFDocument(url: url), name)
                XCTAssertTrue(saved.isLocked, name)
                XCTAssertTrue(saved.unlock(withPassword: password), name)
                XCTAssertEqual(saved.pageCount, 2, name)
                XCTAssertEqual(saved.page(at: 0)?.rotation, 90 * (round + 1), name)
                if !rewrites {
                    for other in ["open", "owner"] {
                        XCTAssertTrue(try XCTUnwrap(PDFDocument(url: url)).unlock(withPassword: other), "\(name) \(other)")
                    }
                }
            }
        }
    }

    func testCancellingRewriteKeepsFile() throws {
        let source = try data(Fixture.aes256)
        let (model, url) = try opened(source, password: "open")
        model.rotateRight(try XCTUnwrap(model.entries.first))
        answer([.click("원본에 덮어쓰기"), .click("취소")]) { model.save() }
        XCTAssertTrue(model.isEdited)
        XCTAssertEqual(try Data(contentsOf: url), source)
        model.clearRecoveryAfterDiscard()
    }

    // MARK: - 편집 제한

    func testRestrictedFileIsNotSavedWithoutProtection() throws {
        for (name, text) in [("aes256", Fixture.aes256NoOpenPassword), ("aes128", Fixture.aes128OddPermissions)] {
            let source = try data(text)
            let document = try XCTUnwrap(PDFDocument(data: source))
            XCTAssertFalse(document.isLocked, name)
            let protection = try XCTUnwrap(PDFProtection(document: document, password: nil, source: source), name)
            XCTAssertTrue(protection.needsOwnerPassword, name)
            XCTAssertThrowsError(try PDFProtection.data(from: document, target: protection), name)

            // 소유자 암호를 확인하면 제한을 유지한 채 저장할 수 있다.
            let (model, url) = try opened(source, password: nil)
            XCTAssertTrue(model.isEditingRestricted, name)
            answer([.type(["wrong"], "확인"), .type(["owner"], "확인"), .click("취소")]) { model.presentPasswordSettings() }
            XCTAssertFalse(model.isEditingRestricted, name)
            XCTAssertTrue(model.pdfView.allowsAnnotationEditing, name)
            model.rotateRight(try XCTUnwrap(model.entries.first))
            overwrite(model, notice: true)
            let saved = try XCTUnwrap(PDFDocument(url: url), name)
            XCTAssertFalse(saved.isLocked, name)
            XCTAssertFalse(saved.allowsDocumentAssembly, name)
            XCTAssertFalse(saved.allowsCommenting, name)
            XCTAssertEqual(saved.page(at: 0)?.rotation, 90, name)
            _ = saved.unlock(withPassword: "owner")
            XCTAssertEqual(saved.permissionsStatus, .owner, name)
        }
    }

    func testRemovingRestrictionNeedsOwnerPassword() throws {
        let (model, url) = try opened(try data(Fixture.aes256Restricted), password: "open")
        XCTAssertTrue(model.isEditingRestricted)
        answer([.type(["open"], "확인"), .click("취소")]) { model.presentPasswordSettings() }
        XCTAssertNil(model.passwordChange)
        answer([.type(["owner"], "확인"), .click("암호 해제")]) { model.presentPasswordSettings() }
        overwrite(model)
        let saved = try XCTUnwrap(PDFDocument(url: url))
        XCTAssertFalse(saved.isEncrypted)
        XCTAssertTrue(saved.allowsDocumentAssembly)
    }

    // MARK: - 설정, 변경, 해제

    func testSetChangeAndRemovePassword() throws {
        let plain = PDFDocument()
        plain.insert(try XCTUnwrap(ImagePageFactory.makeBlankPage()), at: 0)
        let (model, url) = try opened(try XCTUnwrap(plain.dataRepresentation()), password: nil)
        let shape = try XCTUnwrap(AnnotationFactory.makeShape(
            .rectangle, from: CGPoint(x: 100, y: 200), to: CGPoint(x: 300, y: 400), color: .blue, width: 4, fill: .red))
        model.entries.first?.page.addAnnotation(shape)

        // 쓸 수 없는 암호와 서로 다른 암호는 다시 묻는다.
        answer([.type(["암호", "암호"], "암호 설정"), .type(["one", "two"], "암호 설정"), .type(["first", "first"], "암호 설정")]) {
            model.presentPasswordSettings()
        }
        XCTAssertTrue(model.isEdited)
        overwrite(model)
        XCTAssertFalse(model.isEdited)
        try assertProtected(url, by: "first")
        let withShape = try XCTUnwrap(PDFDocument(url: url))
        _ = withShape.unlock(withPassword: "first")
        XCTAssertEqual(withShape.page(at: 0)?.annotations.count, 1)

        // 암호를 바꾸지 않고 다시 저장해도 유지된다.
        model.rotateRight(try XCTUnwrap(model.entries.first))
        overwrite(model)
        try assertProtected(url, by: "first")

        answer([.type(["second", "second"], "암호 변경")]) { model.presentPasswordSettings() }
        overwrite(model)
        try assertProtected(url, by: "second", not: "first")

        answer([.click("암호 해제")]) { model.presentPasswordSettings() }
        overwrite(model)
        XCTAssertFalse(try XCTUnwrap(PDFDocument(url: url)).isEncrypted)

        // 저장하기 전에 설정을 되돌리면 편집된 상태가 아니다.
        model.changePassword(.set("third"))
        XCTAssertTrue(model.isEdited)
        model.changePassword(.remove)
        XCTAssertFalse(model.isEdited)
    }

    func testRemovedPasswordStaysRemoved() throws {
        for fixture in [Fixture.aes128, Fixture.aes256] {
            let (model, url) = try opened(try data(fixture), password: "open")
            model.changePassword(.remove)
            for _ in 0..<2 {
                overwrite(model)
                let saved = try XCTUnwrap(PDFDocument(url: url))
                XCTAssertFalse(saved.isEncrypted)
                XCTAssertEqual(saved.string?.contains("SECRET2"), true)
                XCTAssertEqual(saved.outlineRoot?.numberOfChildren, 1)
                model.rotateRight(try XCTUnwrap(model.entries.first))
            }
            model.clearRecoveryAfterDiscard()
        }
    }

    /// 바꾼 암호가 원래 열기 암호와 같아도 예전 소유자 암호는 남지 않는다.
    func testOldOwnerPasswordStopsWorking() throws {
        let (model, url) = try opened(try data(Fixture.aes128), password: "open")
        model.changePassword(.set("open"))
        for _ in 0..<2 {
            overwrite(model)
            try assertProtected(url, by: "open", not: "owner")
            model.rotateRight(try XCTUnwrap(model.entries.first))
        }
        model.clearRecoveryAfterDiscard()
    }

    func testUsablePasswords() {
        for password in ["a", "p@ss w0rd!~", String(repeating: "a", count: 32)] { XCTAssertTrue(PDFProtection.isUsable(password), password) }
        for password in ["", "암호", "é", "a\n", String(repeating: "a", count: 33)] { XCTAssertFalse(PDFProtection.isUsable(password), password) }
    }

    // MARK: - 용량 줄이기, 새 파일

    func testCompressionKeepsPassword() throws {
        let plain = PDFDocument()
        plain.insert(try photoPage(), at: 0)
        let source = try XCTUnwrap(plain.dataRepresentation())
        let (model, url) = try opened(source, password: nil)
        model.changePassword(.set("secret"))
        answer([.compress("원본에 덮어쓰기"), .click("확인")]) { model.save() }
        try assertProtected(url, by: "secret")
        XCTAssertLessThan(try Data(contentsOf: url).count, source.count / 2)
    }

    func testDerivedFilesAreProtected() throws {
        for (fixture, restricted) in [(Fixture.aes256, false), (Fixture.aes256Restricted, true)] {
            let (model, _) = try opened(try data(fixture), password: "open")
            let output = PDFDocument()
            output.insert(try XCTUnwrap(model.entries[1].page.copy() as? PDFPage), at: 0)
            let result = try PDFProtection.data(from: output, target: model.derivedProtection).data
            let saved = try XCTUnwrap(PDFDocument(data: result))
            XCTAssertTrue(saved.isLocked)
            XCTAssertTrue(saved.unlock(withPassword: "open"))
            XCTAssertEqual(saved.string?.contains("SECRET2"), true)
            XCTAssertEqual(saved.allowsDocumentAssembly, !restricted)
        }
    }

    // MARK: - 복구 사본

    func testRecoveryCopyIsEncrypted() throws {
        let known = Set(RecoveryStore.availableIDs())
        let (model, url) = try opened(try data(Fixture.aes256), password: "open")
        model.rotateRight(try XCTUnwrap(model.entries.first))
        model.saveRecovery()
        let id = try XCTUnwrap(RecoveryStore.availableIDs().first { !known.contains($0) })
        defer { RecoveryStore.clear(id) }
        func copy() throws -> PDFDocument { try XCTUnwrap(PDFDocument(data: XCTUnwrap(RecoveryStore.read(id)).data)) }
        XCTAssertTrue(try copy().isLocked)

        // 암호를 풀기로 해도 저장하기 전의 사본은 암호를 유지한다.
        model.changePassword(.remove)
        model.saveRecovery()
        XCTAssertTrue(try copy().isLocked)

        // 취소하면 사본을 남기고, 암호를 넣으면 편집한 내용과 암호를 함께 복구한다.
        let recovered = PDFEditorModel()
        answer([.click("복구"), .click("취소")]) { recovered.offerRecovery(id) }
        XCTAssertNil(recovered.document)
        XCTAssertNotNil(RecoveryStore.read(id))
        answer([.click("복구"), .type(["open"], "열기")]) { recovered.offerRecovery(id) }
        XCTAssertEqual(recovered.entries.first?.page.rotation, 90)
        XCTAssertTrue(recovered.isEdited)
        XCTAssertEqual(recovered.fileURL, url)
        overwrite(recovered)
        try assertProtected(url, by: "open")
        XCTAssertNil(RecoveryStore.read(id))
    }

    func testNewPasswordReplacesPlainRecoveryCopy() throws {
        let known = Set(RecoveryStore.availableIDs())
        let model = PDFEditorModel()
        model.newBlankDocument()
        model.rotateRight(try XCTUnwrap(model.entries.first))
        model.saveRecovery()
        let id = try XCTUnwrap(RecoveryStore.availableIDs().first { !known.contains($0) })
        defer { model.clearRecoveryAfterDiscard() }
        XCTAssertEqual(PDFDocument(data: try XCTUnwrap(RecoveryStore.read(id)).data)?.isLocked, false)
        model.changePassword(.set("secret"))
        XCTAssertEqual(PDFDocument(data: try XCTUnwrap(RecoveryStore.read(id)).data)?.isLocked, true)
    }

    // MARK: - 도우미

    private enum Answer {
        case click(String)
        /// 암호 칸을 차례로 채우고 단추를 누른다.
        case type([String], String)
        /// "용량 줄이기"를 켜고 단추를 누른다.
        case compress(String)
    }

    /// 차례로 뜨는 알림창에 답하며 동작을 실행한다. 예상하지 않은 창은 닫고 실패로 기록한다.
    private func answer(_ answers: [Answer], file: StaticString = #filePath, line: UInt = #line, _ action: () -> Void) {
        let queue = AnswerQueue(answers.map { answer in
            { window in
                let views = Self.subviews(of: window.contentView)
                let title: String
                switch answer {
                case let .click(button): title = button
                case let .type(texts, button):
                    title = button
                    let fields = views.compactMap { $0 as? NSSecureTextField }.sorted { $0.frame.minY > $1.frame.minY }
                    guard fields.count == texts.count else { return false }
                    for (field, text) in zip(fields, texts) { field.stringValue = text }
                case let .compress(button):
                    title = button
                    guard let box = views.compactMap({ $0 as? NSButton }).first(where: { $0.title == "용량 줄이기" }) else { return false }
                    box.performClick(nil)
                }
                guard let button = views.compactMap({ $0 as? NSButton }).first(where: { $0.title == title }) else { return false }
                button.performClick(nil)
                return true
            }
        })
        let timer = Timer(timeInterval: 0.02, repeats: true) { _ in MainActor.assumeIsolated { queue.step() } }
        RunLoop.main.add(timer, forMode: .common)
        action()
        timer.invalidate()
        XCTAssertEqual(queue.unexpected, 0, "예상하지 않은 창", file: file, line: line)
        XCTAssertTrue(queue.steps.isEmpty, "뜨지 않은 창", file: file, line: line)
    }

    private static func subviews(of view: NSView?) -> [NSView] {
        guard let view else { return [] }
        return [view] + view.subviews.flatMap { subviews(of: $0) }
    }

    private func overwrite(_ model: PDFEditorModel, notice: Bool = false, file: StaticString = #filePath, line: UInt = #line) {
        if !model.isEdited, let entry = model.entries.first { model.rotateRight(entry) }
        answer([.click("원본에 덮어쓰기")] + (notice ? [.click("계속 저장")] : []), file: file, line: line) { model.save() }
    }

    private func opened(_ data: Data, password: String?) throws -> (PDFEditorModel, URL) {
        let url = try file(data)
        let model = PDFEditorModel()
        answer(password.map { [.type([$0], "열기")] } ?? []) { model.open(url: url) }
        XCTAssertNotNil(model.document)
        return (model, url)
    }

    private func assertProtected(_ url: URL, by password: String, not old: String? = nil, line: UInt = #line) throws {
        let saved = try XCTUnwrap(PDFDocument(url: url), line: line)
        XCTAssertTrue(saved.isLocked, line: line)
        if let old { XCTAssertFalse(saved.unlock(withPassword: old), line: line) }
        XCTAssertTrue(saved.unlock(withPassword: password), line: line)
        XCTAssertEqual(saved.permissionsStatus, .owner, line: line)
    }

    private func data(_ base64: String) throws -> Data { try XCTUnwrap(Data(base64Encoded: base64)) }
    private func file(_ base64: String) throws -> URL { try file(data(base64)) }

    private func file(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("PDFEditorTests-\(UUID().uuidString).pdf")
        try data.write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func photoPage() throws -> PDFPage {
        let width = 1800, height = 2400
        let image = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: width * 3, bitsPerPixel: 24))
        let pixels = try XCTUnwrap(image.bitmapData)
        var seed: UInt32 = 1
        for index in 0..<(width * height * 3) {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            pixels[index] = UInt8(index / 3 % width * 200 / width) + UInt8(seed >> 28)
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("PDFEditorTests-\(UUID().uuidString).png")
        try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try XCTUnwrap(ImagePageFactory.makePage(from: url, width: 595))
    }
}

/// 알림창마다 한 번씩만 답하도록 순서를 관리한다.
@MainActor
private final class AnswerQueue {
    var steps: [(NSWindow) -> Bool]
    var unexpected = 0
    private weak var last: NSWindow?

    init(_ steps: [(NSWindow) -> Bool]) { self.steps = steps }

    func step() {
        guard let window = NSApp.modalWindow, window !== last else { return }
        // 진행률 창은 스스로 닫힌다.
        if window is NSPanel, window.title == "PDF 편집기" { return }
        last = window
        if steps.isEmpty || !steps.removeFirst()(window) {
            unexpected += 1
            NSApp.abortModal()
        }
    }
}

/// 다른 도구로 만든 두 쪽짜리 암호 PDF. 글자는 SECRET1, SECRET2이고 열기 암호는 open, 소유자 암호는 owner다.
/// PDFKit은 AES 문서를 만들지 못해 파일로 담아 둔다.
private enum Fixture {
    static let aes256 = "JVBERi0xLjMKJeLjz9MKMSAwIG9iago8PAovUHJvZHVjZXIgPGJlZTJiNzVlNDBiZjkzZDliMzM4ZTU1Y2NmYTNiYmIzNDUwNmI2MmM3NGEzZmM0OGNmNDk5ZmJmM2JiZjhhOTg+Cj4+CmVuZG9iagoyIDAgb2JqCjw8Ci9UeXBlIC9QYWdlcwovQ291bnQgMgovS2lkcyBbIDQgMCBSIDYgMCBSIF0KPj4KZW5kb2JqCjMgMCBvYmoKPDwKL1R5cGUgL0NhdGFsb2cKL1BhZ2VzIDIgMCBSCi9PdXRsaW5lcyAxMCAwIFIKPj4KZW5kb2JqCjQgMCBvYmoKPDwKL1R5cGUgL1BhZ2UKL1Jlc291cmNlcyA8PAovRm9udCA8PAovRjEgPDwKL1R5cGUgL0ZvbnQKL1N1YnR5cGUgL1R5cGUxCi9CYXNlRm9udCAvSGVsdmV0aWNhCj4+Cj4+Cj4+Ci9NZWRpYUJveCBbIDAuMCAwLjAgMzAwIDMwMCBdCi9QYXJlbnQgMiAwIFIKL0NvbnRlbnRzIDUgMCBSCj4+CmVuZG9iago1IDAgb2JqCjw8Ci9MZW5ndGggNjQKPj4Kc3RyZWFtCoZjye/mIfj4egAFxWMKPSrxzSU1Je6Hn4BHDq4TKrYEqL0KXPdz8KrfLwAOAFmGb+hHySbLnEKYGmUYenX7hQEKZW5kc3RyZWFtCmVuZG9iago2IDAgb2JqCjw8Ci9UeXBlIC9QYWdlCi9SZXNvdXJjZXMgPDwKL0ZvbnQgPDwKL0YxIDw8Ci9UeXBlIC9Gb250Ci9TdWJ0eXBlIC9UeXBlMQovQmFzZUZvbnQgL0hlbHZldGljYQo+Pgo+Pgo+PgovTWVkaWFCb3ggWyAwLjAgMC4wIDMwMCAzMDAgXQovUGFyZW50IDIgMCBSCi9Db250ZW50cyA3IDAgUgo+PgplbmRvYmoKNyAwIG9iago8PAovTGVuZ3RoIDY0Cj4+CnN0cmVhbQqfUMX0g6T5x9NN+TsXzVcJNSqJU74nQ32XswK72vTfjXBmpbiatbsWDgiPPJB3G9nj8EjcCcqohHqXJDBeA/r0CmVuZHN0cmVhbQplbmRvYmoKOCAwIG9iago8PAovRCBbIDYgMCBSIC9GaXQgXQovUyAvR29Ubwo+PgplbmRvYmoKOSAwIG9iago8PAovQSA4IDAgUgovVGl0bGUgPDJiZmU3Y2NkZjFmZDhiM2I4OTlhNTkwNTYwYmRlMjA1MDBiY2UxYjZhMWE3M2I3YWFkNmUzZTQyOTc1ZjBlZTE+Ci9QYXJlbnQgMTAgMCBSCi9Db3VudCAwCj4+CmVuZG9iagoxMCAwIG9iago8PAovRmlyc3QgOSAwIFIKL0NvdW50IDEKL0xhc3QgOSAwIFIKPj4KZW5kb2JqCjExIDAgb2JqCjw8Ci9WIDUKL1IgNgovTGVuZ3RoIDI1NgovUCA0Mjk0OTY3MjkyCi9GaWx0ZXIgL1N0YW5kYXJkCi9PIDw2NzYzNjJjNWNhYTBmMDgzZTU1MzhlNTE2ZjJmYWVjYWZmOTZjYmU2N2VlZTIzMWI5YWZkMmFjNGYyNTVjMTM1ZTgyNTM2NWNlNWM5NDEzNjkzNWZmNDRkMDUyMThlYjM+Ci9VIDxjMDcxZDhmMWFlYmJkOGMyNzNkMjk2YzhjN2VlMGYwNjk5MTYzZmE1MTQ4OTQ2NjNlNGY0NjgxYTFlMWYwMmMwMGMyNTRjMGZmN2NmOTRhMjkyZmQ1ZDdmOTJhMDY2NTM+Ci9DRiA8PAovU3RkQ0YgPDwKL0F1dGhFdmVudCAvRG9jT3BlbgovQ0ZNIC9BRVNWMwovTGVuZ3RoIDMyCj4+Cj4+Ci9TdG1GIC9TdGRDRgovU3RyRiAvU3RkQ0YKL09FIDw2NDY0NDIxZGYwMzdlNWU5ODc2M2JkNjcyNmY4NzBiMzY2MzA0YWExMjY4OTM3NzRlZTZiZjc2MTQ0ZjQzZmEyPgovVUUgPGM1N2VhYTUyYTZkZTg1NWZmNjQ2OTg4YjBmNmE4OWM4YmZhZDAwY2IwNzE3MDFlODQyNjEzNWI1ZGRhMTJmYTk+Ci9QZXJtcyA8OTgxNzg1MWVlZjBkNWE4YTcyZmE4N2RhNTEyN2RjMzA+Cj4+CmVuZG9iagp4cmVmCjAgMTIKMDAwMDAwMDAwMCA2NTUzNSBmIAowMDAwMDAwMDE1IDAwMDAwIG4gCjAwMDAwMDAxMTMgMDAwMDAgbiAKMDAwMDAwMDE3OCAwMDAwMCBuIAowMDAwMDAwMjQ0IDAwMDAwIG4gCjAwMDAwMDA0MjUgMDAwMDAgbiAKMDAwMDAwMDUzOSAwMDAwMCBuIAowMDAwMDAwNzIwIDAwMDAwIG4gCjAwMDAwMDA4MzQgMDAwMDAgbiAKMDAwMDAwMDg4MiAwMDAwMCBuIAowMDAwMDAxMDEwIDAwMDAwIG4gCjAwMDAwMDEwNjYgMDAwMDAgbiAKdHJhaWxlcgo8PAovU2l6ZSAxMgovUm9vdCAzIDAgUgovSW5mbyAxIDAgUgovSUQgWyA8NDE0MjQzNDQ0NTQ2NDc0ODQ5NGE0YjRjNGQ0ZTRmNTA+IDw2NTYxMzQ2MTMyNjU2NDY1NjEzMDM1MzgzMDY2MzEzODM5NjIzNjM3NjU2MjMyMzEzOTY0NjQ2MTYxNjQzODY1PiBdCi9FbmNyeXB0IDExIDAgUgo+PgpzdGFydHhyZWYKMTYyMgolJUVPRgo="
    static let aes256Restricted = "JVBERi0xLjMKJeLjz9MKMSAwIG9iago8PAovUHJvZHVjZXIgPDRhODczMjgyMWJmMjllNjJmOGY0MTI0ZjQyNWEwNDA4ZjkxMmI3ZDRjZjdmZWE5YWVmZjg0ZjIxMzNhMTU1YWE+Cj4+CmVuZG9iagoyIDAgb2JqCjw8Ci9UeXBlIC9QYWdlcwovQ291bnQgMgovS2lkcyBbIDQgMCBSIDYgMCBSIF0KPj4KZW5kb2JqCjMgMCBvYmoKPDwKL1R5cGUgL0NhdGFsb2cKL1BhZ2VzIDIgMCBSCi9PdXRsaW5lcyAxMCAwIFIKPj4KZW5kb2JqCjQgMCBvYmoKPDwKL1R5cGUgL1BhZ2UKL1Jlc291cmNlcyA8PAovRm9udCA8PAovRjEgPDwKL1R5cGUgL0ZvbnQKL1N1YnR5cGUgL1R5cGUxCi9CYXNlRm9udCAvSGVsdmV0aWNhCj4+Cj4+Cj4+Ci9NZWRpYUJveCBbIDAuMCAwLjAgMzAwIDMwMCBdCi9QYXJlbnQgMiAwIFIKL0NvbnRlbnRzIDUgMCBSCj4+CmVuZG9iago1IDAgb2JqCjw8Ci9MZW5ndGggNjQKPj4Kc3RyZWFtChAqaTAoy9+eP17AoZY0N+sXXIeuO5SlNTekePV2YLSGN6AN4TuXm3UlMqTBC6oy3CqQ0srzN6vHFD0aE+NXDRkKZW5kc3RyZWFtCmVuZG9iago2IDAgb2JqCjw8Ci9UeXBlIC9QYWdlCi9SZXNvdXJjZXMgPDwKL0ZvbnQgPDwKL0YxIDw8Ci9UeXBlIC9Gb250Ci9TdWJ0eXBlIC9UeXBlMQovQmFzZUZvbnQgL0hlbHZldGljYQo+Pgo+Pgo+PgovTWVkaWFCb3ggWyAwLjAgMC4wIDMwMCAzMDAgXQovUGFyZW50IDIgMCBSCi9Db250ZW50cyA3IDAgUgo+PgplbmRvYmoKNyAwIG9iago8PAovTGVuZ3RoIDY0Cj4+CnN0cmVhbQrdvZNjb7NhS78QfMLGQa/ofuXeTUvoPG6PSj6apRdf8HJ+JAVuomDXy9KssEGoG/7i/orAxGh2lJEKVnwFzdGECmVuZHN0cmVhbQplbmRvYmoKOCAwIG9iago8PAovRCBbIDYgMCBSIC9GaXQgXQovUyAvR29Ubwo+PgplbmRvYmoKOSAwIG9iago8PAovQSA4IDAgUgovVGl0bGUgPGE1YzhlYTQxZjE0NmRhNjZiZTExZjk0ODkyYTM5ZTI3MTY2MWQxMjVjYTAwODc5YThiMmY1YjQ3MDAyMmIzMzQ+Ci9QYXJlbnQgMTAgMCBSCi9Db3VudCAwCj4+CmVuZG9iagoxMCAwIG9iago8PAovRmlyc3QgOSAwIFIKL0NvdW50IDEKL0xhc3QgOSAwIFIKPj4KZW5kb2JqCjExIDAgb2JqCjw8Ci9WIDUKL1IgNgovTGVuZ3RoIDI1NgovUCA0Mjk0OTYzMzkyCi9GaWx0ZXIgL1N0YW5kYXJkCi9PIDxkNGFjNTE0ZjQyOGQxZDU3OTNmMzUwYWRiMjMwMGY5MGQ4NTJmZGRkZWRlMGUzZTAzZWIwNDc2NGQ5YjBlN2RkNzQ1MGNjODRmM2VkMWZhNzc0NmE2NzFmNjQxNTA0Nzk+Ci9VIDwyODE0MmE2Y2FiYTllMjRmOTg2YjYwZGM5NmNhMzNiZjkyODdiMGY0MzhkOWU1N2EzM2Q5NTc2OGY3NDY3ZDExZTI0MWU0ZTU1M2Q5ODIyNjdmNDVlNDQ1ZmZkMTI5OGY+Ci9DRiA8PAovU3RkQ0YgPDwKL0F1dGhFdmVudCAvRG9jT3BlbgovQ0ZNIC9BRVNWMwovTGVuZ3RoIDMyCj4+Cj4+Ci9TdG1GIC9TdGRDRgovU3RyRiAvU3RkQ0YKL09FIDwxMmU3NDg1OTE1ZDE5ZGFlMzc3NjZkZDI4YmY4MmQ1YTA2OWIxOGQ0MzQ2MTIzYjlhMWVjMTM0YmY5NDkwY2Y3PgovVUUgPDRhZTIxY2VhOGU3ZjU0YTQ1ODk0NDYxNjIxYzYwYWVmZTkwNmQ2NjNiM2U2MzhmYjc3YzM5NTVhNjM0MTQ1N2M+Ci9QZXJtcyA8OTRkZTgzYWEzYzdiZTYyYTdjNDU3NGZkMzc3NDUwMzE+Cj4+CmVuZG9iagp4cmVmCjAgMTIKMDAwMDAwMDAwMCA2NTUzNSBmIAowMDAwMDAwMDE1IDAwMDAwIG4gCjAwMDAwMDAxMTMgMDAwMDAgbiAKMDAwMDAwMDE3OCAwMDAwMCBuIAowMDAwMDAwMjQ0IDAwMDAwIG4gCjAwMDAwMDA0MjUgMDAwMDAgbiAKMDAwMDAwMDUzOSAwMDAwMCBuIAowMDAwMDAwNzIwIDAwMDAwIG4gCjAwMDAwMDA4MzQgMDAwMDAgbiAKMDAwMDAwMDg4MiAwMDAwMCBuIAowMDAwMDAxMDEwIDAwMDAwIG4gCjAwMDAwMDEwNjYgMDAwMDAgbiAKdHJhaWxlcgo8PAovU2l6ZSAxMgovUm9vdCAzIDAgUgovSW5mbyAxIDAgUgovSUQgWyA8NDE0MjQzNDQ0NTQ2NDc0ODQ5NGE0YjRjNGQ0ZTRmNTA+IDw2NTYxMzQ2MTMyNjU2NDY1NjEzMDM1MzgzMDY2MzEzODM5NjIzNjM3NjU2MjMyMzEzOTY0NjQ2MTYxNjQzODY1PiBdCi9FbmNyeXB0IDExIDAgUgo+PgpzdGFydHhyZWYKMTYyMgolJUVPRgo="
    static let aes256NoOpenPassword = "JVBERi0xLjMKJeLjz9MKMSAwIG9iago8PAovUHJvZHVjZXIgPDQwMzBkYWQzZjlmMTJkZWFiYWVlMWM1MjEwYzRlMjQzZjNiYTFhYTJiM2Y2OTBmYzU4MzBmNGFhODYyMjE1ODk+Cj4+CmVuZG9iagoyIDAgb2JqCjw8Ci9UeXBlIC9QYWdlcwovQ291bnQgMgovS2lkcyBbIDQgMCBSIDYgMCBSIF0KPj4KZW5kb2JqCjMgMCBvYmoKPDwKL1R5cGUgL0NhdGFsb2cKL1BhZ2VzIDIgMCBSCi9PdXRsaW5lcyAxMCAwIFIKPj4KZW5kb2JqCjQgMCBvYmoKPDwKL1R5cGUgL1BhZ2UKL1Jlc291cmNlcyA8PAovRm9udCA8PAovRjEgPDwKL1R5cGUgL0ZvbnQKL1N1YnR5cGUgL1R5cGUxCi9CYXNlRm9udCAvSGVsdmV0aWNhCj4+Cj4+Cj4+Ci9NZWRpYUJveCBbIDAuMCAwLjAgMzAwIDMwMCBdCi9QYXJlbnQgMiAwIFIKL0NvbnRlbnRzIDUgMCBSCj4+CmVuZG9iago1IDAgb2JqCjw8Ci9MZW5ndGggNjQKPj4Kc3RyZWFtComh6frMqd1oThEg7IEfEVyqLQANueWZQF8Pzo4HgdjgTAQArUi/NR5xvK394E8X9sc4fsFCcm8QW5CfHe9szQEKZW5kc3RyZWFtCmVuZG9iago2IDAgb2JqCjw8Ci9UeXBlIC9QYWdlCi9SZXNvdXJjZXMgPDwKL0ZvbnQgPDwKL0YxIDw8Ci9UeXBlIC9Gb250Ci9TdWJ0eXBlIC9UeXBlMQovQmFzZUZvbnQgL0hlbHZldGljYQo+Pgo+Pgo+PgovTWVkaWFCb3ggWyAwLjAgMC4wIDMwMCAzMDAgXQovUGFyZW50IDIgMCBSCi9Db250ZW50cyA3IDAgUgo+PgplbmRvYmoKNyAwIG9iago8PAovTGVuZ3RoIDY0Cj4+CnN0cmVhbQpcDtnPBYTAfx0VlxU/Wq/36VTa1dmtjoWj+oY7JDqBOzVwTv06EtMkiMI6cPt2RF4wyIAb1Hovh4f3Kwxy1ydTCmVuZHN0cmVhbQplbmRvYmoKOCAwIG9iago8PAovRCBbIDYgMCBSIC9GaXQgXQovUyAvR29Ubwo+PgplbmRvYmoKOSAwIG9iago8PAovQSA4IDAgUgovVGl0bGUgPDJkNzBlOWNkNGEzNDA5NDQzNjg2MTdkNTgxMTkwMDcxOWM0MTM4ZDg3ZGI3ZDRlZjg4NDdhNDk5MDQ0OTk0NTA+Ci9QYXJlbnQgMTAgMCBSCi9Db3VudCAwCj4+CmVuZG9iagoxMCAwIG9iago8PAovRmlyc3QgOSAwIFIKL0NvdW50IDEKL0xhc3QgOSAwIFIKPj4KZW5kb2JqCjExIDAgb2JqCjw8Ci9WIDUKL1IgNgovTGVuZ3RoIDI1NgovUCA0Mjk0OTYzMzkyCi9GaWx0ZXIgL1N0YW5kYXJkCi9PIDw3ZTBhYjBmMTU4M2JhYTYzZjQxYmIwNzg3MDRkNGE0YWM5NWJkYTg5ZGY3MDRkZDE4NjM3MDM4ZjhlY2E4ZmExNjU3NTk0MTIwZmUxZTFjYzdiYjg5NTdlMWY2MjhiODg+Ci9VIDw4MGVlZGM4MmFlZTQ2NDdmYmEyMTEzYjFmMjUwYzFjZjNkNzllNmI2NzdkMzdiNmIwNThkM2RhYWE1YzIyOWQyOTUyZGU0ODY5YzUyMTE5ZWYyNzVmNjZjY2EzNTcyZDQ+Ci9DRiA8PAovU3RkQ0YgPDwKL0F1dGhFdmVudCAvRG9jT3BlbgovQ0ZNIC9BRVNWMwovTGVuZ3RoIDMyCj4+Cj4+Ci9TdG1GIC9TdGRDRgovU3RyRiAvU3RkQ0YKL09FIDwwMjJlODEzODlmZTAwZTcyYmFkY2RmMGYyOTViMGQzN2ZiM2U4MWU5YWE5ZmFjZTg5YTJhZjZmNTAxODNhYzdjPgovVUUgPDI5MjEzYjE3Y2M3ZTEyMGJjNmNlMWM2OTk5Y2UyYjc2NmFiZDkxMmI2MGRjZDI2MWU3M2YzODk2NDY0ODgwMTc+Ci9QZXJtcyA8MzdhYzhkODExZWIwM2FhY2Q4MzZjZTk1MWVhNmU2NmE+Cj4+CmVuZG9iagp4cmVmCjAgMTIKMDAwMDAwMDAwMCA2NTUzNSBmIAowMDAwMDAwMDE1IDAwMDAwIG4gCjAwMDAwMDAxMTMgMDAwMDAgbiAKMDAwMDAwMDE3OCAwMDAwMCBuIAowMDAwMDAwMjQ0IDAwMDAwIG4gCjAwMDAwMDA0MjUgMDAwMDAgbiAKMDAwMDAwMDUzOSAwMDAwMCBuIAowMDAwMDAwNzIwIDAwMDAwIG4gCjAwMDAwMDA4MzQgMDAwMDAgbiAKMDAwMDAwMDg4MiAwMDAwMCBuIAowMDAwMDAxMDEwIDAwMDAwIG4gCjAwMDAwMDEwNjYgMDAwMDAgbiAKdHJhaWxlcgo8PAovU2l6ZSAxMgovUm9vdCAzIDAgUgovSW5mbyAxIDAgUgovSUQgWyA8NDE0MjQzNDQ0NTQ2NDc0ODQ5NGE0YjRjNGQ0ZTRmNTA+IDw2NTYxMzQ2MTMyNjU2NDY1NjEzMDM1MzgzMDY2MzEzODM5NjIzNjM3NjU2MjMyMzEzOTY0NjQ2MTYxNjQzODY1PiBdCi9FbmNyeXB0IDExIDAgUgo+PgpzdGFydHhyZWYKMTYyMgolJUVPRgo="
    static let aes128 = "JVBERi0xLjMKJeLjz9MKMSAwIG9iago8PAovUHJvZHVjZXIgPDI0MWFkMWEyZjIyMDMzMDUzZGE1NDc0OGU2OGUyNTNhZGIzMGU5NjFmYWFiMzQxNzE4MDc1YjgwNDY0YWNkNzI+Cj4+CmVuZG9iagoyIDAgb2JqCjw8Ci9UeXBlIC9QYWdlcwovQ291bnQgMgovS2lkcyBbIDQgMCBSIDYgMCBSIF0KPj4KZW5kb2JqCjMgMCBvYmoKPDwKL1R5cGUgL0NhdGFsb2cKL1BhZ2VzIDIgMCBSCi9PdXRsaW5lcyAxMCAwIFIKPj4KZW5kb2JqCjQgMCBvYmoKPDwKL1R5cGUgL1BhZ2UKL1Jlc291cmNlcyA8PAovRm9udCA8PAovRjEgPDwKL1R5cGUgL0ZvbnQKL1N1YnR5cGUgL1R5cGUxCi9CYXNlRm9udCAvSGVsdmV0aWNhCj4+Cj4+Cj4+Ci9NZWRpYUJveCBbIDAuMCAwLjAgMzAwIDMwMCBdCi9QYXJlbnQgMiAwIFIKL0NvbnRlbnRzIDUgMCBSCj4+CmVuZG9iago1IDAgb2JqCjw8Ci9MZW5ndGggNjQKPj4Kc3RyZWFtCuH9UL5ZeOokEB2flAQn87aCOnpBZSpA4n3eVcUjyGRyooKQi9LsUzum5eBsDmfQpiX0rHL8jB1Qm2wquLuyI1MKZW5kc3RyZWFtCmVuZG9iago2IDAgb2JqCjw8Ci9UeXBlIC9QYWdlCi9SZXNvdXJjZXMgPDwKL0ZvbnQgPDwKL0YxIDw8Ci9UeXBlIC9Gb250Ci9TdWJ0eXBlIC9UeXBlMQovQmFzZUZvbnQgL0hlbHZldGljYQo+Pgo+Pgo+PgovTWVkaWFCb3ggWyAwLjAgMC4wIDMwMCAzMDAgXQovUGFyZW50IDIgMCBSCi9Db250ZW50cyA3IDAgUgo+PgplbmRvYmoKNyAwIG9iago8PAovTGVuZ3RoIDY0Cj4+CnN0cmVhbQqEWJ37MZKqHNsU3r0tKsf9mjlg64onYVxrcHJAvre6AqKlyQo/1PlCJl24kdOdkxNfHZ+fKRC79eY37hwCnHjfCmVuZHN0cmVhbQplbmRvYmoKOCAwIG9iago8PAovRCBbIDYgMCBSIC9GaXQgXQovUyAvR29Ubwo+PgplbmRvYmoKOSAwIG9iago8PAovQSA4IDAgUgovVGl0bGUgPGU2ZTY4NGJhMDQ3M2EzY2NhMjRiODIzZTg2YWQyYzA2YjkyZmMyMWRiMmM2OTJhMTFmNTNiZDllNDE0NmUxZmU+Ci9QYXJlbnQgMTAgMCBSCi9Db3VudCAwCj4+CmVuZG9iagoxMCAwIG9iago8PAovRmlyc3QgOSAwIFIKL0NvdW50IDEKL0xhc3QgOSAwIFIKPj4KZW5kb2JqCjExIDAgb2JqCjw8Ci9WIDQKL1IgNAovTGVuZ3RoIDEyOAovUCA0Mjk0OTY3MjkyCi9GaWx0ZXIgL1N0YW5kYXJkCi9PIDwxMWEwODM0Mzg4ZjkwMzg4ZTc0ZTU0NTg0MTI1Y2UxNDJiZTBkZTI0YzZiMGQzNzc0NmUwNzViODkxNzU2NjcxPgovVSA8MWQ3YzRhODM2ODZjMjJhMDFhYTQzY2Y4NTkxMzZjZmEyOGJmNGU1ZTRlNzU4YTQxNjQwMDRlNTZmZmZhMDEwOD4KL0NGIDw8Ci9TdGRDRiA8PAovQXV0aEV2ZW50IC9Eb2NPcGVuCi9DRk0gL0FFU1YyCi9MZW5ndGggMTYKPj4KPj4KL1N0bUYgL1N0ZENGCi9TdHJGIC9TdGRDRgo+PgplbmRvYmoKeHJlZgowIDEyCjAwMDAwMDAwMDAgNjU1MzUgZiAKMDAwMDAwMDAxNSAwMDAwMCBuIAowMDAwMDAwMTEzIDAwMDAwIG4gCjAwMDAwMDAxNzggMDAwMDAgbiAKMDAwMDAwMDI0NCAwMDAwMCBuIAowMDAwMDAwNDI1IDAwMDAwIG4gCjAwMDAwMDA1MzkgMDAwMDAgbiAKMDAwMDAwMDcyMCAwMDAwMCBuIAowMDAwMDAwODM0IDAwMDAwIG4gCjAwMDAwMDA4ODIgMDAwMDAgbiAKMDAwMDAwMTAxMCAwMDAwMCBuIAowMDAwMDAxMDY2IDAwMDAwIG4gCnRyYWlsZXIKPDwKL1NpemUgMTIKL1Jvb3QgMyAwIFIKL0luZm8gMSAwIFIKL0lEIFsgPDQxNDI0MzQ0NDU0NjQ3NDg0OTRhNGI0YzRkNGU0ZjUwPiA8NjU2MTM0NjEzMjY1NjQ2NTYxMzAzNTM4MzA2NjMxMzgzOTYyMzYzNzY1NjIzMjMxMzk2NDY0NjE2MTY0Mzg2NT4gXQovRW5jcnlwdCAxMSAwIFIKPj4Kc3RhcnR4cmVmCjEzNzQKJSVFT0YK"
    static let aes128OddPermissions = "JVBERi0xLjMKJeLjz9MKMSAwIG9iago8PAovUHJvZHVjZXIgPDBjYWQ2ZDNiYzhhOWUyYzQ1OTNhNmRjYWNlODVmMTMxNjk5ZGFiNzcwZDY1OTdkYWQ0YWJmZDg0NTRjNGI0MWY+Cj4+CmVuZG9iagoyIDAgb2JqCjw8Ci9UeXBlIC9QYWdlcwovQ291bnQgMgovS2lkcyBbIDQgMCBSIDYgMCBSIF0KPj4KZW5kb2JqCjMgMCBvYmoKPDwKL1R5cGUgL0NhdGFsb2cKL1BhZ2VzIDIgMCBSCi9PdXRsaW5lcyAxMCAwIFIKPj4KZW5kb2JqCjQgMCBvYmoKPDwKL1R5cGUgL1BhZ2UKL1Jlc291cmNlcyA8PAovRm9udCA8PAovRjEgPDwKL1R5cGUgL0ZvbnQKL1N1YnR5cGUgL1R5cGUxCi9CYXNlRm9udCAvSGVsdmV0aWNhCj4+Cj4+Cj4+Ci9NZWRpYUJveCBbIDAuMCAwLjAgMzAwIDMwMCBdCi9QYXJlbnQgMiAwIFIKL0NvbnRlbnRzIDUgMCBSCj4+CmVuZG9iago1IDAgb2JqCjw8Ci9MZW5ndGggNjQKPj4Kc3RyZWFtCvzU1YsKxHrJGzy4TLxHHYWnstVKQUesvatjb7GMhavkFIVSxIHxvOU91xyiwPkWliH0xL3QHnaVAeaB/4zJ8KcKZW5kc3RyZWFtCmVuZG9iago2IDAgb2JqCjw8Ci9UeXBlIC9QYWdlCi9SZXNvdXJjZXMgPDwKL0ZvbnQgPDwKL0YxIDw8Ci9UeXBlIC9Gb250Ci9TdWJ0eXBlIC9UeXBlMQovQmFzZUZvbnQgL0hlbHZldGljYQo+Pgo+Pgo+PgovTWVkaWFCb3ggWyAwLjAgMC4wIDMwMCAzMDAgXQovUGFyZW50IDIgMCBSCi9Db250ZW50cyA3IDAgUgo+PgplbmRvYmoKNyAwIG9iago8PAovTGVuZ3RoIDY0Cj4+CnN0cmVhbQqaM4CPW4vhOYD1Q4Z8ftW3Se6zBb3+j42Oov7VEbbJ6Q4kvKjLlO2jj6etC7fFXT4ThQK2KU0a/nRR1QGT60hECmVuZHN0cmVhbQplbmRvYmoKOCAwIG9iago8PAovRCBbIDYgMCBSIC9GaXQgXQovUyAvR29Ubwo+PgplbmRvYmoKOSAwIG9iago8PAovQSA4IDAgUgovVGl0bGUgPDNhNjcyZDRjOGNhYTA0ZDQ2MDY3MzI5MDUwZGVmM2M0NDMwNjNjMWU3YjRmYzlkOTIwNTRjNGU3MDhlYzg1MmI+Ci9QYXJlbnQgMTAgMCBSCi9Db3VudCAwCj4+CmVuZG9iagoxMCAwIG9iago8PAovRmlyc3QgOSAwIFIKL0NvdW50IDEKL0xhc3QgOSAwIFIKPj4KZW5kb2JqCjExIDAgb2JqCjw8Ci9WIDQKL1IgNAovTGVuZ3RoIDEyOAovUCAwCi9GaWx0ZXIgL1N0YW5kYXJkCi9PIDw1NjZmYTg3M2VlMzNjNzk3Y2QzYjkwNGZkYWRmODE0YWZhMzRkZjlhMzhmNmVkNDFiOTg0ZTJjNmRhMmFhNmY1PgovVSA8MzhiOTM5ZDg0ZGY3NDRlN2M3MDc2Y2RhM2UyNTQ3MDcyOGJmNGU1ZTRlNzU4YTQxNjQwMDRlNTZmZmZhMDEwOD4KL0NGIDw8Ci9TdGRDRiA8PAovQXV0aEV2ZW50IC9Eb2NPcGVuCi9DRk0gL0FFU1YyCi9MZW5ndGggMTYKPj4KPj4KL1N0bUYgL1N0ZENGCi9TdHJGIC9TdGRDRgo+PgplbmRvYmoKeHJlZgowIDEyCjAwMDAwMDAwMDAgNjU1MzUgZiAKMDAwMDAwMDAxNSAwMDAwMCBuIAowMDAwMDAwMTEzIDAwMDAwIG4gCjAwMDAwMDAxNzggMDAwMDAgbiAKMDAwMDAwMDI0NCAwMDAwMCBuIAowMDAwMDAwNDI1IDAwMDAwIG4gCjAwMDAwMDA1MzkgMDAwMDAgbiAKMDAwMDAwMDcyMCAwMDAwMCBuIAowMDAwMDAwODM0IDAwMDAwIG4gCjAwMDAwMDA4ODIgMDAwMDAgbiAKMDAwMDAwMTAxMCAwMDAwMCBuIAowMDAwMDAxMDY2IDAwMDAwIG4gCnRyYWlsZXIKPDwKL1NpemUgMTIKL1Jvb3QgMyAwIFIKL0luZm8gMSAwIFIKL0lEIFsgPDQxNDI0MzQ0NDU0NjQ3NDg0OTRhNGI0YzRkNGU0ZjUwPiA8NjU2MTM0NjEzMjY1NjQ2NTYxMzAzNTM4MzA2NjMxMzgzOTYyMzYzNzY1NjIzMjMxMzk2NDY0NjE2MTY0Mzg2NT4gXQovRW5jcnlwdCAxMSAwIFIKPj4Kc3RhcnR4cmVmCjEzNjUKJSVFT0YK"
    static let korean = "JVBERi0xLjMKJeLjz9MKMSAwIG9iago8PAovUHJvZHVjZXIgPDQ5OWY3Mjg0Njc5YzRjNTM3YmNiN2JlNTc2OTYzMDNhNTM2ODVkMDIzZDMzZWNjOGYyZjcyYWIxMDhjYTEzNjQ+Cj4+CmVuZG9iagoyIDAgb2JqCjw8Ci9UeXBlIC9QYWdlcwovQ291bnQgMgovS2lkcyBbIDQgMCBSIDYgMCBSIF0KPj4KZW5kb2JqCjMgMCBvYmoKPDwKL1R5cGUgL0NhdGFsb2cKL1BhZ2VzIDIgMCBSCi9PdXRsaW5lcyAxMCAwIFIKPj4KZW5kb2JqCjQgMCBvYmoKPDwKL1R5cGUgL1BhZ2UKL1Jlc291cmNlcyA8PAovRm9udCA8PAovRjEgPDwKL1R5cGUgL0ZvbnQKL1N1YnR5cGUgL1R5cGUxCi9CYXNlRm9udCAvSGVsdmV0aWNhCj4+Cj4+Cj4+Ci9NZWRpYUJveCBbIDAuMCAwLjAgMzAwIDMwMCBdCi9QYXJlbnQgMiAwIFIKL0NvbnRlbnRzIDUgMCBSCj4+CmVuZG9iago1IDAgb2JqCjw8Ci9MZW5ndGggNjQKPj4Kc3RyZWFtCl/lsFof/bz16pQedx9mqkLjQcuPPAxNz0PjqlI/EEypyjuciJTkyi7qcTYbVDZROHi7orpoufdi6QChGVUSwicKZW5kc3RyZWFtCmVuZG9iago2IDAgb2JqCjw8Ci9UeXBlIC9QYWdlCi9SZXNvdXJjZXMgPDwKL0ZvbnQgPDwKL0YxIDw8Ci9UeXBlIC9Gb250Ci9TdWJ0eXBlIC9UeXBlMQovQmFzZUZvbnQgL0hlbHZldGljYQo+Pgo+Pgo+PgovTWVkaWFCb3ggWyAwLjAgMC4wIDMwMCAzMDAgXQovUGFyZW50IDIgMCBSCi9Db250ZW50cyA3IDAgUgo+PgplbmRvYmoKNyAwIG9iago8PAovTGVuZ3RoIDY0Cj4+CnN0cmVhbQqWqqfZ7/bz60bfekfxbRTUiICwtEDTn1yjHLMeL7vObDoUBwLbwIrUvYrDm0ekQVljgdShHJ6A5veQoWeym1mSCmVuZHN0cmVhbQplbmRvYmoKOCAwIG9iago8PAovRCBbIDYgMCBSIC9GaXQgXQovUyAvR29Ubwo+PgplbmRvYmoKOSAwIG9iago8PAovQSA4IDAgUgovVGl0bGUgPDFmMGE0NjUyODA5MDEyYjMwYWRhZWIwZTg3ODVlNDRiNTJiZjBhZDdhOGRlZDMxZWMwMDdmMjU4ZDU4YjQxZmU+Ci9QYXJlbnQgMTAgMCBSCi9Db3VudCAwCj4+CmVuZG9iagoxMCAwIG9iago8PAovRmlyc3QgOSAwIFIKL0NvdW50IDEKL0xhc3QgOSAwIFIKPj4KZW5kb2JqCjExIDAgb2JqCjw8Ci9WIDUKL1IgNgovTGVuZ3RoIDI1NgovUCA0Mjk0OTY3MjkyCi9GaWx0ZXIgL1N0YW5kYXJkCi9PIDxmYzQxNzAzMmQzNzE2NTI4MzViNzZlNGE3YWJmM2I0MWQ5ZjA0NzU2ZWI0NzQ2MjNkZTM3YWFlY2RkM2Y4OTEyZTBkNmIwMjEyNDgzNzI5YTNkODEzMjFlNzdhYmQyOTk+Ci9VIDxjOGUwZjBmNzA4ZDc0NTY2NzFjODRiNWM4MWQyOWRhMDgxMDRiOWE3ZDdhMTUyOWJhYWMwOGI0NWM1MzA4ZTZiYzg0NTAyNmVmMTcxZTZhODJjNmY4ZWFmZmNhNWZiMTI+Ci9DRiA8PAovU3RkQ0YgPDwKL0F1dGhFdmVudCAvRG9jT3BlbgovQ0ZNIC9BRVNWMwovTGVuZ3RoIDMyCj4+Cj4+Ci9TdG1GIC9TdGRDRgovU3RyRiAvU3RkQ0YKL09FIDxlOWY0YTcwOTAzNzQzNGMyNzdhNjk5YzE3ZGRlOGIwNWVkM2U4NjQyZmYwYzQ1M2E2NjJlNzhiZDllZWM1M2ZmPgovVUUgPDFjODllZmY0NjA3N2Y0ODdiOWNkODhhNTgwY2Q0NDU0YmI1ZjYwMTk4MDE4ODY4ZjQ2YTViNGI5MjU1YzBjYTE+Ci9QZXJtcyA8NTBjOGM4MzY2YjQ3NmFjN2M5N2ZkN2E2MDE2MTc4NmY+Cj4+CmVuZG9iagp4cmVmCjAgMTIKMDAwMDAwMDAwMCA2NTUzNSBmIAowMDAwMDAwMDE1IDAwMDAwIG4gCjAwMDAwMDAxMTMgMDAwMDAgbiAKMDAwMDAwMDE3OCAwMDAwMCBuIAowMDAwMDAwMjQ0IDAwMDAwIG4gCjAwMDAwMDA0MjUgMDAwMDAgbiAKMDAwMDAwMDUzOSAwMDAwMCBuIAowMDAwMDAwNzIwIDAwMDAwIG4gCjAwMDAwMDA4MzQgMDAwMDAgbiAKMDAwMDAwMDg4MiAwMDAwMCBuIAowMDAwMDAxMDEwIDAwMDAwIG4gCjAwMDAwMDEwNjYgMDAwMDAgbiAKdHJhaWxlcgo8PAovU2l6ZSAxMgovUm9vdCAzIDAgUgovSW5mbyAxIDAgUgovSUQgWyA8NDE0MjQzNDQ0NTQ2NDc0ODQ5NGE0YjRjNGQ0ZTRmNTA+IDw2NTYxMzQ2MTMyNjU2NDY1NjEzMDM1MzgzMDY2MzEzODM5NjIzNjM3NjU2MjMyMzEzOTY0NjQ2MTYxNjQzODY1PiBdCi9FbmNyeXB0IDExIDAgUgo+PgpzdGFydHhyZWYKMTYyMgolJUVPRgo="
}
