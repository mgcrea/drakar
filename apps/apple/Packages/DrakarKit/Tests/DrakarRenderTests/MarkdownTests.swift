import DrakarRender
import Foundation
import Testing

@Suite("Splitting Markdown into blocks")
struct MarkdownTests {

  @Test func readsHeadingsAndParagraphs() {
    #expect(
      MarkdownBlock.parse("# The Last Command\n\nAdmiral Voss stood\non the deck.") == [
        .heading(level: 1, text: "The Last Command"),
        .paragraph("Admiral Voss stood\non the deck."),
      ])
    // No space after the hashes: not a heading (a `#hashtag`, a C preprocessor line).
    #expect(MarkdownBlock.parse("#include <x>") == [.paragraph("#include <x>")])
  }

  /// The answer Haiku wrote during the thinking spike, as it arrived.
  @Test func readsTheCapturedAnswer() {
    let text = """
      **Calculation:**
      17 × 23 = **391**

      **Two facts about 391:**
      - **Semiprime:** It's the product of two primes
      - **Odd number:** 391 is odd
      """
    #expect(
      MarkdownBlock.parse(text) == [
        .paragraph("**Calculation:**\n17 × 23 = **391**"),
        .paragraph("**Two facts about 391:**"),
        .listItem(marker: nil, indent: 0, text: "**Semiprime:** It's the product of two primes"),
        .listItem(marker: nil, indent: 0, text: "**Odd number:** 391 is odd"),
      ])
  }

  @Test func readsOrderedAndNestedItems() {
    #expect(
      MarkdownBlock.parse("1. First\n  - nested\n10) Tenth") == [
        .listItem(marker: "1.", indent: 0, text: "First"),
        .listItem(marker: nil, indent: 1, text: "nested"),
        .listItem(marker: "10.", indent: 0, text: "Tenth"),
      ])
  }

  @Test func keepsCodeVerbatim() {
    let text = "Run:\n```swift\nlet x = 1\n\n# not a heading\n```\nDone."
    #expect(
      MarkdownBlock.parse(text) == [
        .paragraph("Run:"),
        .code(language: "swift", text: "let x = 1\n\n# not a heading"),
        .paragraph("Done."),
      ])
  }

  /// A fence's lines are appended in place: a long block keeps every line, in order.
  @Test func keepsEveryLineOfALongFence() {
    let lines = (0..<2000).map { "line \($0)" }
    let text = "```sh\n" + lines.joined(separator: "\n") + "\n```\nafter"
    #expect(
      MarkdownBlock.parse(text) == [
        .code(language: "sh", text: lines.joined(separator: "\n")), .paragraph("after"),
      ])
  }

  /// Streaming cuts a message anywhere; an open fence is code in progress.
  @Test func showsAnUnclosedFenceAsCode() {
    #expect(
      MarkdownBlock.parse("```\nmake test\nmake bu") == [
        .code(language: nil, text: "make test\nmake bu")
      ])
  }

  @Test func readsQuotesTablesAndRules() {
    let text = "> one\n> two\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n---\nafter"
    #expect(
      MarkdownBlock.parse(text) == [
        .quote("one\ntwo"),
        .table(header: ["a", "b"], alignments: [.leading, .leading], rows: [["1", "2"]]),
        .rule,
        .paragraph("after"),
      ])
  }

  @Test func readsTableAlignmentAndInlineMarkdown() {
    let text = #"""
      Provider | What Drakar uses | Count
      :--- | :---: | ---:
      **Codex** | `a\|b` and [source](/tmp/file.swift:42) | 1
      | Grok |
      """#
    #expect(
      MarkdownBlock.parse(text) == [
        .table(
          header: ["Provider", "What Drakar uses", "Count"],
          alignments: [.leading, .center, .trailing],
          rows: [
            ["**Codex**", "`a|b` and [source](/tmp/file.swift:42)", "1"],
            ["Grok", "", ""],
          ])
      ])
  }

  @Test func waitsForAValidTableSeparator() {
    let partial = "| Provider | Source |\n|---|"
    #expect(MarkdownBlock.parse(partial) == [.paragraph(partial)])
    #expect(
      MarkdownBlock.parse(partial + "---|") == [
        .table(header: ["Provider", "Source"], alignments: [.leading, .leading], rows: [])
      ])
  }

  /// `- item` is a list, `---` is a rule, `-x` is text: the three a dash can start.
  @Test func tellsDashesApart() {
    #expect(MarkdownBlock.parse("- item") == [.listItem(marker: nil, indent: 0, text: "item")])
    #expect(MarkdownBlock.parse("- - -") == [.rule])
    #expect(MarkdownBlock.parse("-x") == [.paragraph("-x")])
  }

  /// Codex closes a computer-use task with a commentary message holding only this marker.
  @Test func readsCodexDirectives() {
    #expect(
      MarkdownBlock.parse(
        "::browser-complete{title=\"Encountered missing UI permissions\"}\n\nWhich one?") == [
          .directive(
            name: "browser-complete", attributes: ["title": "Encountered missing UI permissions"]),
          .paragraph("Which one?"),
        ])
    #expect(
      MarkdownBlock.parse(#"::git-stage{cwd="/tmp/a b" all quoted='it\'s'}"#) == [
        .directive(name: "git-stage", attributes: ["cwd": "/tmp/a b", "all": "", "quoted": "it's"])
      ])
    // Not a directive: no braces, text after them, an unclosed quote, a C++ scope.
    for text in ["::browser-complete", "::a{b} c", #"::a{title="x}"#, "::std::move(x)"] {
      #expect(MarkdownBlock.parse(text) == [.paragraph(text)])
    }
  }
}

@Suite("Images and front matter")
struct MarkdownImageTests {
  @Test func readsAnImageAloneOnItsLine() {
    #expect(
      MarkdownBlock.parse("Intro\n\n![The window](docs/shot.png)\n\nAfter") == [
        .paragraph("Intro"), .image(alt: "The window", source: "docs/shot.png"),
        .paragraph("After"),
      ])
    #expect(
      MarkdownBlock.parse("![a](x.png \"A title\")") == [.image(alt: "a", source: "x.png")])
    #expect(
      MarkdownBlock.parse("![](<my shot.png>)") == [.image(alt: "", source: "my shot.png")])
    #expect(
      MarkdownBlock.parse("![logo](https://example.com/logo.svg)") == [
        .image(alt: "logo", source: "https://example.com/logo.svg")
      ])
  }

  @Test func leavesInlineImagesInTheirParagraph() {
    #expect(MarkdownBlock.parse("See ![a](x.png) here") == [.paragraph("See ![a](x.png) here")])
    #expect(MarkdownBlock.parse("![a](x.png)![b](y.png)") == [.paragraph("![a](x.png)![b](y.png)")])
    #expect(MarkdownBlock.parse("![a](x.png) and ![b](y.png)").count == 1)
    #expect(
      MarkdownBlock.parse("![a](x.png) (caption)") == [.paragraph("![a](x.png) (caption)")])
    #expect(MarkdownBlock.parse("![a](x.png (a title))") == [.image(alt: "a", source: "x.png")])
  }

  @Test func groupsAnImageAsItsOwnSection() {
    let sections = MarkdownSection.group(MarkdownBlock.parse("Text\n\n![a](x.png)\n\nMore"))
    #expect(sections.count == 3)
    #expect(sections[1] == .image(alt: "a", source: "x.png"))
  }

  @Test func fencesFrontMatter() {
    let text = "---\ntitle: Drakar\ntags: [a, b]\n---\n# Heading"
    #expect(
      MarkdownDocument.renderable(text) == "```yaml\ntitle: Drakar\ntags: [a, b]\n```\n# Heading")
    #expect(
      MarkdownBlock.parse(MarkdownDocument.renderable(text)) == [
        .code(language: "yaml", text: "title: Drakar\ntags: [a, b]"),
        .heading(level: 1, text: "Heading"),
      ])
    // A rule further down, or a first rule never closed, is no front matter.
    #expect(MarkdownDocument.renderable("# A\n---\nb") == "# A\n---\nb")
    #expect(MarkdownDocument.renderable("---\nno close") == "---\nno close")
  }

  @Test func knowsMarkdownFiles() {
    #expect(MarkdownDocument.isMarkdown(URL(filePath: "/a/README.md")))
    #expect(MarkdownDocument.isMarkdown(URL(filePath: "/a/notes.MARKDOWN")))
    #expect(MarkdownDocument.isMarkdown(URL(filePath: "/a/page.mdx")))
    #expect(!MarkdownDocument.isMarkdown(URL(filePath: "/a/main.swift")))
  }
}
