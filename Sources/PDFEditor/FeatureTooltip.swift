import AppKit
import SwiftUI

extension View {
    /// 마우스를 잠시 올리면 기능 설명을 작은 창으로 표시한다.
    func featureTooltip(_ text: String) -> some View {
        modifier(FeatureTooltipModifier(text: text))
    }
}

/// 마우스를 올린 동안 기능 설명 창을 표시한다.
private struct FeatureTooltipModifier: ViewModifier {
    let text: String
    @State private var presenter = TooltipPresenter()

    func body(content: Content) -> some View {
        content
            .onHover { inside in
                if inside { presenter.schedule(text) }
                else { presenter.hide() }
            }
            .onDisappear { presenter.hide() }
            .accessibilityHint(Text(text))
    }
}

@MainActor
/// 툴팁 표시 지연과 창의 수명을 관리한다.
private final class TooltipPresenter {
    private var pending: Task<Void, Never>?
    private var panel: NSPanel?
    private var clickMonitor: Any?

    func schedule(_ text: String) {
        hide()
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            // 버튼을 누르면 대기 중인 표시와 열린 툴팁을 모두 닫는다.
            self?.hide()
            return event
        }
        pending = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled, let self else { return }
            self.show(text)
        }
    }

    func hide() {
        if let clickMonitor {
            NSEvent.removeMonitor(clickMonitor)
            self.clickMonitor = nil
        }
        pending?.cancel()
        pending = nil
        panel?.orderOut(nil)
        panel = nil
    }

    private func show(_ text: String) {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 12)
        label.textColor = .labelColor
        label.preferredMaxLayoutWidth = 320
        let size = label.fittingSize
        let padding: CGFloat = 9
        let frame = NSRect(x: 0, y: 0, width: min(size.width, 320) + padding * 2, height: size.height + padding * 2)
        let background = NSVisualEffectView(frame: frame)
        background.material = .popover
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 7
        background.layer?.masksToBounds = true
        label.frame = frame.insetBy(dx: padding, dy: padding)
        background.addSubview(label)

        let window = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.ignoresMouseEvents = true
        window.level = .popUpMenu
        window.contentView = background
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .zero
        let x = min(max(mouse.x + 12, visible.minX), max(visible.minX, visible.maxX - frame.width))
        let y = max(visible.minY, mouse.y - frame.height - 18)
        window.setFrameOrigin(NSPoint(x: x, y: y))
        window.orderFrontRegardless()
        panel = window
    }
}
