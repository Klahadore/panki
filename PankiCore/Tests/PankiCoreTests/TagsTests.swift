import Foundation
import Testing
@testable import PankiCore

@Suite struct TagsTests {
    @Test func tagsAreTheLastLineOfANote() {
        let text = "Front\n---\nBack\n\n#biology/immunology #exam\n"
        #expect(NoteParser.tags(text) == ["biology/immunology", "exam"])
        let fields = NoteParser.fields(text)
        #expect(fields.front == "Front")
        #expect(fields.back == "Back")
        #expect(fields.tags == ["biology/immunology", "exam"])
        // The card itself doesn't show them.
        #expect(NoteParser.faces(text) == [CardFace(ordinal: 0, front: "Front", back: "Back", isCloze: false)])
        #expect(NoteParser.summary(text).subtitle == "Back")
    }

    @Test func notesGoBackTogetherWithTheirTags() {
        let text = NoteParser.compose(front: "Q", back: "A", tags: ["#Biology:Immunology", "exam", "EXAM", " "])
        #expect(text == "Q\n---\nA\n\n#Biology/Immunology #exam")
        #expect(NoteParser.compose(front: "The {{sun}}", back: "", tags: ["space"]) == "The {{sun}}\n\n#space")
        #expect(NoteParser.faces("The {{sun}}\n\n#space").first?.back == "The **sun**")
        #expect(NoteParser.compose(front: "Q", back: "A", tags: []) == "Q\n---\nA")

        let header = "---\naliases: [x]\n---\n"
        let fields = NoteParser.fields(header + "Q\n---\nA\n#one")
        #expect(fields.header == header)
        #expect(fields.tags == ["one"])
        #expect(NoteParser.compose(header: fields.header, front: fields.front, back: fields.back, tags: fields.tags)
            == header + "Q\n---\nA\n\n#one")
    }

    @Test func onlyALineOfNothingButTagsCounts() {
        #expect(NoteParser.tags("Q\n---\nA") == [])
        #expect(NoteParser.tags("Q\n---\n# Heading") == [])
        #expect(NoteParser.tags("Q\n---\nsee #biology for more") == [])
        #expect(NoteParser.tags("Q\n---\n#fff; #000;") == [])
        #expect(NoteParser.tags("Q\n---\n#1") == [])
        #expect(NoteParser.tags("#first\nQ\n---\nA") == [])
        #expect(NoteParser.fields("Q\n---\ncolour is #fff;").back == "colour is #fff;")
        // A note that is only tags has no card.
        #expect(NoteParser.faces("Q\n---\n#tag").isEmpty)
    }

    @Test func typedTagsAreCleanedUp() {
        #expect(Tags.normalize("#biology") == "biology")
        #expect(Tags.normalize(" biology:immunology ") == "biology/immunology")
        #expect(Tags.normalize("biology::immunology") == "biology/immunology")
        #expect(Tags.normalize("/biology//b cells!/") == "biology/bcells")
        #expect(Tags.normalize("año-1_x") == "año-1_x")
        #expect(Tags.normalize("2024") == nil)
        #expect(Tags.normalize("y2024") == "y2024")
        #expect(Tags.normalize("  ") == nil)
        #expect(Tags.normalize("#") == nil)
    }

    @Test func nestedTagsImplyTheirParents() {
        #expect(Tags.withAncestors(["biology/immunology/b-cells", "exam"])
            == ["biology", "biology/immunology", "biology/immunology/b-cells", "exam"])
    }

    @Test func completionsMatchAnyLevelBestFirst() {
        let known = ["biology", "biology/immunology", "biology/immunology/b-cells", "chemistry", "imaging", "exam/bio"]
        #expect(Tags.completions(for: "imm", known: known) == ["biology/immunology", "biology/immunology/b-cells"])
        #expect(Tags.completions(for: "bio", known: known)
            == ["biology", "biology/immunology", "biology/immunology/b-cells", "exam/bio"])
        #expect(Tags.completions(for: "#IM", known: known) == ["imaging", "biology/immunology", "biology/immunology/b-cells"])
        #expect(Tags.completions(for: "immunology:b", known: known) == ["biology/immunology/b-cells"])
        #expect(Tags.completions(for: "bio", known: known, excluding: ["Biology"]).first == "biology/immunology")
        #expect(Tags.completions(for: "", known: known).isEmpty)
        #expect(Tags.completions(for: "zzz", known: known).isEmpty)
    }

    @Test func aLastLevelStandsForItsWholeTag() {
        let known = ["biology", "biology/immunology", "physics/waves", "music/waves"]
        #expect(Tags.resolve("immunology", known: known) == "biology/immunology")
        #expect(Tags.resolve("#Immunology", known: known) == "biology/immunology")
        #expect(Tags.resolve("BIOLOGY", known: known) == "biology")
        // Two tags end in "waves", so it isn't clear which is meant.
        #expect(Tags.resolve("waves", known: known) == "waves")
        #expect(Tags.resolve("new:tag", known: known) == "new/tag")
        #expect(Tags.resolve("!!", known: known) == nil)
    }
}

@Suite struct ObsidianTagsTests {
    @Test func tagsAreFoundInTextAndFrontMatter() {
        let note = """
        ---
        title: Reading
        tags: [philosophy, "ethics/virtue"]
        ---
        # A heading is not a tag
        Thoughts on #stoicism and (#history/rome), but not C#sharp or a#b.
        Colour `#fff` and issue #42 are not tags; #y2024 is.
        ```
        #include <stdio.h>
        ```
        See https://example.com/page#section and ## also nothing.
        #journal
        """
        #expect(ObsidianTags.tags(in: note)
            == ["philosophy", "ethics/virtue", "stoicism", "history/rome", "y2024", "journal"])
    }

    @Test func frontMatterListsAreRead() {
        #expect(ObsidianTags.tags(in: "---\ntags:\n  - one\n  - '#two/three'\nother: x\n---\nbody") == ["one", "two/three"])
        #expect(ObsidianTags.tags(in: "---\ntag: solo\n---\n") == ["solo"])
        #expect(ObsidianTags.tags(in: "---\ntags: a, b c\n---\n") == ["a", "b", "c"])
        #expect(ObsidianTags.tags(in: "no tags here").isEmpty)
    }

    @Test func aWholeVaultIsScanned() throws {
        let folder = try ScratchFolder()
        try folder.write("About #Philosophy today", to: "Daily/2026-12-29.md")
        try folder.write("---\ntags: [reading]\n---\n#philosophy/ethics", to: "Notes/ethics.md")
        try folder.write("#hidden", to: ".obsidian/workspace.md")
        try folder.write("#nottext", to: "image.png")
        #expect(ObsidianTags.scan(folder.url) == ["Philosophy", "philosophy/ethics", "reading"])
    }

    @Test func theMatchedPartOfASuggestionIsFound() {
        func matched(_ typed: String, _ tag: String) -> String? {
            Tags.matchRange(of: typed, in: tag).map { String(tag[$0]) }
        }
        #expect(matched("phil", "Philosophy") == "Phil")
        #expect(matched("imm", "biology/immunology") == "imm")
        #expect(matched("immunology:b", "biology/immunology/b-cells") == "immunology/b")
        #expect(matched("zzz", "biology") == nil)
    }
}

@Suite struct VaultTagsTests {
    @Test func theVaultKnowsEveryTagInUse() throws {
        let folder = try ScratchFolder()
        let vault = try folder.vault()
        let deck = try vault.decks()[0]
        let note = try vault.addNote(deckID: deck.id, text: NoteParser.compose(front: "Q", back: "A", tags: ["biology/immunology"]))
        try folder.write("Q2\n---\nA2\n\n#exam #biology\n", to: "other.md")
        try vault.sync()
        #expect(try vault.tags() == ["biology", "biology/immunology", "exam"])
        #expect(try folder.read(note.path) == "Q\n---\nA\n\n#biology/immunology\n")
        #expect(try vault.notes(deckID: deck.id, search: "#exam").count == 1)

        try vault.updateNote(id: note.id, text: "Q\n---\nA")
        #expect(try vault.tags() == ["biology", "exam"])
        // A cache built from scratch finds the same tags.
        #expect(try folder.vault(cache: folder.cache.appendingPathExtension("2")).tags() == ["biology", "exam"])
    }
}
