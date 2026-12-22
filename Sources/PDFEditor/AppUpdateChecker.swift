import AppKit

/// 업데이트 확인 설정을 저장하고 읽는다.
struct AppUpdatePreferences {
    static let checkOnLaunchKey = "PDFEditor.checkForUpdateOnLaunch"
    static let snoozeUntilKey = "PDFEditor.updatePromptSnoozeUntil"

    var defaults: UserDefaults = .standard

    /// 실행 시 업데이트 확인 여부. 저장된 값이 없으면 켜짐이다.
    var checkOnLaunch: Bool {
        get { defaults.object(forKey: Self.checkOnLaunchKey) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Self.checkOnLaunchKey) }
    }

    /// 지정한 시각에 업데이트 안내를 숨기는 기간인지 확인한다.
    func isSnoozed(at date: Date = Date()) -> Bool {
        guard let until = defaults.object(forKey: Self.snoozeUntilKey) as? Date else { return false }
        return until > date
    }

    /// 지정한 날 수만큼 업데이트 안내를 숨긴다.
    func snooze(forDays days: Int = 7, from date: Date = Date()) {
        defaults.set(date.addingTimeInterval(TimeInterval(days * 86_400)), forKey: Self.snoozeUntilKey)
    }
}

/// `1.2.3` 또는 `v1.2.3` 형태의 버전을 비교한다.
struct AppVersion: Comparable {
    let components: [Int]

    init?(string: String) {
        var value = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.first == "v" || value.first == "V" { value.removeFirst() }

        var parsed: [Int] = []
        for part in value.split(separator: ".", omittingEmptySubsequences: false) {
            guard let number = Int(part.prefix(while: \.isNumber)) else { return nil }
            parsed.append(number)
        }
        // 1.4와 1.4.0을 같은 버전으로 보기 위해 끝의 0을 뺀다.
        while parsed.count > 1, parsed.last == 0 { parsed.removeLast() }
        components = parsed
    }

    static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        lhs.components.lexicographicallyPrecedes(rhs.components)
    }
}

/// GitHub의 최신 릴리즈와 앱 버전을 비교해 업데이트를 안내한다.
@MainActor
final class AppUpdateChecker {
    enum CheckResult: Equatable {
        case updateAvailable(local: String, remote: String, pageURL: URL)
        case upToDate(local: String, remote: String)
        case unavailable
    }

    let preferences = AppUpdatePreferences()
    private var checkTask: Task<Void, Never>?
    /// 사용자가 직접 요청했는지 여부. 자동 확인 중에 메뉴를 눌러도 결과를 알려 주기 위해 따로 둔다.
    private var isManual = false

    /// 앱 시작 시 확인한다. 새 버전이 있을 때만 안내한다.
    func checkOnLaunch() {
        guard preferences.checkOnLaunch, !preferences.isSnoozed() else { return }
        startCheck()
    }

    /// 메뉴에서 직접 확인한다. 최신 버전이거나 실패해도 결과를 알려 준다.
    func checkManually() {
        isManual = true
        startCheck()
    }

    private func startCheck() {
        guard checkTask == nil else { return }
        checkTask = Task { [weak self] in
            let result = await Self.performCheck()
            await self?.present(result)
            self?.isManual = false
            self?.checkTask = nil
        }
    }

    // MARK: - 버전 조회

    /// API 호출 횟수 제한을 피하려고 최신 릴리즈 페이지의 리다이렉트 주소에서 태그를 읽는다.
    private static func performCheck() async -> CheckResult {
        guard let local = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let latestURL = URL(string: "https://github.com/pkh0225/PDFEditor/releases/latest") else { return .unavailable }

        var request = URLRequest(url: latestURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.httpMethod = "HEAD"
        request.setValue("PDFEditor", forHTTPHeaderField: "User-Agent")
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let pageURL = http.url else { return .unavailable }
            return compare(local: local, releaseURL: pageURL)
        }
        catch {
            // 실패 안내는 직접 확인할 때만 필요하므로 결과로 넘긴다.
            return .unavailable
        }
    }

    /// 앱 버전과 릴리즈 주소의 태그를 비교한다.
    nonisolated static func compare(local: String, releaseURL: URL) -> CheckResult {
        guard let remote = tagName(from: releaseURL),
              let localVersion = AppVersion(string: local),
              let remoteVersion = AppVersion(string: remote) else { return .unavailable }
        if localVersion < remoteVersion {
            return .updateAvailable(local: local, remote: remote, pageURL: releaseURL)
        }
        return .upToDate(local: local, remote: remote)
    }

    /// `.../releases/tag/1.2.3` 주소에서 태그를 꺼낸다.
    nonisolated static func tagName(from url: URL) -> String? {
        let parts = url.pathComponents
        guard let index = parts.firstIndex(of: "tag"), index + 1 < parts.count else { return nil }
        return parts[index + 1]
    }

    // MARK: - 안내

    private func present(_ result: CheckResult) async {
        // 자동 안내가 열기·저장 창이나 시트 위에 겹치지 않도록 닫힐 때까지 기다린다.
        while !isManual, NSApp.modalWindow != nil || NSApp.windows.contains(where: { $0.attachedSheet != nil }) {
            do {
                try await Task.sleep(for: .milliseconds(500))
            }
            catch {
                return
            }
        }

        let alert = NSAlert()
        switch result {
        case let .updateAvailable(local, remote, pageURL):
            alert.messageText = "새 버전 안내"
            alert.informativeText = "GitHub에 새 버전 \(remote)이 있습니다.\n현재 버전: \(local)\n\nGitHub 릴리즈에서 다시 받아 설치해 주세요."
            alert.addButton(withTitle: "GitHub에서 받기")
            alert.addButton(withTitle: "나중에").keyEquivalent = "\u{1b}"
            alert.showsSuppressionButton = !isManual
            alert.suppressionButton?.title = "일주일 동안 보지 않기"
            let response = alert.runModal()
            if alert.showsSuppressionButton, alert.suppressionButton?.state == .on { preferences.snooze() }
            if response == .alertFirstButtonReturn { NSWorkspace.shared.open(pageURL) }
        case let .upToDate(local, remote):
            guard isManual else { return }
            alert.messageText = "최신 버전입니다"
            alert.informativeText = "현재 버전 \(local) · GitHub 최신 \(remote)"
            alert.runModal()
        case .unavailable:
            guard isManual else { return }
            alert.messageText = "업데이트를 확인하지 못했습니다"
            alert.informativeText = "네트워크 상태를 확인한 뒤 다시 시도해 주세요."
            alert.runModal()
        }
    }
}
