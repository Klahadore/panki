import Testing
@testable import PankiCore

@Suite struct NoteFieldsTests {
    @Test func aNoteSplitsIntoFrontAndBackAndGoesBackTogether() {
        let fields = NoteParser.fields("Q line 1\nQ line 2\n---\nA\n---\nmore A\n")
        #expect(fields.header == "")
        #expect(fields.front == "Q line 1\nQ line 2")
        #expect(fields.back == "A\n---\nmore A")
        #expect(NoteParser.compose(front: fields.front, back: fields.back) == "Q line 1\nQ line 2\n---\nA\n---\nmore A")
    }

    @Test func aClozeNoteNeedsNoBack() {
        #expect(NoteParser.fields("The {{sun}} is a star").back == "")
        #expect(NoteParser.compose(front: " The {{sun}} is a star\n", back: "  \n") == "The {{sun}} is a star")
        #expect(NoteParser.faces(NoteParser.compose(front: "{{a}}", back: "extra")).first?.back.hasSuffix("extra") == true)
    }

    @Test func frontMatterIsKeptWhenEditing() {
        let text = "---\ntags: [spanish]\n---\nHola\n---\nHello"
        let fields = NoteParser.fields(text)
        #expect(fields.header == "---\ntags: [spanish]\n---\n")
        #expect(fields.front == "Hola")
        #expect(fields.back == "Hello")
        #expect(NoteParser.compose(header: fields.header, front: fields.front, back: "Hi") == "---\ntags: [spanish]\n---\nHola\n---\nHi")
    }

    @Test func aRuleTypedInTheFrontDoesNotEndIt() {
        let text = NoteParser.compose(front: "above\n---\nbelow\n```\n---\n```", back: "answer")
        let fields = NoteParser.fields(text)
        #expect(fields.front == "above\n***\nbelow\n```\n---\n```")
        #expect(fields.back == "answer")
    }

    @Test func halfFilledNotesAreNotCards() {
        #expect(NoteParser.faces(NoteParser.compose(front: "only a front", back: "")).isEmpty)
        #expect(NoteParser.faces(NoteParser.compose(front: "", back: "only a back")).isEmpty)
        #expect(NoteParser.faces(NoteParser.compose(front: "Q", back: "A")).count == 1)
    }
}

@Suite struct NoteParserTests {
    @Test func basicCardSplitsOnSeparator() {
        let faces = NoteParser.faces("What is 2 + 2?\n---\n**4**")
        #expect(faces == [CardFace(ordinal: 0, front: "What is 2 + 2?", back: "**4**", isCloze: false)])
    }

    @Test func incompleteTextMakesNoCards() {
        #expect(NoteParser.faces("").isEmpty)
        #expect(NoteParser.faces("Just a question").isEmpty)
        #expect(NoteParser.faces("Question\n---\n").isEmpty)
        #expect(NoteParser.faces("---\nAnswer").isEmpty)
    }

    @Test func onlyTheFirstSeparatorSplits() {
        let faces = NoteParser.faces("Q\n---\nA\n\n---\n\nmore")
        #expect(faces.first?.back == "A\n\n---\n\nmore")
    }

    @Test func separatorInsideCodeFenceIsIgnored() {
        let faces = NoteParser.faces("```\n---\n```\n---\nanswer")
        #expect(faces.first?.front == "```\n---\n```")
        #expect(faces.first?.back == "answer")
    }

    @Test func eachClozeBecomesACard() {
        let faces = NoteParser.faces("The {{mitochondria}} is the {{powerhouse}} of the cell")
        #expect(faces.count == 2)
        #expect(faces[0].ordinal == 1)
        #expect(faces[0].front == "The **[...]** is the powerhouse of the cell")
        #expect(faces[0].back == "The **mitochondria** is the powerhouse of the cell")
        #expect(faces[1].front == "The mitochondria is the **[...]** of the cell")
        #expect(faces.allSatisfy { $0.isCloze })
    }

    @Test func numberedClozesGroupAndHintsShow() {
        let faces = NoteParser.faces("{{c1::Paris}} is in {{c2::France::country}}, on the {{c1::Seine}}")
        #expect(faces.map(\.ordinal) == [1, 2])
        #expect(faces[0].front == "**[...]** is in France, on the **[...]**")
        #expect(faces[1].front == "Paris is in **[country]**, on the Seine")
    }

    @Test func clozeKeepsExtraBelowTheSeparator() {
        let faces = NoteParser.faces("Water boils at {{100}} °C\n---\nAt sea level")
        #expect(faces.count == 1)
        #expect(faces[0].back == "Water boils at **100** °C\n\nAt sea level")
    }

    @Test func summaryUsesFirstMeaningfulLines() {
        let summary = NoteParser.summary("# Capital of {{France}}?\n\nmore\n---\n\nParis\nextra")
        #expect(summary.title == "Capital of France?")
        #expect(summary.subtitle == "Paris")
    }
}
