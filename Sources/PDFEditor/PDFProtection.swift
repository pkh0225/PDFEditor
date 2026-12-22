import Foundation
import PDFKit

/// PDF의 암호와 편집 제한. 저장할 때 원래 보호 상태를 유지하는 데 쓴다.
/// 암호는 메모리에만 두고 디스크에 남기지 않는다.
struct PDFProtection: Equatable {
    /// 다음 저장 때 적용할 암호 변경
    enum Change: Equatable {
        case set(String)
        case remove
    }

    enum Failure: LocalizedError {
        case data
        case ownerPasswordNeeded
        case notProtected

        var errorDescription: String? {
            switch self {
            case .data:
                return "PDF 데이터를 만들 수 없습니다."
            case .ownerPasswordNeeded:
                return "이 PDF의 암호나 편집 제한을 유지할 수 없어 저장하지 않았습니다.\n파일 메뉴의 “암호 설정…”에서 소유자 암호를 입력한 뒤 다시 저장하세요."
            case .notProtected:
                return "PDF에 암호를 걸 수 없어 저장하지 않았습니다.\n파일 메뉴의 “암호 설정…”에서 다른 암호를 정한 뒤 다시 저장하세요."
            }
        }
    }

    /// 만든 데이터와, 원래 암호화를 그대로 두지 못하고 새로 암호화했는지 여부
    struct Output {
        let data: Data
        let isRewritten: Bool
    }

    /// 제한이 하나도 없을 때의 권한 값
    private static let allPermissions: UInt = [
        PDFAccessPermissions.allowsLowQualityPrinting, .allowsHighQualityPrinting, .allowsDocumentChanges, .allowsDocumentAssembly,
        .allowsContentCopying, .allowsContentAccessibility, .allowsCommenting, .allowsFormFieldEntry,
    ].reduce(0) { $0 | $1.rawValue }
    /// PDFKit이 쓰는 암호화 방식은 앞 32자까지만 구분한다.
    static let maximumLength = 32

    /// 문서를 여는 암호. nil이면 암호 없이 열린다.
    private(set) var openPassword: String?
    /// 모든 권한을 얻는 소유자 암호. 모르면 nil이다.
    private(set) var ownerPassword: String?
    /// 소유자 암호 없이 열었을 때 허용되는 작업
    private(set) var permissions: UInt
    /// 원본의 암호화를 PDFKit이 그대로 쓸 수 있는가.
    private var keepsEncryption = true
    /// 앱이 새로 암호화해 저장한 뒤인가. 열려 있는 문서에 남은 원래 암호화를 더는 쓰지 않는다.
    private(set) var isRewritten = false

    /// 연 문서의 보호 상태를 읽는다. `source`는 문서를 읽어 들인 파일 데이터다. 지킬 암호나 제한이 없으면 nil.
    init?(document: PDFDocument, password: String?, source: Data) {
        guard document.isEncrypted else { return nil }
        if password == nil, document.accessPermissions.rawValue == Self.allPermissions { return nil }
        openPassword = password
        ownerPassword = document.permissionsStatus == .owner ? password : nil
        permissions = document.accessPermissions.rawValue
        // PDFKit은 AES-256으로 저장하지 못한다. 소유자 암호로 연 문서는 따로 있던 열기 암호가 사라져도
        // 저장 결과만 봐서는 알 수 없으므로 원본의 방식을 확인한다. 암호화 정보는 항상 읽을 수 있는 글자로 적혀 있다.
        keepsEncryption = source.range(of: Data("/AESV3".utf8)) == nil
    }

    /// 암호 하나로 열기와 모든 권한을 함께 다루는 새 보호 상태
    init(password: String) {
        openPassword = password
        ownerPassword = password
        permissions = Self.allPermissions
        isRewritten = true
    }

    /// 새 암호로 쓸 수 있는가. PDFKit은 영문·숫자·기호가 아닌 글자를 받으면 오류 없이 암호를 걸지 않는다.
    static func isUsable(_ password: String) -> Bool {
        (1...maximumLength).contains(password.utf8.count) && password.utf8.allSatisfy { (0x20...0x7E).contains($0) }
    }

    private var isRestricted: Bool { permissions != Self.allPermissions }

    /// 암호를 바꾸거나 풀기 전에 소유자 암호를 확인해야 하는가.
    var needsOwnerPassword: Bool { isRestricted && ownerPassword == nil }

    mutating func confirmOwner(_ password: String) { ownerPassword = password }

    /// 발췌·분할한 새 파일에 걸 보호. 암호 없이 열리고 소유자 암호도 모르면 nil이다.
    var forDerivedFile: PDFProtection? {
        guard needsOwnerPassword else { return self }
        guard openPassword != nil else { return nil }
        // 소유자 암호를 모르면 아무도 모르는 값을 넣어, 새 파일에서도 편집 제한이 풀리지 않게 한다.
        var result = self
        result.ownerPassword = String(UUID().uuidString.prefix(Self.maximumLength))
        return result
    }

    // MARK: - 데이터 만들기

    /// 보호 상태를 지켜 저장할 데이터를 만든다. `target`이 nil이면 암호 없는 데이터를 만든다.
    static func data(from document: PDFDocument, target: PDFProtection?) throws -> Output {
        guard let target else { return Output(data: try unprotectedData(from: document), isRewritten: false) }
        // PDFKit은 원래 암호로 열 수 없는 파일을 만들 때가 있어, 결과를 확인한 뒤에만 쓴다.
        if target.keepsEncryption, !target.isRewritten, let data = document.dataRepresentation(),
           target.protects(data, pageCount: document.pageCount) {
            return Output(data: data, isRewritten: false)
        }
        return Output(data: try target.encrypted(document), isRewritten: true)
    }

    static func unprotectedData(from document: PDFDocument) throws -> Data {
        guard document.isEncrypted else {
            guard let data = document.dataRepresentation() else { throw Failure.data }
            return data
        }
        // 소유자 암호 없이 열기 암호만 지정하면 PDFKit이 암호화를 빼고 저장한다. 문서화된 동작이 아니므로 결과를 확인한다.
        guard let data = document.dataRepresentation(options: [PDFDocumentWriteOption.userPasswordOption: "x"]),
              let saved = PDFDocument(data: data), !saved.isEncrypted, saved.pageCount == document.pageCount else { throw Failure.data }
        return data
    }

    /// 새로 암호화할 수 있는가. 제한된 문서는 소유자 암호를 알아야 제한을 유지할 수 있다.
    var canEncrypt: Bool { !needsOwnerPassword }

    func encrypted(_ document: PDFDocument) throws -> Data {
        guard canEncrypt, let owner = ownerPassword ?? openPassword else { throw Failure.ownerPasswordNeeded }
        let options: [AnyHashable: Any] = [
            PDFDocumentWriteOption.userPasswordOption: openPassword ?? "",
            PDFDocumentWriteOption.ownerPasswordOption: owner,
            PDFDocumentWriteOption.accessPermissionsOption: NSNumber(value: permissions),
        ]
        guard let data = document.dataRepresentation(options: options) else { throw Failure.data }
        guard protects(data, pageCount: document.pageCount) else { throw Failure.notProtected }
        return data
    }

    /// 만든 파일을 다시 열어 암호와 편집 제한이 그대로인지 확인한다.
    func protects(_ data: Data, pageCount: Int) -> Bool {
        guard let saved = PDFDocument(data: data), saved.isEncrypted, saved.pageCount == pageCount,
              saved.isLocked == (openPassword != nil) else { return false }
        if let openPassword {
            guard saved.unlock(withPassword: openPassword) else { return false }
        }
        // 열기 암호와 소유자 암호가 같으면 모든 권한으로 열린다.
        if openPassword != nil, openPassword == ownerPassword { return saved.permissionsStatus == .owner }
        guard saved.accessPermissions.rawValue == permissions else { return false }
        guard let ownerPassword else { return true }
        return saved.unlock(withPassword: ownerPassword) && saved.permissionsStatus == .owner
    }

    /// 새로 암호화해 저장한 뒤의 상태. 모르던 소유자 암호는 여는 암호로 바뀌어 있다.
    var afterRewriting: PDFProtection {
        var result = self
        result.ownerPassword = ownerPassword ?? openPassword
        result.isRewritten = true
        return result
    }
}
