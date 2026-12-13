import Foundation

nonisolated enum TerminalSnippetSendMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case insert
    case insertAndEnter

    var id: String { rawValue }
}

nonisolated enum TerminalAccessoryCustomActionKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case command
    case shortcut

    var id: String { rawValue }
}

nonisolated struct TerminalAccessoryShortcutModifiers: Codable, Equatable, Hashable, Sendable {
    var control: Bool = false
    var alternate: Bool = false
    var command: Bool = false
    var shift: Bool = false

    private enum CodingKeys: String, CodingKey {
        case control
        case alternate
        case command
        case shift
    }

    static let none = TerminalAccessoryShortcutModifiers()

    init(
        control: Bool = false,
        alternate: Bool = false,
        command: Bool = false,
        shift: Bool = false
    ) {
        self.control = control
        self.alternate = alternate
        self.command = command
        self.shift = shift
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        control = try container.decodeIfPresent(Bool.self, forKey: .control) ?? false
        alternate = try container.decodeIfPresent(Bool.self, forKey: .alternate) ?? false
        command = try container.decodeIfPresent(Bool.self, forKey: .command) ?? false
        shift = try container.decodeIfPresent(Bool.self, forKey: .shift) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(control, forKey: .control)
        try container.encode(alternate, forKey: .alternate)
        try container.encode(command, forKey: .command)
        try container.encode(shift, forKey: .shift)
    }

}

nonisolated enum TerminalAccessoryShortcutKey: String, Codable, CaseIterable, Identifiable, Sendable {
    case a
    case b
    case c
    case d
    case e
    case f
    case g
    case h
    case i
    case j
    case k
    case l
    case m
    case n
    case o
    case p
    case q
    case r
    case s
    case t
    case u
    case v
    case w
    case x
    case y
    case z
    case digit0
    case digit1
    case digit2
    case digit3
    case digit4
    case digit5
    case digit6
    case digit7
    case digit8
    case digit9
    case backquote
    case minus
    case equal
    case bracketLeft
    case bracketRight
    case backslash
    case semicolon
    case quote
    case comma
    case period
    case slash
    case space
    case escape
    case tab
    case enter
    case backspace
    case delete
    case insert
    case home
    case end
    case pageUp
    case pageDown
    case arrowUp
    case arrowDown
    case arrowLeft
    case arrowRight
    case f1
    case f2
    case f3
    case f4
    case f5
    case f6
    case f7
    case f8
    case f9
    case f10
    case f11
    case f12

    var id: String { rawValue }

    var unshiftedText: String? {
        switch self {
        case .a: return "a"
        case .b: return "b"
        case .c: return "c"
        case .d: return "d"
        case .e: return "e"
        case .f: return "f"
        case .g: return "g"
        case .h: return "h"
        case .i: return "i"
        case .j: return "j"
        case .k: return "k"
        case .l: return "l"
        case .m: return "m"
        case .n: return "n"
        case .o: return "o"
        case .p: return "p"
        case .q: return "q"
        case .r: return "r"
        case .s: return "s"
        case .t: return "t"
        case .u: return "u"
        case .v: return "v"
        case .w: return "w"
        case .x: return "x"
        case .y: return "y"
        case .z: return "z"
        case .digit0: return "0"
        case .digit1: return "1"
        case .digit2: return "2"
        case .digit3: return "3"
        case .digit4: return "4"
        case .digit5: return "5"
        case .digit6: return "6"
        case .digit7: return "7"
        case .digit8: return "8"
        case .digit9: return "9"
        case .backquote: return "`"
        case .minus: return "-"
        case .equal: return "="
        case .bracketLeft: return "["
        case .bracketRight: return "]"
        case .backslash: return "\\"
        case .semicolon: return ";"
        case .quote: return "'"
        case .comma: return ","
        case .period: return "."
        case .slash: return "/"
        case .space: return " "
        default: return nil
        }
    }

    var shiftedText: String? {
        switch self {
        case .a: return "A"
        case .b: return "B"
        case .c: return "C"
        case .d: return "D"
        case .e: return "E"
        case .f: return "F"
        case .g: return "G"
        case .h: return "H"
        case .i: return "I"
        case .j: return "J"
        case .k: return "K"
        case .l: return "L"
        case .m: return "M"
        case .n: return "N"
        case .o: return "O"
        case .p: return "P"
        case .q: return "Q"
        case .r: return "R"
        case .s: return "S"
        case .t: return "T"
        case .u: return "U"
        case .v: return "V"
        case .w: return "W"
        case .x: return "X"
        case .y: return "Y"
        case .z: return "Z"
        case .digit0: return ")"
        case .digit1: return "!"
        case .digit2: return "@"
        case .digit3: return "#"
        case .digit4: return "$"
        case .digit5: return "%"
        case .digit6: return "^"
        case .digit7: return "&"
        case .digit8: return "*"
        case .digit9: return "("
        case .backquote: return "~"
        case .minus: return "_"
        case .equal: return "+"
        case .bracketLeft: return "{"
        case .bracketRight: return "}"
        case .backslash: return "|"
        case .semicolon: return ":"
        case .quote: return "\""
        case .comma: return "<"
        case .period: return ">"
        case .slash: return "?"
        case .space: return " "
        default: return nil
        }
    }
}
