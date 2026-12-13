import Foundation
#if os(iOS)
import UIKit
#endif

nonisolated extension Ghostty.Input.Key {
    // Based on src/input/keycodes.zig
    var keyCode: UInt16? {
        switch self {
        // Writing System Keys
        case .backquote: return 0x0032
        case .backslash: return 0x002a
        case .bracketLeft: return 0x0021
        case .bracketRight: return 0x001e
        case .comma: return 0x002b
        case .digit0: return 0x001d
        case .digit1: return 0x0012
        case .digit2: return 0x0013
        case .digit3: return 0x0014
        case .digit4: return 0x0015
        case .digit5: return 0x0017
        case .digit6: return 0x0016
        case .digit7: return 0x001a
        case .digit8: return 0x001c
        case .digit9: return 0x0019
        case .equal: return 0x0018
        case .intlBackslash: return 0x000a
        case .intlRo: return 0x005e
        case .intlYen: return 0x005d
        case .a: return 0x0000
        case .b: return 0x000b
        case .c: return 0x0008
        case .d: return 0x0002
        case .e: return 0x000e
        case .f: return 0x0003
        case .g: return 0x0005
        case .h: return 0x0004
        case .i: return 0x0022
        case .j: return 0x0026
        case .k: return 0x0028
        case .l: return 0x0025
        case .m: return 0x002e
        case .n: return 0x002d
        case .o: return 0x001f
        case .p: return 0x0023
        case .q: return 0x000c
        case .r: return 0x000f
        case .s: return 0x0001
        case .t: return 0x0011
        case .u: return 0x0020
        case .v: return 0x0009
        case .w: return 0x000d
        case .x: return 0x0007
        case .y: return 0x0010
        case .z: return 0x0006
        case .minus: return 0x001b
        case .period: return 0x002f
        case .quote: return 0x0027
        case .semicolon: return 0x0029
        case .slash: return 0x002c

        // Functional Keys
        case .altLeft: return 0x003a
        case .altRight: return 0x003d
        case .backspace: return 0x0033
        case .capsLock: return 0x0039
        case .contextMenu: return 0x006e
        case .controlLeft: return 0x003b
        case .controlRight: return 0x003e
        case .enter: return 0x0024
        case .metaLeft: return 0x0037
        case .metaRight: return 0x0036
        case .shiftLeft: return 0x0038
        case .shiftRight: return 0x003c
        case .space: return 0x0031
        case .tab: return 0x0030
        case .convert: return nil // No Mac keycode
        case .kanaMode: return nil // No Mac keycode
        case .nonConvert: return nil // No Mac keycode

        // Control Pad Section
        case .delete: return 0x0075
        case .end: return 0x0077
        case .help: return nil // No Mac keycode
        case .home: return 0x0073
        case .insert: return 0x0072
        case .pageDown: return 0x0079
        case .pageUp: return 0x0074

        // Arrow Pad Section
        case .arrowDown: return 0x007d
        case .arrowLeft: return 0x007b
        case .arrowRight: return 0x007c
        case .arrowUp: return 0x007e

        // Numpad Section
        case .numLock: return 0x0047
        case .numpad0: return 0x0052
        case .numpad1: return 0x0053
        case .numpad2: return 0x0054
        case .numpad3: return 0x0055
        case .numpad4: return 0x0056
        case .numpad5: return 0x0057
        case .numpad6: return 0x0058
        case .numpad7: return 0x0059
        case .numpad8: return 0x005b
        case .numpad9: return 0x005c
        case .numpadAdd: return 0x0045
        case .numpadBackspace: return nil // No Mac keycode
        case .numpadClear: return nil // No Mac keycode
        case .numpadClearEntry: return nil // No Mac keycode
        case .numpadComma: return 0x005f
        case .numpadDecimal: return 0x0041
        case .numpadDivide: return 0x004b
        case .numpadEnter: return 0x004c
        case .numpadEqual: return 0x0051
        case .numpadMemoryAdd: return nil // No Mac keycode
        case .numpadMemoryClear: return nil // No Mac keycode
        case .numpadMemoryRecall: return nil // No Mac keycode
        case .numpadMemoryStore: return nil // No Mac keycode
        case .numpadMemorySubtract: return nil // No Mac keycode
        case .numpadMultiply: return 0x0043
        case .numpadParenLeft: return nil // No Mac keycode
        case .numpadParenRight: return nil // No Mac keycode
        case .numpadSubtract: return 0x004e
        case .numpadSeparator: return nil // No Mac keycode
        case .numpadUp: return nil // No Mac keycode
        case .numpadDown: return nil // No Mac keycode
        case .numpadRight: return nil // No Mac keycode
        case .numpadLeft: return nil // No Mac keycode
        case .numpadBegin: return nil // No Mac keycode
        case .numpadHome: return nil // No Mac keycode
        case .numpadEnd: return nil // No Mac keycode
        case .numpadInsert: return nil // No Mac keycode
        case .numpadDelete: return nil // No Mac keycode
        case .numpadPageUp: return nil // No Mac keycode
        case .numpadPageDown: return nil // No Mac keycode

        // Function Section
        case .escape: return 0x0035
        case .f1: return 0x007a
        case .f2: return 0x0078
        case .f3: return 0x0063
        case .f4: return 0x0076
        case .f5: return 0x0060
        case .f6: return 0x0061
        case .f7: return 0x0062
        case .f8: return 0x0064
        case .f9: return 0x0065
        case .f10: return 0x006d
        case .f11: return 0x0067
        case .f12: return 0x006f
        case .f13: return 0x0069
        case .f14: return 0x006b
        case .f15: return 0x0071
        case .f16: return 0x006a
        case .f17: return 0x0040
        case .f18: return 0x004f
        case .f19: return 0x0050
        case .f20: return 0x005a
        case .f21: return nil // No Mac keycode
        case .f22: return nil // No Mac keycode
        case .f23: return nil // No Mac keycode
        case .f24: return nil // No Mac keycode
        case .f25: return nil // No Mac keycode
        case .fn: return nil // No Mac keycode
        case .fnLock: return nil // No Mac keycode
        case .printScreen: return nil // No Mac keycode
        case .scrollLock: return nil // No Mac keycode
        case .pause: return nil // No Mac keycode

        // Media Keys
        case .browserBack: return nil // No Mac keycode
        case .browserFavorites: return nil // No Mac keycode
        case .browserForward: return nil // No Mac keycode
        case .browserHome: return nil // No Mac keycode
        case .browserRefresh: return nil // No Mac keycode
        case .browserSearch: return nil // No Mac keycode
        case .browserStop: return nil // No Mac keycode
        case .eject: return nil // No Mac keycode
        case .launchApp1: return nil // No Mac keycode
        case .launchApp2: return nil // No Mac keycode
        case .launchMail: return nil // No Mac keycode
        case .mediaPlayPause: return nil // No Mac keycode
        case .mediaSelect: return nil // No Mac keycode
        case .mediaStop: return nil // No Mac keycode
        case .mediaTrackNext: return nil // No Mac keycode
        case .mediaTrackPrevious: return nil // No Mac keycode
        case .power: return nil // No Mac keycode
        case .sleep: return nil // No Mac keycode
        case .audioVolumeDown: return 0x0049
        case .audioVolumeMute: return 0x004a
        case .audioVolumeUp: return 0x0048
        case .wakeUp: return nil // No Mac keycode

        // Legacy, Non-standard, and Special Keys
        case .copy: return nil // No Mac keycode
        case .cut: return nil // No Mac keycode
        case .paste: return nil // No Mac keycode
        }
    }

    #if os(iOS)
    /// Create a Key from a UIKeyboardHIDUsage code (iOS hardware keyboard)
    init?(uiKeyCode: UIKeyboardHIDUsage) {
        // Map UIKeyboardHIDUsage to Ghostty Key
        switch uiKeyCode {
        // Letters
        case .keyboardA: self = .a
        case .keyboardB: self = .b
        case .keyboardC: self = .c
        case .keyboardD: self = .d
        case .keyboardE: self = .e
        case .keyboardF: self = .f
        case .keyboardG: self = .g
        case .keyboardH: self = .h
        case .keyboardI: self = .i
        case .keyboardJ: self = .j
        case .keyboardK: self = .k
        case .keyboardL: self = .l
        case .keyboardM: self = .m
        case .keyboardN: self = .n
        case .keyboardO: self = .o
        case .keyboardP: self = .p
        case .keyboardQ: self = .q
        case .keyboardR: self = .r
        case .keyboardS: self = .s
        case .keyboardT: self = .t
        case .keyboardU: self = .u
        case .keyboardV: self = .v
        case .keyboardW: self = .w
        case .keyboardX: self = .x
        case .keyboardY: self = .y
        case .keyboardZ: self = .z

        // Numbers
        case .keyboard0: self = .digit0
        case .keyboard1: self = .digit1
        case .keyboard2: self = .digit2
        case .keyboard3: self = .digit3
        case .keyboard4: self = .digit4
        case .keyboard5: self = .digit5
        case .keyboard6: self = .digit6
        case .keyboard7: self = .digit7
        case .keyboard8: self = .digit8
        case .keyboard9: self = .digit9

        // Functional keys
        case .keyboardReturnOrEnter: self = .enter
        case .keyboardEscape: self = .escape
        case .keyboardDeleteOrBackspace: self = .backspace
        case .keyboardTab: self = .tab
        case .keyboardSpacebar: self = .space
        case .keyboardHyphen: self = .minus
        case .keyboardEqualSign: self = .equal
        case .keyboardOpenBracket: self = .bracketLeft
        case .keyboardCloseBracket: self = .bracketRight
        case .keyboardBackslash: self = .backslash
        case .keyboardSemicolon: self = .semicolon
        case .keyboardQuote: self = .quote
        case .keyboardGraveAccentAndTilde: self = .backquote
        case .keyboardComma: self = .comma
        case .keyboardPeriod: self = .period
        case .keyboardSlash: self = .slash

        // Arrow keys
        case .keyboardUpArrow: self = .arrowUp
        case .keyboardDownArrow: self = .arrowDown
        case .keyboardLeftArrow: self = .arrowLeft
        case .keyboardRightArrow: self = .arrowRight

        // Navigation
        case .keyboardHome: self = .home
        case .keyboardEnd: self = .end
        case .keyboardPageUp: self = .pageUp
        case .keyboardPageDown: self = .pageDown
        case .keyboardDeleteForward: self = .delete
        case .keyboardInsert: self = .insert

        // Modifiers
        case .keyboardCapsLock: self = .capsLock
        case .keyboardLeftShift: self = .shiftLeft
        case .keyboardRightShift: self = .shiftRight
        case .keyboardLeftControl: self = .controlLeft
        case .keyboardRightControl: self = .controlRight
        case .keyboardLeftAlt: self = .altLeft
        case .keyboardRightAlt: self = .altRight
        case .keyboardLeftGUI: self = .metaLeft
        case .keyboardRightGUI: self = .metaRight

        // Function keys
        case .keyboardF1: self = .f1
        case .keyboardF2: self = .f2
        case .keyboardF3: self = .f3
        case .keyboardF4: self = .f4
        case .keyboardF5: self = .f5
        case .keyboardF6: self = .f6
        case .keyboardF7: self = .f7
        case .keyboardF8: self = .f8
        case .keyboardF9: self = .f9
        case .keyboardF10: self = .f10
        case .keyboardF11: self = .f11
        case .keyboardF12: self = .f12

        // Numpad
        case .keypad0: self = .numpad0
        case .keypad1: self = .numpad1
        case .keypad2: self = .numpad2
        case .keypad3: self = .numpad3
        case .keypad4: self = .numpad4
        case .keypad5: self = .numpad5
        case .keypad6: self = .numpad6
        case .keypad7: self = .numpad7
        case .keypad8: self = .numpad8
        case .keypad9: self = .numpad9
        case .keypadPlus: self = .numpadAdd
        case .keypadHyphen: self = .numpadSubtract
        case .keypadAsterisk: self = .numpadMultiply
        case .keypadSlash: self = .numpadDivide
        case .keypadEnter: self = .numpadEnter
        case .keypadPeriod: self = .numpadDecimal
        case .keypadEqualSign: self = .numpadEqual

        default: return nil
        }
    }
    #endif
}
