import Testing
@testable import PankiCore

@Suite struct InlineMathTests {
    func math(_ text: String) -> [InlineContent.Math] { InlineContent(text).math }

    @Test func findsDollarAndParenMath() {
        let content = InlineContent(#"Euler: $e^{i\pi} + 1 = 0$ and \(a^2\)"#)
        #expect(content.math == [
            .init(latex: #"e^{i\pi} + 1 = 0"#, display: false),
            .init(latex: "a^2", display: false),
        ])
        #expect(content.markdown == "Euler: \(InlineContent.placeholder(0)) and \(InlineContent.placeholder(1))")
        #expect(InlineContent.mathIndex(of: InlineContent.placeholder(1)) == 1)
        #expect(InlineContent.mathIndex(of: "x") == nil)
    }

    @Test func findsDisplayMathInline() {
        #expect(math(#"so $$\int_0^1 x\,dx$$ and \[ y \]"#) == [
            .init(latex: #"\int_0^1 x\,dx"#, display: true),
            .init(latex: "y", display: true),
        ])
    }

    @Test func moneyIsNotMath() {
        #expect(math("It costs $5 and $10 today").isEmpty)
        #expect(math(#"Escaped \$x$ here"#).isEmpty)
        #expect(math("a $ b $ c").isEmpty)
        #expect(math("only one $ sign").isEmpty)
    }

    @Test func codeHidesDollars() {
        #expect(math("`$x$` and ``a ` $y$``").isEmpty)
        #expect(math("`code` then $z$") == [.init(latex: "z", display: false)])
    }

    @Test func emphasisCanWrapMath() {
        let content = InlineContent("**$x$**")
        #expect(content.markdown == "**\(InlineContent.placeholder(0))**")
    }
}

@Suite struct MarkdownTests {
    func text(_ string: String) -> InlineContent { InlineContent(string) }

    @Test func parsesHeadingsParagraphsAndRules() {
        let blocks = Markdown.parse("# Title\nFirst line\nsecond line\n\n***\n#hashtag")
        #expect(blocks == [
            .heading(level: 1, text("Title")),
            .paragraph(text("First line\nsecond line")),
            .rule,
            .paragraph(text("#hashtag")),
        ])
    }

    @Test func parsesCodeFences() {
        let blocks = Markdown.parse("```swift\nlet x = 1\n\n# not a heading\n```\nafter")
        #expect(blocks == [
            .code(language: "swift", "let x = 1\n\n# not a heading"),
            .paragraph(text("after")),
        ])
    }

    @Test func parsesDisplayMathBlocks() {
        let blocks = Markdown.parse("Before\n$$\n\\frac{a}{b}\n= c\n$$\n$$x^2$$\n\\[\ny\n\\]")
        #expect(blocks == [
            .paragraph(text("Before")),
            .math("\\frac{a}{b}\n= c"),
            .math("x^2"),
            .math("y"),
        ])
    }

    @Test func displayMathFollowedByTextStaysInline() {
        let blocks = Markdown.parse("$$x$$ is display math")
        guard case .paragraph(let content) = blocks.first else {
            Issue.record("expected a paragraph")
            return
        }
        #expect(content.math == [.init(latex: "x", display: true)])
    }

    @Test func parsesNestedLists() {
        let blocks = Markdown.parse("- one\n- two\n  - nested\n  continued\n- three\n\n1. first\n2. second")
        #expect(blocks == [
            .list(ordered: false, start: 1, items: [
                [.paragraph(text("one"))],
                [.paragraph(text("two")), .list(ordered: false, start: 1, items: [
                    [.paragraph(text("nested\ncontinued"))],
                ])],
                [.paragraph(text("three"))],
            ]),
            .list(ordered: true, start: 1, items: [
                [.paragraph(text("first"))],
                [.paragraph(text("second"))],
            ]),
        ])
    }

    @Test func orderedListKeepsItsStartAndLooseItems() {
        let blocks = Markdown.parse("3) three\n\n4) four")
        #expect(blocks == [
            .list(ordered: true, start: 3, items: [[.paragraph(text("three"))], [.paragraph(text("four"))]])
        ])
    }

    @Test func emphasisAndDashesAreNotLists() {
        #expect(Markdown.parse("*emphasis* here") == [.paragraph(text("*emphasis* here"))])
        #expect(Markdown.parse("-5 degrees") == [.paragraph(text("-5 degrees"))])
        #expect(Markdown.parse("2027. A year") != [.paragraph(text("2027. A year"))])
    }

    @Test func parsesQuotesAndImages() {
        let blocks = Markdown.parse("> quoted\n> - item\n\n![a cat](cat.png)")
        #expect(blocks == [
            .quote([.paragraph(text("quoted")), .list(ordered: false, start: 1, items: [[.paragraph(text("item"))]])]),
            .image(alt: "a cat", source: "cat.png"),
        ])
    }

    @Test func parsesTablesWithMathAndEscapedPipes() {
        let blocks = Markdown.parse("| Name | Value |\n|---|:-:|\n| abs | $|x|$ |\n| pipe | a \\| b |\n| short |")
        #expect(blocks == [
            .table(header: [text("Name"), text("Value")], rows: [
                [text("abs"), text("$|x|$")],
                [text("pipe"), text("a | b")],
                [text("short"), text("")],
            ])
        ])
    }

    @Test func pipesWithoutADividerAreJustText() {
        #expect(Markdown.parse("a | b") == [.paragraph(text("a | b"))])
    }

    @Test func pathologicalInputTerminates() {
        let nested = String(repeating: "> ", count: 200) + "deep"
        #expect(!Markdown.parse(nested).isEmpty)
        #expect(Markdown.parse("$$\nnever closed") == [.paragraph(text("$$\nnever closed"))])
        #expect(Markdown.parse("```\nnever closed") == [.code(language: nil, "never closed")])
    }
}

@Suite struct ClozeMathTests {
    @Test func latexBracesAreNotClozes() {
        #expect(NoteParser.faces(#"$e^{{x}}$ and $\frac{{a}}{b}$"#).isEmpty)
        let faces = NoteParser.faces("What is $e^{{x}}$?\n---\nAn exponential")
        #expect(faces.count == 1)
        #expect(faces[0].isCloze == false)
        #expect(faces[0].front == "What is $e^{{x}}$?")
    }

    @Test func clozeCanContainLatexWithBraces() {
        let faces = NoteParser.faces(#"The golden ratio is {{$\frac{1+\sqrt{5}}{2}$}}"#)
        #expect(faces.count == 1)
        #expect(faces[0].front == "The golden ratio is **[...]**")
        #expect(faces[0].back == #"The golden ratio is **$\frac{1+\sqrt{5}}{2}$**"#)
    }

    @Test func numberedClozeInsideMathIsBoxed() {
        let faces = NoteParser.faces(#"$$\int x\,dx = {{c1::\frac{x^2}{2}}} + {{c2::C::constant}}$$"#)
        #expect(faces.map(\.ordinal) == [1, 2])
        #expect(faces[0].front == #"$$\int x\,dx = \boxed{\ldots} + C$$"#)
        #expect(faces[0].back == #"$$\int x\,dx = \boxed{\frac{x^2}{2}} + C$$"#)
        #expect(faces[1].front == #"$$\int x\,dx = \frac{x^2}{2} + \boxed{\text{constant}}$$"#)
    }

    @Test func clozeInCodeHasNoMarkdownMarkers() {
        let faces = NoteParser.faces("`let x = {{c1::42}}` and `{{untouched}}`")
        #expect(faces.count == 1)
        #expect(faces[0].front == "`let x = [...]` and `{{untouched}}`")
        #expect(faces[0].back == "`let x = 42` and `{{untouched}}`")
    }

    /// As in Anki, the first `::` starts the hint; braces keep a `::` as part of the text.
    @Test func hintSeparatorIgnoresBracedColons() {
        let faces = NoteParser.faces("{{c1::Paris::city}} and {{c2::{a::b}::hint}}")
        #expect(faces[0].front == "**[city]** and {a::b}")
        #expect(faces[1].front == "Paris and **[hint]**")
        #expect(faces[1].back == "Paris and **{a::b}**")
    }

    @Test func unnumberedClozesAvoidHandNumberedOnes() {
        let faces = NoteParser.faces("{{a}} {{c1::b}} {{c}} {{c3::d}} {{e}}")
        #expect(faces.map(\.ordinal) == [1, 2, 3, 4, 5])
        #expect(faces[0].front == "a **[...]** c d e")
        #expect(faces[1].front == "**[...]** b c d e")
        #expect(faces[3].front == "a b **[...]** d e")
    }

    @Test func unclosedClozeIsIgnored() {
        #expect(NoteParser.faces("{{never closed").isEmpty)
        #expect(NoteParser.faces("{{}} empty").isEmpty)
    }
}
