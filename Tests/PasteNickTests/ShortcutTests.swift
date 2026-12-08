import AppKit
import Carbon
import XCTest
@testable import pasteNick

final class ShortcutTests: XCTestCase {
    func testCommandShiftVIsTheDefaultAndPreviousChordCanStillBeRecorded() {
        XCTAssertEqual(ShortcutBinding.standard.display, "⇧⌘V")
        XCTAssertEqual(ShortcutBinding.standard.carbonModifiers, UInt32(shiftKey | cmdKey))
        XCTAssertNil(ShortcutBinding.standard.validationError)

        let singleModifier = ShortcutBinding(keyCode: UInt16(kVK_ANSI_V), modifiers: .command, keyLabel: "V")
        let previousDefault = ShortcutBinding(keyCode: UInt16(kVK_ANSI_V), modifiers: [.control, .option], keyLabel: "V")
        XCTAssertNotNil(singleModifier.validationError)
        XCTAssertNil(previousDefault.validationError)
    }

    @MainActor
    func testRegisteredShortcutActsOnPressWithoutRequiringRelease() throws {
        _ = NSApplication.shared
        let suite = "com.pastenick.shortcut-test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        var actionCount = 0
        let shortcut = Shortcut(defaults: defaults) { actionCount += 1 }
        defer {
            shortcut.unregister()
            defaults.removePersistentDomain(forName: suite)
        }
        let binding = ShortcutBinding(keyCode: UInt16(kVK_F16), modifiers: [.control, .option, .shift, .command],
                                      keyLabel: "F16")
        XCTAssertTrue(shortcut.setBinding(binding))

        func dispatch(_ kind: Int, id: UInt32 = 1) throws -> OSStatus {
            var event: EventRef?
            XCTAssertEqual(CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kind), GetCurrentEventTime(),
                                       0, &event), noErr)
            let created = try XCTUnwrap(event)
            defer { ReleaseEvent(created) }
            var identifier = EventHotKeyID(signature: 0x504E434B, id: id) // PNCK
            XCTAssertEqual(SetEventParameter(created, EventParamName(kEventParamDirectObject),
                                             EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size,
                                             &identifier), noErr)
            return SendEventToEventTarget(created, GetEventDispatcherTarget())
        }

        XCTAssertEqual(try dispatch(kEventHotKeyReleased), OSStatus(eventNotHandledErr))
        XCTAssertEqual(actionCount, 0)
        XCTAssertEqual(try dispatch(kEventHotKeyPressed, id: 2), OSStatus(eventNotHandledErr))
        XCTAssertEqual(try dispatch(kEventHotKeyPressed), noErr)
        XCTAssertEqual(actionCount, 1)
        XCTAssertEqual(try dispatch(kEventHotKeyPressed), noErr)
        XCTAssertEqual(actionCount, 2)
    }

    @MainActor
    func testOccupiedShortcutKeepsPreviousRegistrationAndSavedValue() throws {
        _ = NSApplication.shared
        let suite = "com.pastenick.shortcut-test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let shortcut = Shortcut(defaults: defaults) {}
        defer {
            shortcut.unregister()
            defaults.removePersistentDomain(forName: suite)
        }

        let modifiers: NSEvent.ModifierFlags = [.control, .option, .shift, .command]
        let current = ShortcutBinding(keyCode: UInt16(kVK_F17), modifiers: modifiers, keyLabel: "F17")
        let occupied = ShortcutBinding(keyCode: UInt16(kVK_F18), modifiers: modifiers, keyLabel: "F18")
        XCTAssertTrue(shortcut.setBinding(current))
        XCTAssertTrue(shortcut.isRegistered)

        let target = try XCTUnwrap(GetEventDispatcherTarget())
        var occupiedReference: EventHotKeyRef?
        let occupiedID = EventHotKeyID(signature: 0x504E5453, id: 1) // PNTS
        let status = RegisterEventHotKey(UInt32(occupied.keyCode), occupied.carbonModifiers, occupiedID, target,
                                         OptionBits(kEventHotKeyExclusive), &occupiedReference)
        XCTAssertEqual(status, noErr)
        let reference = try XCTUnwrap(occupiedReference)
        defer { UnregisterEventHotKey(reference) }

        XCTAssertFalse(shortcut.setBinding(occupied))
        XCTAssertNotNil(shortcut.errorMessage)
        XCTAssertTrue(shortcut.isRegistered)
        XCTAssertEqual(shortcut.binding, current)
        XCTAssertEqual(Shortcut(defaults: defaults) {}.binding, current)
    }
}
