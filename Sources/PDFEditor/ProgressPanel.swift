import AppKit

/// 오래 걸리는 작업을 백그라운드에서 실행하고, 끝날 때까지 진행률 창을 보여 준다.
/// 저장·닫기·종료가 결과를 바로 받아야 하므로, 다른 입력을 막은 채 작업이 끝난 뒤에 반환한다.
@MainActor
final class ProgressPanel: NSObject {
    /// 이보다 빨리 끝나는 작업에는 창이 깜빡이지 않도록 띄우지 않는다.
    private static let delay: TimeInterval = 0.3

    private let title: String
    private let panel: NSPanel
    private let label: NSTextField
    private let indicator = NSProgressIndicator()
    private var isStopped = false

    /// `work`는 백그라운드에서 실행되며, 넘겨받은 closure로 진행률(0~1)을 알린다.
    static func run<Value>(_ title: String, over parent: NSWindow?,
                           work: @escaping (_ report: @escaping (Double) -> Void) -> Value) -> Value {
        let state = ProgressState<Value>()
        let finished = DispatchSemaphore(value: 0)
        // MainActor에 묶이지 않아야 화면이 멈추지 않는다.
        Task.detached(priority: .userInitiated) {
            state.finish(work { state.report($0) })
            finished.signal()
        }
        if finished.wait(timeout: .now() + delay) == .success, let value = state.value { return value }

        let progress = ProgressPanel(title: title)
        progress.show(over: parent)
        let session = NSApp.beginModalSession(for: progress.panel)
        defer {
            NSApp.endModalSession(session)
            progress.panel.orderOut(nil)
        }
        while true {
            if let value = state.value { return value }
            progress.update(state.fraction)
            _ = NSApp.runModalSession(session)
            RunLoop.main.run(mode: .modalPanel, before: Date(timeIntervalSinceNow: 0.05))
        }
    }

    /// 항목을 하나씩 처리하며 "제목 3/20"처럼 보여 준다. 멈추기를 누르면 하던 항목을 기다리지 않고 false를 돌려준다.
    /// `start`는 화면을 막지 않을 작업을 시작해 돌려주고, `finish`는 끝난 결과를 받는다.
    static func runEach<Value: Sendable>(_ title: String, count: Int, over parent: NSWindow?,
                                         start: (Int) -> Task<Value, Never>, finish: (Int, Value) -> Void) -> Bool {
        let progress = ProgressPanel(title: title, canStop: true)
        progress.show(over: parent)
        let session = NSApp.beginModalSession(for: progress.panel)
        defer {
            NSApp.endModalSession(session)
            progress.panel.orderOut(nil)
        }
        for index in 0..<count {
            progress.label.stringValue = "\(title) \(index + 1)/\(count)"
            progress.indicator.doubleValue = Double(index) / Double(count)
            // 첫 화면이 그려진 뒤에 무거운 준비를 시작한다.
            progress.panel.displayIfNeeded()
            let state = ProgressState<Value>()
            let task = start(index)
            Task.detached(priority: .userInitiated) { state.finish(await task.value) }
            while true {
                if progress.isStopped { return false }
                if let value = state.value {
                    finish(index, value)
                    break
                }
                _ = NSApp.runModalSession(session)
                RunLoop.main.run(mode: .modalPanel, before: Date(timeIntervalSinceNow: 0.05))
            }
        }
        return true
    }

    private init(title: String, canStop: Bool = false) {
        self.title = title
        label = NSTextField(labelWithString: title)
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 84), styleMask: [.titled], backing: .buffered, defer: false)
        super.init()
        panel.title = "PDF 편집기"
        panel.isReleasedWhenClosed = false

        // 숫자가 바뀌어도 글자가 흔들리지 않게 한다.
        label.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        label.frame = NSRect(x: 20, y: 46, width: 280, height: 20)
        indicator.isIndeterminate = false
        indicator.minValue = 0
        indicator.maxValue = 1
        indicator.frame = NSRect(x: 20, y: 18, width: 280, height: 20)
        indicator.setAccessibilityLabel(title)
        panel.contentView?.addSubview(label)
        panel.contentView?.addSubview(indicator)
        update(0)
        if canStop {
            let button = NSButton(title: "멈추기", target: self, action: #selector(stop))
            button.keyEquivalent = "\u{1b}"  // Esc
            button.frame = NSRect(x: 216, y: 10, width: 90, height: 30)
            panel.setContentSize(NSSize(width: 320, height: 120))
            label.setFrameOrigin(NSPoint(x: 20, y: 82))
            indicator.setFrameOrigin(NSPoint(x: 20, y: 54))
            panel.contentView?.addSubview(button)
        }
    }

    @objc private func stop() { isStopped = true }

    private func show(over parent: NSWindow?) {
        if let frame = parent?.frame {
            panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2, y: frame.midY - panel.frame.height / 2))
        }
        else {
            panel.center()
        }
        panel.makeKeyAndOrderFront(nil)
    }

    private func update(_ fraction: Double) {
        indicator.doubleValue = fraction
        label.stringValue = "\(title) \(Int(fraction * 100))%"
    }
}

/// 백그라운드 작업과 진행률 창이 함께 쓰는 값. 모든 접근을 lock으로 보호하므로 Sendable로 다뤄도 안전하다.
private final class ProgressState<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storedFraction = 0.0
    private var storedValue: Value?

    var fraction: Double { lock.withLock { storedFraction } }
    var value: Value? { lock.withLock { storedValue } }

    /// 여러 스레드에서 순서가 뒤바뀌어 알려도 진행률이 뒤로 가지 않게 한다.
    func report(_ fraction: Double) {
        lock.withLock { storedFraction = min(max(storedFraction, fraction), 1) }
    }

    func finish(_ value: Value) {
        lock.withLock { storedValue = value }
    }
}
