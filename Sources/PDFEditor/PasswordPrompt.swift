import AppKit
import PDFKit

/// 암호를 입력받는 창
@MainActor
enum PasswordPrompt {
    enum Unlock {
        /// 연 암호. 암호 없이 열리는 문서는 nil이다.
        case opened(password: String?)
        case cancelled
    }

    /// 잠긴 문서를 암호를 물어 연다. 맞을 때까지 다시 묻는다.
    static func unlock(_ document: PDFDocument, name: String) -> Unlock {
        guard document.isLocked, !document.unlock(withPassword: "") else { return .opened(password: nil) }
        var message = "이 PDF를 열려면 암호를 입력하세요."
        while let password = ask(title: "“\(name)”은(는) 암호로 보호되어 있습니다", message: message, confirm: "열기") {
            if document.unlock(withPassword: password) { return .opened(password: password) }
            message = "암호가 맞지 않습니다. 다시 입력하세요."
            if !password.utf8.allSatisfy({ $0 < 0x80 }) {
                message += "\n한글처럼 영문이 아닌 글자가 들어간 암호는 맞더라도 열지 못할 수 있습니다."
            }
        }
        return .cancelled
    }

    /// 편집 제한을 풀 소유자 암호를 물어 문서에 적용한다. 취소하면 nil.
    static func unlockOwner(_ document: PDFDocument) -> String? {
        var message = "작성자가 편집을 제한한 PDF입니다. 암호를 바꾸거나 제한을 풀려면 소유자 암호를 입력하세요."
        while let password = ask(title: "소유자 암호가 필요합니다", message: message, confirm: "확인") {
            // 이미 열린 문서는 틀린 암호에도 true를 돌려주므로 얻은 권한으로 판단한다.
            _ = document.unlock(withPassword: password)
            if document.permissionsStatus == .owner { return password }
            message = "소유자 암호가 맞지 않습니다. 다시 입력하세요."
        }
        return nil
    }

    private static func ask(title: String, message: String, confirm: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: confirm)
        alert.addButton(withTitle: "취소")
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "암호"
        field.setAccessibilityLabel("암호")
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue
    }

    /// 새 암호를 정하거나 지금 암호를 푼다. 취소하면 nil.
    static func askChange(isProtected: Bool) -> PDFProtection.Change? {
        let guide = "영문, 숫자, 기호로 \(PDFProtection.maximumLength)자까지 쓸 수 있습니다. 암호를 잊으면 파일을 열 수 없습니다.\n다음에 저장할 때 적용되며, RC4 128비트 방식으로 암호화합니다."
        var problem: String?
        while true {
            let alert = NSAlert()
            alert.messageText = isProtected ? "암호 변경 또는 해제" : "암호 설정"
            alert.informativeText = [problem, guide].compactMap { $0 }.joined(separator: "\n\n")
            alert.addButton(withTitle: isProtected ? "암호 변경" : "암호 설정")
            alert.addButton(withTitle: "취소")
            if isProtected { alert.addButton(withTitle: "암호 해제") }

            let password = NSSecureTextField(frame: NSRect(x: 0, y: 32, width: 260, height: 24))
            password.placeholderString = "새 암호"
            password.setAccessibilityLabel("새 암호")
            let repeated = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
            repeated.placeholderString = "새 암호 확인"
            repeated.setAccessibilityLabel("새 암호 확인")
            password.nextKeyView = repeated
            repeated.nextKeyView = password
            let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 56))
            accessory.addSubview(password)
            accessory.addSubview(repeated)
            alert.accessoryView = accessory
            alert.window.initialFirstResponder = password

            switch alert.runModal() {
            case .alertFirstButtonReturn:
                if !PDFProtection.isUsable(password.stringValue) {
                    problem = "이 암호는 쓸 수 없습니다. 아래 조건에 맞게 입력하세요."
                }
                else if password.stringValue != repeated.stringValue {
                    problem = "두 칸에 입력한 암호가 다릅니다."
                }
                else {
                    return .set(password.stringValue)
                }
            case .alertThirdButtonReturn:
                return .remove
            default:
                return nil
            }
        }
    }

    /// 원래 암호화를 그대로 둘 수 없을 때 계속 저장할지 묻는다.
    static func confirmRewriting() -> Bool {
        confirm(title: "이 PDF의 암호화 방식이 바뀝니다",
                message: "암호는 유지되지만 원래 방식 그대로 저장할 수 없어 RC4 128비트로 다시 암호화합니다.\n열기 암호와 소유자 암호가 서로 달랐다면, 앱에 입력한 암호만 남을 수 있습니다.",
                button: "계속 저장")
    }

    static func confirmUnprotectedImages() -> Bool {
        confirm(title: "이미지에는 암호가 걸리지 않습니다",
                message: "암호로 보호된 문서지만, 저장한 JPG 파일은 누구나 열 수 있습니다.", button: "계속")
    }

    static func confirmUnprotectedPages() -> Bool {
        confirm(title: "암호가 없는 문서로 페이지를 보냅니다",
                message: "암호로 보호된 문서의 페이지지만, 받는 문서에는 암호가 없어 저장하면 누구나 볼 수 있습니다.", button: "계속")
    }

    private static func confirm(title: String, message: String, button: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "취소")
        return alert.runModal() == .alertFirstButtonReturn
    }
}
