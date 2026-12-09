import AppKit

@MainActor
public final class KeyboardMonitor {
    public struct Actions {
        public let next: () -> Void
        public let previous: () -> Void
        public let copy: () -> Void
        public let move: () -> Void
        public let trash: () -> Void
        public let setTarget: () -> Void
        public let selectSlot: (Int) -> Void
        public let undo: () -> Void
        public let toggleZoom: () -> Void
        public let openFolder: () -> Void

        public init(
            next: @escaping () -> Void,
            previous: @escaping () -> Void,
            copy: @escaping () -> Void,
            move: @escaping () -> Void,
            trash: @escaping () -> Void,
            setTarget: @escaping () -> Void,
            selectSlot: @escaping (Int) -> Void,
            undo: @escaping () -> Void,
            toggleZoom: @escaping () -> Void,
            openFolder: @escaping () -> Void
        ) {
            self.next = next
            self.previous = previous
            self.copy = copy
            self.move = move
            self.trash = trash
            self.setTarget = setTarget
            self.selectSlot = selectSlot
            self.undo = undo
            self.toggleZoom = toggleZoom
            self.openFolder = openFolder
        }
    }

    private let actions: Actions
    private nonisolated(unsafe) var monitor: Any?

    public init(actions: Actions) {
        self.actions = actions
    }

    deinit {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    public func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleKeyEvent(event)
        }
    }

    public func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    private func handleKeyEvent(_ event: NSEvent) -> NSEvent? {
        if NSApp.modalWindow != nil || event.window?.sheets.isEmpty == false {
            return event
        }

        let relevantModifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])

        if relevantModifiers == .command {
            let key = event.charactersIgnoringModifiers?.lowercased()
            switch key {
            case "z":
                if !event.isARepeat {
                    actions.undo()
                }
                return nil
            case "o":
                if !event.isARepeat {
                    actions.openFolder()
                }
                return nil
            default:
                return event
            }
        }

        guard relevantModifiers.isEmpty else {
            return event
        }

        // Arrow keys and Delete/Space handled by keyCode first
        switch event.keyCode {
        case 124, 49: // Right Arrow, Space
            actions.next()
            return nil
        case 123: // Left Arrow
            actions.previous()
            return nil
        case 51, 117: // Backspace/Delete, Forward Delete
            actions.trash()
            return nil
        default:
            break
        }

        guard let character = event.charactersIgnoringModifiers?.lowercased() else {
            return event
        }

        switch character {
        case "c":
            actions.copy()
            return nil
        case "m":
            actions.move()
            return nil
        case "d":
            actions.trash()
            return nil
        case "t":
            if !event.isARepeat {
                actions.setTarget()
            }
            return nil
        case "z":
            if !event.isARepeat {
                actions.toggleZoom()
            }
            return nil
        case "1":
            if !event.isARepeat { actions.selectSlot(1) }
            return nil
        case "2":
            if !event.isARepeat { actions.selectSlot(2) }
            return nil
        case "3":
            if !event.isARepeat { actions.selectSlot(3) }
            return nil
        case "4":
            if !event.isARepeat { actions.selectSlot(4) }
            return nil
        case "5":
            if !event.isARepeat { actions.selectSlot(5) }
            return nil
        default:
            return event
        }
    }
}
