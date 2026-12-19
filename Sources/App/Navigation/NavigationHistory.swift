struct NavigationHistory {
    private(set) var back: [NavigationSnapshot] = []
    private(set) var forward: [NavigationSnapshot] = []

    mutating func record(_ current: NavigationSnapshot) {
        if back.last != current { back.append(current) }
        if back.count > 50 { back.removeFirst() }
        forward.removeAll()
    }

    mutating func goBack(from current: NavigationSnapshot) -> NavigationSnapshot? {
        guard let previous = back.popLast() else { return nil }
        forward.append(current)
        return previous
    }

    mutating func goForward(from current: NavigationSnapshot) -> NavigationSnapshot? {
        guard let next = forward.popLast() else { return nil }
        back.append(current)
        return next
    }

    mutating func remap(_ transform: (NavigationSnapshot) -> NavigationSnapshot) {
        back = back.map(transform)
        forward = forward.map(transform)
    }

    mutating func discardReturn(to destination: NavigationSnapshot) {
        if back.last == destination { back.removeLast() }
    }
}
