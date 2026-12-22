import PDFKit

/// 목차 한 항목과 그 아래 항목의 상태. 실행 취소할 때 목차 전체를 이 상태로 되돌린다.
/// 웹 주소처럼 앱이 편집하지 않는 정보가 남도록 항목 객체를 그대로 다시 쓴다.
struct OutlineState {
    let item: PDFOutline
    let label: String?
    let destination: PDFDestination?
    let children: [OutlineState]

    static func capture(_ parent: PDFOutline) -> [OutlineState] {
        parent.children.map {
            OutlineState(item: $0, label: $0.label, destination: $0.destination, children: capture($0))
        }
    }

    static func restore(_ states: [OutlineState], in parent: PDFOutline) {
        while parent.numberOfChildren > 0 { parent.child(at: 0)?.removeFromParent() }
        for (index, state) in states.enumerated() {
            let item = state.item
            if item.parent != nil { item.removeFromParent() }
            if item.label != state.label { item.label = state.label }
            // 웹 주소를 여는 항목에 빈 대상을 넣으면 주소가 지워질 수 있으므로 바뀐 경우에만 쓴다.
            if item.destination !== state.destination { item.destination = state.destination }
            restore(state.children, in: item)
            parent.insertChild(item, at: index)
        }
    }
}

/// 목차 항목을 옮길 방향
enum OutlineMove {
    case up, down
    /// 바로 위 항목의 하위 항목으로 넣는다.
    case indent
    /// 상위 항목과 같은 단계로 꺼낸다.
    case outdent
}

extension PDFOutline {
    var children: [PDFOutline] { (0..<numberOfChildren).compactMap { child(at: $0) } }

    /// 모든 단계의 하위 항목
    var descendants: [PDFOutline] { children.flatMap { [$0] + $0.descendants } }

    func canMove(_ move: OutlineMove) -> Bool {
        guard let parent else { return false }
        switch move {
        case .up, .indent: return index > 0
        case .down: return index < parent.numberOfChildren - 1
        case .outdent: return parent.parent != nil
        }
    }

    func move(_ move: OutlineMove) {
        guard canMove(move), let parent else { return }
        let position = index
        switch move {
        case .up, .down:
            removeFromParent()
            parent.insertChild(self, at: move == .up ? position - 1 : position + 1)
        case .indent:
            guard let sibling = parent.child(at: position - 1) else { return }
            removeFromParent()
            sibling.insertChild(self, at: sibling.numberOfChildren)
        case .outdent:
            guard let grandparent = parent.parent else { return }
            let parentPosition = parent.index
            removeFromParent()
            grandparent.insertChild(self, at: parentPosition + 1)
        }
    }
}
