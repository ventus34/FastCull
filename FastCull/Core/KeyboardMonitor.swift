import AppKit

@MainActor
public final class KeyboardMonitor {
    public struct Actions {
        public let next: () -> Void
        public let previous: () -> Void
        public let pageUp: () -> Void
        public let pageDown: () -> Void
        public let first: () -> Void
        public let last: () -> Void
        public let copy: () -> Void
        public let move: () -> Void
        public let trash: () -> Void
        public let setTarget: () -> Void
        public let selectSlot: (Int) -> Void
        public let undo: () -> Void
        public let toggleZoom: () -> Void
        public let toggleNeighborPreviews: () -> Void
        public let openFolder: () -> Void
        public let save: () -> Void
        public let shouldIgnoreEvents: () -> Bool

        public init(
            next: @escaping () -> Void,
            previous: @escaping () -> Void,
            pageUp: @escaping () -> Void = {},
            pageDown: @escaping () -> Void = {},
            first: @escaping () -> Void = {},
            last: @escaping () -> Void = {},
            copy: @escaping () -> Void,
            move: @escaping () -> Void,
            trash: @escaping () -> Void,
            setTarget: @escaping () -> Void,
            selectSlot: @escaping (Int) -> Void,
            undo: @escaping () -> Void,
            toggleZoom: @escaping () -> Void,
            toggleNeighborPreviews: @escaping () -> Void = {},
            openFolder: @escaping () -> Void,
            save: @escaping () -> Void = {},
            shouldIgnoreEvents: @escaping () -> Bool = { false }
        ) {
            self.next = next
            self.previous = previous
            self.pageUp = pageUp
            self.pageDown = pageDown
            self.first = first
            self.last = last
            self.copy = copy
            self.move = move
            self.trash = trash
            self.setTarget = setTarget
            self.selectSlot = selectSlot
            self.undo = undo
            self.toggleZoom = toggleZoom
            self.toggleNeighborPreviews = toggleNeighborPreviews
            self.openFolder = openFolder
            self.save = save
            self.shouldIgnoreEvents = shouldIgnoreEvents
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

    func handleKeyEvent(_ event: NSEvent) -> NSEvent? {
        if NSApp?.modalWindow != nil || event.window?.sheets.isEmpty == false {
            return event
        }

        if actions.shouldIgnoreEvents()
            || event.window?.firstResponder is NSTextView
            || event.window?.firstResponder is NSTextField {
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

        // Some layouts (e.g. French and Czech) require Shift to type digits.
        if relevantModifiers == .shift {
            if let character = event.characters, let slot = Self.slotNumber(for: character) {
                if !event.isARepeat { actions.selectSlot(slot) }
                return nil
            }
            return event
        }

        guard relevantModifiers.isEmpty else {
            return event
        }

        // Arrow keys, Page Up/Down, Home/End, and Delete/Space handled by keyCode first
        switch event.keyCode {
        case 124, 49: // Right Arrow, Space
            actions.next()
            return nil
        case 123: // Left Arrow
            actions.previous()
            return nil
        case 116: // Page Up (also Fn + Up Arrow)
            actions.pageUp()
            return nil
        case 121: // Page Down (also Fn + Down Arrow)
            actions.pageDown()
            return nil
        case 115: // Home (also Fn + Left Arrow)
            if !event.isARepeat {
                actions.first()
            }
            return nil
        case 119: // End (also Fn + Right Arrow)
            if !event.isARepeat {
                actions.last()
            }
            return nil
        case 51, 117: // Backspace/Delete, Forward Delete
            if !event.isARepeat { actions.trash() }
            return nil
        default:
            break
        }

        guard let character = event.charactersIgnoringModifiers?.lowercased() else {
            return event
        }

        if let slot = Self.slotNumber(for: character) {
            if !event.isARepeat { actions.selectSlot(slot) }
            return nil
        }

        switch character {
        case "c":
            if !event.isARepeat { actions.copy() }
            return nil
        case "m":
            if !event.isARepeat { actions.move() }
            return nil
        case "d":
            if !event.isARepeat { actions.trash() }
            return nil
        case "s":
            if !event.isARepeat {
                actions.save()
            }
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
        case "p":
            if !event.isARepeat {
                actions.toggleNeighborPreviews()
            }
            return nil
        default:
            return event
        }
    }

    private static func slotNumber(for character: String) -> Int? {
        switch character {
        case "1", "2", "3", "4", "5": return Int(character)
        default: return nil
        }
    }
}
