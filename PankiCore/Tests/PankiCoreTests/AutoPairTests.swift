import Foundation
import Testing
@testable import PankiCore

@Suite struct AutoPairTests {
    /// Types each character of `keys` into `text`, where `|` marks the cursor (two mark a
    /// selection), and returns the result in the same notation. "⌫" presses Delete.
    private func type(_ keys: String, into text: String = "|") -> String {
        let parts = text.components(separatedBy: "|")
        var string = parts.joined()
        var selection = NSRange(
            location: (parts[0] as NSString).length, length: parts.count > 2 ? (parts[1] as NSString).length : 0)
        for key in keys {
            let edit: AutoPair.Edit
            if key == "⌫" {
                edit = AutoPair.deletingBackward(in: string, selection: selection)
                    ?? .init(
                        range: selection.length > 0 ? selection : NSRange(location: max(selection.location - 1, 0), length: min(selection.location, 1)),
                        replacement: "", selection: NSRange(location: selection.length > 0 ? selection.location : max(selection.location - 1, 0), length: 0))
            } else {
                edit = AutoPair.typing(String(key), in: string, selection: selection)
                    ?? .init(range: selection, replacement: String(key), selection: NSRange(location: selection.location + 1, length: 0))
            }
            string = (string as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
            selection = edit.selection
        }
        let result = NSMutableString(string: string)
        if selection.length > 0 { result.insert("|", at: NSMaxRange(selection)) }
        result.insert("|", at: selection.location)
        return result as String
    }

    @Test func openersGetTheirClosers() {
        #expect(type("{") == "{|}")
        #expect(type("(") == "(|)")
        #expect(type("[") == "[|]")
        #expect(type("\"") == "\"|\"")
    }

    @Test func aClozeCanBeTypedStraightThrough() {
        #expect(type("{{") == "{{|}}")
        #expect(type("{{cell}}") == "{{cell}}|")
        #expect(type("The {{c1::cell}} wall") == "The {{c1::cell}} wall|")
        #expect(type("f(x) = \"y\"") == "f(x) = \"y\"|")
    }

    @Test func closersAreOnlySteppedOverWhenTheyAreThere() {
        #expect(type("}") == "}|")
        #expect(type(")", into: "(a|") == "(a)|")
        #expect(type("}", into: "{a|)") == "{a}|)")
    }

    @Test func aSelectionIsWrapped() {
        #expect(type("{", into: "the |cell| wall") == "the {|cell|} wall")
        #expect(type("{{", into: "the |cell| wall") == "the {{|cell|}} wall")
        #expect(type("\"", into: "|hi|") == "\"|hi|\"")
    }

    @Test func nothingIsAddedInFrontOfAWord() {
        #expect(type("(", into: "|word") == "(|word")
        #expect(type("\"", into: "|word") == "\"|word")
        #expect(type("(", into: "| word") == "(|) word")
    }

    @Test func apostrophesAreLeftAlone() {
        #expect(type("don't") == "don't|")
        #expect(type("'a'") == "'a'|")
        #expect(type("5\" tall") == "5\" tall|")
    }

    @Test func deletingAnOpenerTakesItsEmptyCloser() {
        #expect(type("{{⌫") == "{|}")
        #expect(type("{{⌫⌫") == "|")
        #expect(type("(a⌫⌫") == "|")
        #expect(type("⌫", into: "{a|}") == "{|}")
        #expect(type("⌫", into: "a|b") == "|b")
    }

    @Test func dollarSignsCloseAroundMath() {
        #expect(type("$") == "$|$")
        #expect(type("$x^2$") == "$x^2$|")
        #expect(type("$$") == "$$|$$")
        #expect(type("$$E = mc^2$$") == "$$E = mc^2$$|")
        #expect(type("$\\frac{a}{b}$ done") == "$\\frac{a}{b}$ done|")
        #expect(type("$", into: "|x^2|") == "$|x^2|$")
        #expect(type("$", into: "|word") == "$|word")
        #expect(type("$⌫") == "|")
        #expect(type("$$⌫") == "$|$")
        #expect(type("$$⌫⌫") == "|")
        #expect(type("$", into: "a $x| b") == "a $x$| b")
        #expect(type("$a$ and $$b$$ and $c$") == "$a$ and $$b$$ and $c$|")
        #expect(type("$", into: "costs \\$5 and |") == "costs \\$5 and $|$")
    }

    @Test func emojiAndAccentsDoNotConfuseIt() {
        #expect(type("(", into: "👍|") == "👍(|)")
        #expect(type(")", into: "(é|)") == "(é)|")
        #expect(type("{", into: "|👍|") == "{|👍|}")
    }
}
