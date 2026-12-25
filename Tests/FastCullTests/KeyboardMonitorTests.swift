import AppKit
import Testing
@testable import FastCull

@Suite
@MainActor
struct KeyboardMonitorTests {
    private struct Key: Sendable {
        let characters: String
        let code: UInt16

        static let copy = Key(characters: "c", code: 8)
        static let move = Key(characters: "m", code: 46)
        static let trash = Key(characters: "d", code: 2)
        static let backspace = Key(characters: "\u{7f}", code: 51)
        static let delete = Key(characters: "\u{f728}", code: 117)
    }

    private func event(
        _ key: Key,
        modifiers: NSEvent.ModifierFlags = [],
        repeating: Bool = false,
        charactersIgnoringModifiers: String? = nil
    ) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: 0, context: nil, characters: key.characters,
            charactersIgnoringModifiers: charactersIgnoringModifiers ?? key.characters,
            isARepeat: repeating, keyCode: key.code
        ))
    }

    @Test(arguments: [
        Key.copy, .move, .trash, .backspace, .delete
    ])
    private func fileActionsConsumeRepeatsWithoutExecuting(key: Key) throws {
        var calls: [String] = []
        let monitor = KeyboardMonitor(actions: .init(
            next: {}, previous: {}, copy: { calls.append("copy") },
            move: { calls.append("move") }, trash: { calls.append("trash") },
            setTarget: {}, selectSlot: { _ in }, undo: {}, toggleZoom: {}, openFolder: {}
        ))
        for repeatFlag in [true, false, true, true, false] {
            #expect(monitor.handleKeyEvent(try event(key, repeating: repeatFlag)) == nil)
        }
        let expected = key.code == 8 ? "copy" : key.code == 46 ? "move" : "trash"
        #expect(calls == [expected, expected])
    }

    @Test
    func navigationRepeatsAndIgnoredContextsRemainUnchanged() throws {
        var next = 0
        var previous = 0
        var copy = 0
        var ignoring = false
        let monitor = KeyboardMonitor(actions: .init(
            next: { next += 1 }, previous: { previous += 1 }, copy: { copy += 1 },
            move: {}, trash: {}, setTarget: {}, selectSlot: { _ in },
            undo: {}, toggleZoom: {}, openFolder: {}, shouldIgnoreEvents: { ignoring }
        ))
        for repeating in [false, true, true] {
            for key in [Key(characters: "\u{f703}", code: 124), Key(characters: " ", code: 49)] {
                #expect(monitor.handleKeyEvent(try event(key, repeating: repeating)) == nil)
            }
            #expect(monitor.handleKeyEvent(try event(Key(characters: "\u{f702}", code: 123), repeating: repeating)) == nil)
        }
        #expect(next == 6)
        #expect(previous == 3)
        ignoring = true
        let copyEvent = try event(.copy)
        #expect(monitor.handleKeyEvent(copyEvent) === copyEvent)
        #expect(copy == 0)
    }

    @Test
    func slotShortcutsUseTypedDigitsAndRespectModifiers() throws {
        var slots: [Int] = []
        var copies = 0
        let monitor = KeyboardMonitor(actions: .init(
            next: {}, previous: {}, copy: { copies += 1 }, move: {}, trash: {},
            setTarget: {}, selectSlot: { slots.append($0) },
            undo: {}, toggleZoom: {}, openFolder: {}
        ))
        for modifiers: NSEvent.ModifierFlags in [[], .shift] {
            for slot in 1...5 {
                let key = Key(characters: String(slot), code: UInt16([18, 19, 20, 21, 23][slot - 1]))
                #expect(monitor.handleKeyEvent(try event(key, modifiers: modifiers)) == nil)
                #expect(monitor.handleKeyEvent(try event(key, modifiers: modifiers, repeating: true)) == nil)
            }
        }
        #expect(slots == [1, 2, 3, 4, 5, 1, 2, 3, 4, 5])
        let ignored: [(Key, NSEvent.ModifierFlags)] = [
            (Key(characters: "!", code: 18), .shift),
            (Key(characters: "&", code: 18), []),
            (Key(characters: "1", code: 18), .command),
            (Key(characters: "1", code: 18), .option),
            (Key(characters: "1", code: 18), .control),
            (Key(characters: "1", code: 18), [.shift, .command]),
            (.copy, .shift)
        ]
        for (key, modifiers) in ignored {
            let input = try event(key, modifiers: modifiers)
            #expect(monitor.handleKeyEvent(input) === input)
        }
        // A shifted symbol must not select a slot even if an event reports a
        // digit in its modifier-independent representation.
        let symbol = try event(Key(characters: "!", code: 18), modifiers: .shift,
                               charactersIgnoringModifiers: "1")
        #expect(monitor.handleKeyEvent(symbol) === symbol)
        #expect(slots.count == 10)
        let digit = try event(Key(characters: "1", code: 18), modifiers: .shift,
                              charactersIgnoringModifiers: "&")
        #expect(monitor.handleKeyEvent(digit) == nil)
        #expect(slots.last == 1)
        #expect(slots.count == 11)
        #expect(copies == 0)
    }

    @Test
    func toggleNeighborPreviewsShortcutRespectsRepeatsAndModifiers() throws {
        var toggles = 0
        let monitor = KeyboardMonitor(actions: .init(
            next: {}, previous: {}, copy: {}, move: {}, trash: {},
            setTarget: {}, selectSlot: { _ in }, undo: {}, toggleZoom: {},
            toggleNeighborPreviews: { toggles += 1 }, openFolder: {}
        ))
        let pKey = Key(characters: "p", code: 35)
        #expect(monitor.handleKeyEvent(try event(pKey)) == nil)
        #expect(monitor.handleKeyEvent(try event(pKey, repeating: true)) == nil)
        #expect(toggles == 1)

        for modifiers: NSEvent.ModifierFlags in [.command, .shift, .option, .control] {
            let input = try event(pKey, modifiers: modifiers)
            #expect(monitor.handleKeyEvent(input) === input)
        }
        #expect(toggles == 1)
    }
}
