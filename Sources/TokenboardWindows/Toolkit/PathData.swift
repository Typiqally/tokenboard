import CWindowsUI

/// The outline that SVG path data describes, in the pieces the canvas draws. Knows what the app's own paths use: moves,
/// lines, cubic curves and arcs, absolute and relative.
struct PathData {
    private(set) var segments: [tbw_segment] = []

    init(_ data: String) {
        var reader = Reader(data)
        var command: Character = "M"
        var x = 0.0, y = 0.0, start = (x: 0.0, y: 0.0)
        var control: (x: Double, y: Double)?
        while let next = reader.command(after: command) {
            command = next
            let isRelative = command.isLowercase, baseX = isRelative ? x : 0, baseY = isRelative ? y : 0
            var newControl: (x: Double, y: Double)?
            switch command.lowercased() {
            case "m":
                guard let to = reader.numbers(2) else { return }
                (x, y) = (baseX + to[0], baseY + to[1])
                start = (x, y)
                add(tbw_segment_move, x, y)
                // More pairs after a move are lines.
                command = isRelative ? "l" : "L"
            case "l":
                guard let to = reader.numbers(2) else { return }
                (x, y) = (baseX + to[0], baseY + to[1])
                add(tbw_segment_line, x, y)
            case "h":
                guard let to = reader.numbers(1) else { return }
                x = baseX + to[0]
                add(tbw_segment_line, x, y)
            case "v":
                guard let to = reader.numbers(1) else { return }
                y = baseY + to[0]
                add(tbw_segment_line, x, y)
            case "c", "s":
                let isSmooth = command.lowercased() == "s"
                guard let values = reader.numbers(isSmooth ? 4 : 6) else { return }
                let first = isSmooth
                    ? (x: 2 * x - (control?.x ?? x), y: 2 * y - (control?.y ?? y))
                    : (x: baseX + values[0], y: baseY + values[1])
                let rest = Array(values.suffix(4))
                let second = (x: baseX + rest[0], y: baseY + rest[1])
                (x, y) = (baseX + rest[2], baseY + rest[3])
                newControl = second
                add(tbw_segment_cubic, first.x, first.y, second.x, second.y, x, y)
            case "a":
                guard let radii = reader.numbers(3), let isLarge = reader.flag(), let isClockwise = reader.flag(),
                      let to = reader.numbers(2) else { return }
                (x, y) = (baseX + to[0], baseY + to[1])
                add(tbw_segment_arc, radii[0], radii[1], radii[2], isLarge ? 1 : 0, isClockwise ? 1 : 0, x, y)
            case "z":
                (x, y) = start
                add(tbw_segment_close)
            default:
                return
            }
            control = newControl
        }
    }

    private mutating func add(_ kind: tbw_segment_kind, _ values: Double...) {
        segments.append(tbw_segment(kind, values))
    }

    private struct Reader {
        private var rest: Substring.UnicodeScalarView

        init(_ data: String) { rest = Substring(data).unicodeScalars }

        private mutating func skipSpace() {
            while let next = rest.first, next == " " || next == "," || next == "\n" || next == "\t" { rest.removeFirst() }
        }

        /// The next letter, or the last one again when numbers follow; `nil` at the end.
        mutating func command(after last: Character) -> Character? {
            skipSpace()
            guard let next = rest.first else { return nil }
            guard next.properties.isAlphabetic else { return last.lowercased() == "z" ? nil : last }
            rest.removeFirst()
            return Character(next)
        }

        mutating func numbers(_ count: Int) -> [Double]? {
            var numbers: [Double] = []
            while numbers.count < count {
                guard let number = number() else { return nil }
                numbers.append(number)
            }
            return numbers
        }

        /// A second point starts the next number, as in `.08-.23.5`.
        private mutating func number() -> Double? {
            skipSpace()
            var text = "", hasPoint = false
            while let next = rest.first {
                switch next {
                case "0"..."9": break
                case "-", "+": if !text.isEmpty, text.last != "e" { return Double(text) }
                case ".": if hasPoint { return Double(text) } else { hasPoint = true }
                case "e": break
                default: return Double(text)
                }
                text.unicodeScalars.append(next)
                rest.removeFirst()
            }
            return Double(text)
        }

        /// One digit, which may stand against the next number.
        mutating func flag() -> Bool? {
            skipSpace()
            guard let next = rest.first, next == "0" || next == "1" else { return nil }
            rest.removeFirst()
            return next == "1"
        }
    }
}

extension tbw_segment {
    init(_ kind: tbw_segment_kind, _ values: [Double]) {
        self.init()
        self.kind = kind
        withUnsafeMutableBytes(of: &self.values) { bytes in
            let floats = bytes.bindMemory(to: Float.self)
            for (index, value) in values.prefix(floats.count).enumerated() { floats[index] = Float(value) }
        }
    }
}
