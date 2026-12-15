import Testing
import Carbon.HIToolbox
import AppKit
@testable import iView

@Suite struct HotkeyTests {
    @Test func defaultHotkeysHaveNoClashesOrDuplicates() {
        let defaults = AppSettings.defaultHotkeys
        #expect(defaults.count == HotkeyAction.allCases.count)
        #expect(Set(defaults.values).count == defaults.count)
        for (action, combo) in defaults {
            #expect(combo.isValid, "Default for \(action.rawValue) should be valid")
            #expect(combo.knownClash == nil, "Default \(combo.display) for \(action.rawValue) should not clash")
        }
    }

    @Test func knownClashDetectsMacAndChromeShortcuts() {
        #expect(KeyCombo.cmdShift(kVK_ANSI_R).knownClash != nil) // Chrome Hard Reload
        #expect(KeyCombo.cmdShift(kVK_ANSI_A).knownClash != nil) // Chrome Search Tabs
        #expect(KeyCombo.cmdShift(kVK_LeftArrow).knownClash != nil) // macOS Select to Line Start
        #expect(KeyCombo(keyCode: UInt32(kVK_ANSI_W), modifiers: UInt32(cmdKey)).knownClash != nil) // Close tab/window
        #expect(KeyCombo(keyCode: UInt32(kVK_ANSI_I), modifiers: UInt32(optionKey | cmdKey)).knownClash != nil) // Chrome DevTools
        #expect(KeyCombo(keyCode: UInt32(kVK_LeftArrow), modifiers: UInt32(controlKey)).knownClash != nil) // macOS Spaces
        #expect(KeyCombo(keyCode: UInt32(kVK_Tab), modifiers: UInt32(controlKey | shiftKey)).knownClash != nil) // Chrome Previous Tab
        #expect(KeyCombo.ctrlOpt(kVK_ANSI_S).knownClash == nil)
        #expect(KeyCombo.mouse(3).knownClash == nil)
    }

    @Test func mouseAndFunctionKeyValidationAndDisplay() {
        #expect(!KeyCombo.mouse(0).isValid)
        #expect(!KeyCombo.mouse(1).isValid)
        #expect(KeyCombo.mouse(0, modifiers: UInt32(controlKey)).isValid)
        #expect(KeyCombo.mouse(1, modifiers: UInt32(optionKey)).isValid)
        #expect(KeyCombo.mouse(2).isValid)
        #expect(KeyCombo.mouse(3).isValid)
        #expect(KeyCombo.mouse(4, modifiers: UInt32(controlKey)).isValid)

        #expect(KeyCombo.mouse(2).display == "Middle Click")
        #expect(KeyCombo.mouse(3).display == "Mouse 4")
        #expect(KeyCombo.mouse(4, modifiers: UInt32(controlKey)).display == "⌃Mouse 5")

        let f8 = KeyCombo(keyCode: UInt32(kVK_F8), modifiers: 0)
        #expect(f8.isValid && f8.display == "F8")
        #expect(!KeyCombo(keyCode: UInt32(kVK_ANSI_A), modifiers: 0).isValid)
        #expect(!KeyCombo(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(shiftKey)).isValid)
    }

    @Test func disabledHotkeysAreExcludedFromActiveMapAndDisplay() {
        var s = AppSettings()
        s.disabledHotkeys = [.recap, .flag]
        #expect(s.activeHotkey(for: .recap) == nil)
        #expect(s.hotkeyDisplay(.recap).isEmpty)
        #expect(s.hotkeyLabel("Recap so far", for: .recap) == "Recap so far")
        #expect(s.hotkeyLabel("Answer now", for: .answer) == "Answer now (⌃⌥A)")
        #expect(s.activeHotkeys[.recap] == nil)
        #expect(s.activeHotkeys[.answer] == AppSettings.defaultHotkeys[.answer])
    }

    @MainActor @Test func mouseMatchingAndCGModifierConversion() {
        let map: [HotkeyAction: KeyCombo] = [
            .answer: .ctrlOpt(kVK_ANSI_A),
            .analyzeScreen: .mouse(3),
            .analyzeRegion: .mouse(3, modifiers: UInt32(optionKey)),
            .flag: .mouse(4, modifiers: UInt32(controlKey | shiftKey)),
        ]
        #expect(HotkeyManager.matchMouse(button: 3, modifiers: 0, in: map) == .analyzeScreen)
        #expect(HotkeyManager.matchMouse(button: 3, modifiers: UInt32(optionKey), in: map) == .analyzeRegion)
        #expect(HotkeyManager.matchMouse(button: 4, modifiers: UInt32(controlKey | shiftKey), in: map) == .flag)
        #expect(HotkeyManager.matchMouse(button: 2, modifiers: 0, in: map) == nil)

        let cgFlags: CGEventFlags = [.maskControl, .maskAlternate, .maskShift, .maskCommand]
        let expected = UInt32(controlKey | optionKey | shiftKey | cmdKey)
        #expect(HotkeyManager.carbonModifiers(from: cgFlags) == expected)
    }
}
