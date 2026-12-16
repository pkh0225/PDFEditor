import AppKit
import SwiftUI

/// 앱 메뉴 About에서 공유하는 앱 소개 내용
struct AppInfoContent: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            appInfoHeader

            LabeledContent("버전", value: appVersionText)
            LabeledContent("플랫폼", value: "macOS")
            LabeledContent("GitHub") {
                Link("github.com/pkh0225/PDFEditor", destination: appRepositoryURL)
                    .font(.body)
            }
            Text("페이지 삭제·추가·회전·순서 변경과 텍스트/손글씨 주석을 다루는 macOS용 PDF 편집 도구입니다.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var appInfoHeader: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 48, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(appDisplayName)
                    .font(.headline)
                Text("PDF Editor")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }

    private var appDisplayName: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? "PDFEditor"
    }

    private var appVersionText: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "-"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "-"
        return "\(version) (\(build))"
    }

    private var appRepositoryURL: URL {
        URL(string: "https://github.com/pkh0225/PDFEditor")!
    }
}

/// 앱 메뉴 About에서 여는 정보 창
struct AboutView: View {
    var body: some View {
        AppInfoContent()
            .padding(24)
            .frame(width: 360)
            .background(Color(nsColor: .windowBackgroundColor))
    }
}

#Preview("App Info") {
    AppInfoContent()
        .padding()
        .frame(width: 360)
}

#Preview("About") {
    AboutView()
}
