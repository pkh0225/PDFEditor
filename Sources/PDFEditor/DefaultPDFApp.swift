import AppKit
import UniformTypeIdentifiers

/// 이 앱을 macOS의 PDF 기본 앱으로 쓰는지 확인하고, 아니면 바꾸도록 안내한다.
@MainActor
final class DefaultPDFApp {
    static let menuTitle = "PDF 기본 앱으로 사용"
    static let hidesPromptKey = "PDFEditor.hidesDefaultAppPrompt"

    struct Answer {
        var accepts: Bool
        var hidesNextTime: Bool
    }

    var defaults: UserDefaults = .standard
    /// 시스템 설정을 읽고 바꾸는 동작과 안내창. 테스트에서 실제 설정을 건드리지 않도록 바꿔 끼운다.
    var isDefault: () -> Bool = DefaultPDFApp.isSystemDefault
    var makeDefault: () async throws -> Void = DefaultPDFApp.setSystemDefault
    var ask: () -> Answer = DefaultPDFApp.showPrompt
    var showFailure: (Error) -> Void = DefaultPDFApp.showFailureAlert
    private var isChanging = false

    /// 앱 시작 시 기본 앱이 아니면 바꿀지 묻는다.
    func promptOnLaunch() async {
        guard !defaults.bool(forKey: Self.hidesPromptKey), !isDefault() else { return }
        // 암호 입력이나 시트 위에 겹치지 않도록 닫힐 때까지 기다린다.
        while NSApp.modalWindow != nil || NSApp.windows.contains(where: { $0.attachedSheet != nil }) {
            do {
                try await Task.sleep(for: .milliseconds(500))
            }
            catch {
                return
            }
        }
        // 기다리는 동안 메뉴에서 이미 바꿨을 수 있다.
        guard !isDefault() else { return }
        let answer = ask()
        if answer.hidesNextTime { defaults.set(true, forKey: Self.hidesPromptKey) }
        if answer.accepts { await use() }
    }

    /// 기본 앱으로 바꾼다. 이미 기본 앱이면 아무 일도 하지 않는다.
    func use() async {
        guard !isChanging, !isDefault() else { return }
        isChanging = true
        defer { isChanging = false }
        do {
            try await makeDefault()
        }
        catch {
            // macOS 확인 창에서 사용자가 거절한 것은 실패로 알리지 않는다.
            if !Self.isCancellation(error) { showFailure(error) }
        }
    }

    static func isCancellation(_ error: Error) -> Bool {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain, error.code == NSUserCancelledError { return true }
        if error.domain == NSOSStatusErrorDomain, error.code == Int(userCanceledErr) { return true }
        return (error.userInfo[NSUnderlyingErrorKey] as? Error).map(isCancellation) ?? false
    }

    // MARK: - 시스템 설정

    /// 앱이 여러 곳에 복사되어 있어도 같은 앱으로 보도록 번들 ID로 비교한다.
    private static func isSystemDefault() -> Bool {
        guard let id = Bundle.main.bundleIdentifier,
              let url = NSWorkspace.shared.urlForApplication(toOpen: .pdf) else { return false }
        return Bundle(url: url)?.bundleIdentifier == id
    }

    /// 완료 콜백은 메인 스레드에서 온다는 보장이 없으므로 MainActor에 묶지 않는다.
    private nonisolated static func setSystemDefault() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpen: .pdf) { error in
                if let error {
                    continuation.resume(throwing: error)
                }
                else {
                    continuation.resume()
                }
            }
        }
    }

    // MARK: - 안내

    private static func showPrompt() -> Answer {
        let alert = promptAlert()
        let response = alert.runModal()
        return Answer(accepts: response == .alertFirstButtonReturn, hidesNextTime: alert.suppressionButton?.state == .on)
    }

    static func promptAlert() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "PDF 기본 앱으로 사용할까요?"
        alert.informativeText = "PDF 파일을 더블클릭하면 PDF 편집기로 열립니다.\n\n나중에 메뉴 막대의 ‘PDF 편집기 > \(menuTitle)’에서 다시 바꿀 수 있습니다."
        alert.addButton(withTitle: "기본 앱으로 사용")
        alert.addButton(withTitle: "나중에").keyEquivalent = "\u{1b}"
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "다시 보지 않기"
        return alert
    }

    private static func showFailureAlert(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "PDF 기본 앱을 바꾸지 못했습니다"
        alert.informativeText = "\(error.localizedDescription)\n\nFinder에서 PDF 파일을 선택하고 ⌘I를 누른 뒤 ‘다음으로 열기’에서 바꿀 수 있습니다."
        alert.runModal()
    }
}
