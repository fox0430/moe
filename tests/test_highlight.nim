#[###################### GNU General Public License 3.0 ######################]#
#                                                                              #
#  Copyright (C) 2017─2026 Shuhei Nogawa                                       #
#                                                                              #
#  This program is free software: you can redistribute it and/or modify        #
#  it under the terms of the GNU General Public License as published by        #
#  the Free Software Foundation, either version 3 of the License, or           #
#  (at your option) any later version.                                         #
#                                                                              #
#  This program is distributed in the hope that it will be useful,             #
#  but WITHOUT ANY WARRANTY; without even the implied warranty of              #
#  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the               #
#  GNU General Public License for more details.                                #
#                                                                              #
#  You should have received a copy of the GNU General Public License           #
#  along with this program.  If not, see <https://www.gnu.org/licenses/>.      #
#                                                                              #
#[############################################################################]#

import
  std/[
    unittest, unicode, os, strutils, json, tables, random, importutils, algorithm,
    sequtils, options,
  ]

import pkg/celina

import ../src/moepkg/highlight {.all.}
import ../src/moepkg/syntax/[dispatch, tokenizer]
import ../src/moepkg/buffer {.all.}
import ../src/moepkg/lsp/protocol/types as lspTypes
import highlight_test_helper

suite "Highlight - Basic Initialization":
  test "initHighlight with empty buffer":
    let buffer: seq[string] = @[]
    let h = initHighlight(buffer)
    check h.colorSegments.len == 0

  test "initHighlight with single line":
    let buffer = @["hello"]
    let h = initHighlight(buffer)
    check h.colorSegments.len == 1
    check h[0].firstRow == 0
    check h[0].lastRow == 0
    check h[0].color == EditorColorPairIndex.default

  test "initHighlight with multiple lines":
    let buffer = @["line1", "line2", "line3"]
    let h = initHighlight(buffer)
    check h.colorSegments.len == 3
    check h[0].firstRow == 0
    check h[1].firstRow == 1
    check h[2].firstRow == 2

  test "initHighlight with empty line":
    let buffer = @["line1", "", "line3"]
    let h = initHighlight(buffer)
    check h.colorSegments.len == 3
    check h[1].firstRow == 1
    check h[1].lastRow == 1
    check h[1].lastColumn == -1 # Empty line

suite "Highlight - TokenizerState Capture/Restore":
  test "captureTokenizerState captures all fields":
    var token = GeneralTokenizer()
    token.initGeneralTokenizer("test")
    token.state = gtKeyword
    token.lang.jslike = JsLikeState(
      templateKinds: "sssss", braceDepthStack: @[1, 2, 3], commentDepth: 2, braces: ">"
    )

    let state = captureTokenizerState(token)
    check state.state == gtKeyword
    check state.lang.jslike.templateKinds == "sssss"
    check state.lang.jslike.braceDepthStack == @[1, 2, 3]
    check state.lang.jslike.commentDepth == 2
    check state.lang.jslike.braces == ">"

  test "restoreTokenizerState restores all fields":
    var token = GeneralTokenizer()
    token.initGeneralTokenizer("test")

    let state = TokenizerState(
      state: gtStringLit,
      lang: LangState(
        jslike:
          JsLikeState(templateKinds: "sss", braceDepthStack: @[5, 6], commentDepth: 1),
        html: HtmlState(inComment: true),
      ),
    )

    token.restoreTokenizerState(state)
    check token.state == gtStringLit
    check token.lang.jslike.templateKinds == "sss"
    check token.lang.jslike.braceDepthStack == @[5, 6]
    check token.lang.jslike.commentDepth == 1
    check token.lang.jslike.braces == ""
    check token.lang.html.inComment == true

suite "Highlight - Incremental Initialization":
  test "initHighlightIncremental with empty buffer":
    let buffer: seq[string] = @[]
    let (segments, lineStates) = initHighlightIncremental(
      buffer, 0, 0, TokenizerState(), @[], SourceLanguage.langRust
    )
    check segments.len == 0
    check lineStates.len == 0

  test "initHighlightIncremental with single line":
    let buffer = @["let x = 5;"]
    let (segments, lineStates) = initHighlightIncremental(
      buffer, 0, 0, TokenizerState(), @[], SourceLanguage.langRust
    )
    check segments.len > 0
    check lineStates.len == 1

  test "initHighlightIncremental with multiple lines":
    let buffer = @["fn main() {", "    let x = 5;", "}"]
    let (segments, lineStates) = initHighlightIncremental(
      buffer, 0, 2, TokenizerState(), @[], SourceLanguage.langRust
    )
    check segments.len > 0
    check lineStates.len == 3

  test "initHighlightIncremental partial range":
    let buffer = @["line1", "line2", "line3", "line4", "line5"]
    let (segments, lineStates) = initHighlightIncremental(
      buffer, 1, 3, TokenizerState(), @[], SourceLanguage.langRust
    )
    # Should return 3 line states (lines 1, 2, 3)
    check lineStates.len == 3
    # Segments should be for lines 1-3
    for seg in segments:
      check seg.firstRow >= 1
      check seg.lastRow <= 3

  test "initHighlightIncremental with initial state":
    let buffer = @["/* comment", "still comment */", "fn main() {}"]

    # First parse full buffer
    let (segments1, lineStates1) = initHighlightIncremental(
      buffer, 0, 2, TokenizerState(), @[], SourceLanguage.langRust
    )
    check segments1.len > 0 # Verify full parse worked

    # Parse line 2 onwards with state from line 1
    let (segments2, lineStates2) = initHighlightIncremental(
      buffer, 2, 2, lineStates1[1], @[], SourceLanguage.langRust
    )

    check segments2.len > 0
    check lineStates2.len == 1

suite "Highlight - Incremental Update":
  test "advanceParse without buffer size change":
    let buffer = @["fn main() {", "    let x = 5;", "}"]

    # Initialize
    let (segments, lineStates) = initHighlightIncremental(
      buffer, 0, 2, TokenizerState(), @[], SourceLanguage.langRust
    )
    var segs = segments
    var incrHighlight = parsedCache(lineStates)

    # Update after editing line 1 (no size change)
    reparseAndDraw(
      buffer.len,
      proc(i: int): string =
        buffer[i],
      incrHighlight,
      segs,
      1,
      @[],
      SourceLanguage.langRust,
    )

    check segs.len > 0
    check incrHighlight.lineStates.len == 3

  test "advanceParse with buffer size increase":
    var buffer = @["line1", "line2", "line3"]

    # Initialize
    let (segments, lineStates) = initHighlightIncremental(
      buffer, 0, 2, TokenizerState(), @[], SourceLanguage.langRust
    )
    var segs = segments
    var incrHighlight = parsedCache(lineStates)

    # Add a line
    buffer.add("line4")

    # Update with size change
    reparseAndDraw(
      buffer.len,
      proc(i: int): string =
        buffer[i],
      incrHighlight,
      segs,
      3,
      @[],
      SourceLanguage.langRust,
    )

    # Line states should be resized to match buffer
    check incrHighlight.lineStates.len == 4

  test "advanceParse with buffer size decrease":
    var buffer = @["line1", "line2", "line3", "line4"]

    # Initialize
    let (segments, lineStates) = initHighlightIncremental(
      buffer, 0, 3, TokenizerState(), @[], SourceLanguage.langRust
    )
    var segs = segments
    var incrHighlight = parsedCache(lineStates)

    # Remove a line
    buffer.delete(2)

    # Update with size change
    reparseAndDraw(
      buffer.len,
      proc(i: int): string =
        buffer[i],
      incrHighlight,
      segs,
      2,
      @[],
      SourceLanguage.langRust,
    )

    # Line states should be resized to match buffer
    check incrHighlight.lineStates.len == 3

  test "advanceParse re-parses all lines from change point":
    let buffer = @["line0", "line1", "line2", "line3", "line4"]

    # Initialize
    let (segments, lineStates) = initHighlightIncremental(
      buffer, 0, 4, TokenizerState(), @[], SourceLanguage.langRust
    )
    var segs = segments
    var incrHighlight = parsedCache(lineStates)

    # Edit line 2 - should re-parse from line 0 (margin of 2) to end of file
    reparseAndDraw(
      buffer.len,
      proc(i: int): string =
        buffer[i],
      incrHighlight,
      segs,
      2,
      @[],
      SourceLanguage.langRust,
    )

    check segs.len > 0
    check incrHighlight.lineStates.len == 5

suite "Highlight - Rust Language Specific":
  test "Rust keywords highlighted correctly":
    let buffer = @["fn main let mut const"]
    let h = initHighlight(buffer, @[], SourceLanguage.langRust)

    # Should have multiple segments for different keywords
    check h.colorSegments.len > 1

    # Find keyword segments
    var foundKeyword = false
    for seg in h.colorSegments:
      if seg.color == EditorColorPairIndex.keyword:
        foundKeyword = true
        break
    check foundKeyword

  test "Rust comments highlighted":
    let buffer = @["// This is a comment"]
    let h = initHighlight(buffer, @[], SourceLanguage.langRust)

    var foundComment = false
    for seg in h.colorSegments:
      if seg.color == EditorColorPairIndex.comment:
        foundComment = true
        break
    check foundComment

  test "Rust string literals highlighted":
    let buffer = @["let s = \"hello\";"]
    let h = initHighlight(buffer, @[], SourceLanguage.langRust)

    var foundString = false
    for seg in h.colorSegments:
      if seg.color == EditorColorPairIndex.stringLit:
        foundString = true
        break
    check foundString

  test "Rust numbers highlighted":
    let buffer = @["let x = 42;"]
    let h = initHighlight(buffer, @[], SourceLanguage.langRust)

    var foundNumber = false
    for seg in h.colorSegments:
      if seg.color in [
        EditorColorPairIndex.decNumber, EditorColorPairIndex.hexNumber,
        EditorColorPairIndex.binNumber, EditorColorPairIndex.octNumber,
      ]:
        foundNumber = true
        break
    check foundNumber

suite "Highlight - Markdown colors":
  proc colorAt(h: Highlight, row, column: int): EditorColorPairIndex =
    for seg in h.colorSegments:
      if seg.firstRow == row and seg.firstColumn <= column and column <= seg.lastColumn:
        return seg.color
    EditorColorPairIndex.default

  test "Markdown constructs take the Markdown keys":
    let buffer = @[
      "---", "title: t", "---", "# Head", "- item", "1. item",
      "see `code` and [a](url)", "```nim", "result = 1", "```",
    ]
    let h = initHighlight(buffer, @[], SourceLanguage.langMarkdown)
    check h.colorAt(0, 0) == EditorColorPairIndex.markdownFrontmatter
    check h.colorAt(1, 0) == EditorColorPairIndex.markdownFrontmatter
    check h.colorAt(3, 0) == EditorColorPairIndex.markdownHeading
    check h.colorAt(4, 0) == EditorColorPairIndex.markdownListMarker
    check h.colorAt(5, 0) == EditorColorPairIndex.markdownListMarker
    check h.colorAt(6, 4) == EditorColorPairIndex.markdownCode
    check h.colorAt(6, 18) == EditorColorPairIndex.markdownLinkUrl
    check h.colorAt(7, 0) == EditorColorPairIndex.markdownCode
    check h.colorAt(9, 0) == EditorColorPairIndex.markdownCode

  test "a code block body keeps its language's colors":
    let h =
      initHighlight(@["```nim", "result = 1", "```"], @[], SourceLanguage.langMarkdown)
    check h.colorAt(1, 0) == EditorColorPairIndex.specialVar
    check h.colorAt(1, 7) == EditorColorPairIndex.operator

suite "Highlight - Edge Cases":
  test "getColorPair with empty highlight":
    let buffer: seq[string] = @[]
    let h = initHighlight(buffer)
    let color = h.getColorPair(0, 0)
    check color == EditorColorPairIndex.default

  test "getColorPair out of bounds":
    let buffer = @["test"]
    let h = initHighlight(buffer)
    let color = h.getColorPair(10, 10)
    check color == EditorColorPairIndex.default

  test "getColorPair valid position":
    let buffer = @["test"]
    let h = initHighlight(buffer)
    let color = h.getColorPair(0, 0)
    check color == EditorColorPairIndex.default

  test "an empty reserved word is ignored instead of hanging":
    # `find("")` is always 0, so an empty word matched without consuming input.
    let
      buffer = @["// TODO: x"]
      words = @[
        ReservedWord(word: "", color: EditorColorPairIndex.reservedWord),
        ReservedWord(word: "TODO", color: EditorColorPairIndex.reservedWord),
      ]
      col = buffer[0].find("TODO")

    let full = initHighlight(buffer, words, SourceLanguage.langRust)
    check full.getColorPair(0, col) == EditorColorPairIndex.reservedWord

    let (segments, _) = initHighlightIncremental(
      buffer, 0, 0, TokenizerState(), words, SourceLanguage.langRust
    )
    check Highlight(colorSegments: segments).getColorPair(0, col) ==
      EditorColorPairIndex.reservedWord

  test "initHighlightIncremental with langNone returns empty":
    let buffer = @["test"]
    let (segments, lineStates) = initHighlightIncremental(
      buffer, 0, 0, TokenizerState(), @[], SourceLanguage.langNone
    )
    check segments.len == 0
    check lineStates.len == 0

  test "advanceParse with empty buffer":
    let buffer: seq[string] = @[]
    var segs: seq[ColorSegment]
    var incrHighlight = parsedCache([])

    # Should not crash
    reparseAndDraw(
      buffer.len,
      proc(i: int): string =
        buffer[i],
      incrHighlight,
      segs,
      0,
      @[],
      SourceLanguage.langRust,
    )

    check incrHighlight.lineStates.len == 0

suite "Highlight - Multi-line Constructs":
  test "Multi-line comment state preservation":
    let buffer =
      @["/* comment line 1", "comment line 2", "comment line 3 */", "fn main() {}"]

    let (segments, lineStates) = initHighlightIncremental(
      buffer, 0, 3, TokenizerState(), @[], SourceLanguage.langRust
    )

    # All lines should be parsed correctly
    check segments.len > 0
    check lineStates.len == 4

    # Lines 0-2 should be in comment
    # Line 3 should have keyword highlighting
    var foundKeywordInLine3 = false
    for seg in segments:
      if seg.firstRow == 3 and seg.color == EditorColorPairIndex.keyword:
        foundKeywordInLine3 = true
        break
    check foundKeywordInLine3

  test "String literal across token boundaries":
    let buffer = @["let s = \"hello world this is a long string\";"]
    let h = initHighlight(buffer, @[], SourceLanguage.langRust)

    # Should have string literal segment
    var foundString = false
    for seg in h.colorSegments:
      if seg.color == EditorColorPairIndex.stringLit:
        foundString = true
        break
    check foundString

suite "Highlight - Segment Operations":
  test "segmentIndex finds the segment holding a column, on its row only":
    # One-column segments with gaps between them, on two rows apart, and one
    # running over rows.
    var h = Highlight()
    for row in [0, 2]:
      for col in countup(1, 41, 2):
        h.colorSegments.add ColorSegment(
          firstRow: row, firstColumn: col, lastRow: row, lastColumn: col
        )
    h.colorSegments.add ColorSegment(
      firstRow: 3, firstColumn: 2, lastRow: 5, lastColumn: 4
    )
    let columns = toSeq(0 .. 45)
    # Forward cell by cell, backward, and jumps past the step limit.
    let orders = [
      columns,
      columns.reversed,
      @[0, 39, 3, 1, 41, 40, 2, 0],
      # Before the first segment, then on into the segments.
      @[1, 0, 1, 0, 30],
    ]
    for row in 0 .. 6:
      let colors = h.rowColors(row)
      for order in orders:
        var walk = SegmentWalk()
        for col in order:
          var expected = -1
          for i, s in h.colorSegments:
            if (s.firstRow, s.firstColumn) <= (row, col) and
                (row, col) <= (s.lastRow, s.lastColumn):
              expected = i
          check colors.segmentIndex(walk, col) == expected

  test "segmentIndex is -1 without segments":
    var walk = SegmentWalk()
    check Highlight().rowColors(0).segmentIndex(walk, 0) == -1
    check RowColors().segmentIndex(walk, 0) == -1

  test "a row without segments takes no color from the row above":
    let h = Highlight(
      colorSegments: @[
        ColorSegment(lastColumn: 3, color: EditorColorPairIndex.keyword),
        ColorSegment(
          firstRow: 2, lastRow: 2, lastColumn: 3, color: EditorColorPairIndex.keyword
        ),
      ]
    )
    check h.getColorPair(0, 0) == EditorColorPairIndex.keyword
    check h.getColorPair(1, 0) == EditorColorPairIndex.default
    check h.getColorPair(2, 0) == EditorColorPairIndex.keyword

  test "overwrite splits an overlapping segment at the boundary":
    var h = Highlight(
      colorSegments: @[
        ColorSegment(
          firstRow: 0,
          firstColumn: 0,
          lastRow: 0,
          lastColumn: 10,
          color: EditorColorPairIndex.default,
          style: defaultStyle,
        )
      ]
    )
    h.overwrite(
      ColorSegment(
        firstRow: 0,
        firstColumn: 5,
        lastRow: 0,
        lastColumn: 15,
        color: EditorColorPairIndex.keyword,
        style: defaultStyle,
      )
    )

    check h.colorSegments.len == 2
    check h.colorSegments[0].color == EditorColorPairIndex.default
    check h.colorSegments[0].firstColumn == 0
    check h.colorSegments[0].lastColumn == 4
    check h.colorSegments[1].color == EditorColorPairIndex.keyword
    check h.colorSegments[1].firstColumn == 5
    check h.colorSegments[1].lastColumn == 10

  test "highlight length and high":
    let buffer = @["line1", "line2"]
    let h = initHighlight(buffer)

    check h.len == h.colorSegments.len
    check h.high == h.colorSegments.len - 1

suite "Highlight - Incremental Update After Edit":
  test "delete word preserves highlighting correctness":
    # Regression test: dw (delete word) should not break subsequent highlighting.
    # The incremental highlighter must re-parse to the end of the file so that
    # tokenizer state changes propagate correctly.
    var buffer = @["let x = \"hello\";", "let y = 42;", "fn main() {}"]

    # Initialize incremental highlight
    let (segments, lineStates) = initHighlightIncremental(
      buffer, 0, 2, TokenizerState(), @[], SourceLanguage.langRust
    )
    var segs = segments
    var incrHighlight = parsedCache(lineStates)

    # Simulate dw: delete "x = " from line 0 → "let \"hello\";"
    buffer[0] = "let \"hello\";"

    # Update with only line 0 changed (no line count change)
    reparseAndDraw(
      buffer.len,
      proc(i: int): string =
        buffer[i],
      incrHighlight,
      segs,
      0,
      @[],
      SourceLanguage.langRust,
    )

    # All lines should have valid segments
    check incrHighlight.lineStates.len == 3

    # Segments must cover all 3 lines
    var coveredLines: set[uint16]
    for seg in segs:
      for row in seg.firstRow .. seg.lastRow:
        coveredLines.incl(row.uint16)
    check 0'u16 in coveredLines
    check 1'u16 in coveredLines
    check 2'u16 in coveredLines

  test "incremental update matches full parse after within-line edit":
    # After an in-line edit, the incremental result should produce the same
    # color at every position as a fresh full parse.
    var buffer = @["fn main() {", "    let x = 5;", "    let y = \"hello\";", "}"]

    # Build initial incremental cache
    let (segments0, lineStates0) = initHighlightIncremental(
      buffer, 0, 3, TokenizerState(), @[], SourceLanguage.langRust
    )
    var segs = segments0
    var incrHighlight = parsedCache(lineStates0)

    # Simulate editing line 1: "    let x = 5;" → "    let z = 5;"
    buffer[1] = "    let z = 5;"

    reparseAndDraw(
      buffer.len,
      proc(i: int): string =
        buffer[i],
      incrHighlight,
      segs,
      1,
      @[],
      SourceLanguage.langRust,
    )
    let incrResult = Highlight(colorSegments: segs)

    # Do a full parse of the same buffer
    let fullResult = initHighlight(buffer, @[], SourceLanguage.langRust)

    # Colors should match at every position
    for row in 0 ..< buffer.len:
      for col in 0 ..< buffer[row].len:
        check incrResult.getColorPair(row, col) == fullResult.getColorPair(row, col)

  test "Astro incremental reparse keeps frontmatter fence state":
    # Editing a line below the frontmatter makes the reparse start mid-file
    # (below row 0), so it must restore the boundary state instead of
    # treating the closing `---` fence as an opening one. Regression test for
    # the template region being misparsed as JavaScript frontmatter.
    var buffer = @[
      "---", "const color = \"red\";", "---", "<style>", "  body { color: var(--c); }",
      "</style>",
    ]

    let (segments0, lineStates0) = initHighlightIncremental(
      buffer, 0, buffer.high, TokenizerState(), @[], SourceLanguage.langAstro
    )
    var segs = segments0
    var incrHighlight = parsedCache(lineStates0)

    # Within-line edit in the template body, well below the closing fence.
    buffer[4] = "  body { color: var(--cc); }"

    reparseAndDraw(
      buffer.len,
      proc(i: int): string =
        buffer[i],
      incrHighlight,
      segs,
      4,
      @[],
      SourceLanguage.langAstro,
    )

    let incrResult = Highlight(colorSegments: segs)
    let fullResult = initHighlight(buffer, @[], SourceLanguage.langAstro)

    for row in 0 ..< buffer.len:
      for col in 0 ..< buffer[row].len:
        check incrResult.getColorPair(row, col) == fullResult.getColorPair(row, col)

  test "multiline comment edit propagates state to end of file":
    # Opening a multiline comment affects all subsequent lines.
    # The incremental highlighter must re-parse to the end.
    var buffer = @["fn a() {}", "fn b() {}", "fn c() {}", "fn d() {}"]

    let (segments0, lineStates0) = initHighlightIncremental(
      buffer, 0, 3, TokenizerState(), @[], SourceLanguage.langRust
    )
    var segs = segments0
    var incrHighlight = parsedCache(lineStates0)

    # Verify line 3 has keyword highlighting before the edit
    var hadKeywordBefore = false
    for seg in segs:
      if seg.firstRow == 3 and seg.color == EditorColorPairIndex.keyword:
        hadKeywordBefore = true
        break
    check hadKeywordBefore

    # Change line 0 to open a block comment that is never closed
    buffer[0] = "/* fn a() {}"

    reparseAndDraw(
      buffer.len,
      proc(i: int): string =
        buffer[i],
      incrHighlight,
      segs,
      0,
      @[],
      SourceLanguage.langRust,
    )

    # After the edit, all remaining lines should be inside the comment.
    # Line 3 should no longer have keyword highlighting.
    let incrResult = Highlight(colorSegments: segs)
    let fullResult = initHighlight(buffer, @[], SourceLanguage.langRust)

    for row in 0 ..< buffer.len:
      for col in 0 ..< buffer[row].len:
        check incrResult.getColorPair(row, col) == fullResult.getColorPair(row, col)

  test "state convergence stops re-parsing early":
    # When editing a line in a large buffer, the incremental highlighter should
    # converge with the cached state and avoid re-parsing the entire file.
    # After convergence, the result must still match a full parse.
    var buffer: seq[string]
    for i in 0 ..< 300:
      buffer.add("let v" & $i & " = " & $i & ";")

    let (segments0, lineStates0) = initHighlightIncremental(
      buffer, 0, buffer.high, TokenizerState(), @[], SourceLanguage.langRust
    )
    var segs = segments0
    var incrHighlight = parsedCache(lineStates0)

    # Edit line 5 (well within the buffer, far from end)
    buffer[5] = "let changed = 999;"

    reparseAndDraw(
      buffer.len,
      proc(i: int): string =
        buffer[i],
      incrHighlight,
      segs,
      5,
      @[],
      SourceLanguage.langRust,
    )

    check incrHighlight.lineStates.len == 300

    # Result must match full parse
    let incrResult = Highlight(colorSegments: segs)
    let fullResult = initHighlight(buffer, @[], SourceLanguage.langRust)
    for row in 0 ..< buffer.len:
      for col in 0 ..< buffer[row].len:
        check incrResult.getColorPair(row, col) == fullResult.getColorPair(row, col)

# Shared by multiple suites: verify the incremental result matches a full
# parse of `buffer`, column by column.
proc checkMatchesFullParse(
    buffer: seq[string], segs: seq[ColorSegment], lang: SourceLanguage
) =
  let incrResult = Highlight(colorSegments: segs)
  let fullResult = initHighlight(buffer, @[], lang)
  for row in 0 ..< buffer.len:
    for col in 0 ..< buffer[row].len:
      check incrResult.getColorPair(row, col) == fullResult.getColorPair(row, col)

suite "Highlight - budgeted incremental update":
  # An edit that leaves every row below in another state, as one that opens a
  # comment, re-parses to EOF, which on a large file must not block one frame:
  # `budgetLines` splits the re-parse across calls. Each call returns true while
  # work remains, and `settled` says how far the parse is.

  proc parseFullIncremental(
      buf: seq[string], lang: SourceLanguage
  ): tuple[ih: IncrementalHighlight, segs: seq[ColorSegment]] =
    let (segments, lineStates) =
      initHighlightIncremental(buf, 0, buf.high, TokenizerState(), @[], lang)
    (parsedCache(lineStates), segments)

  proc rustLines(n: int): seq[string] =
    result = newSeq[string](n)
    for i in 0 ..< n:
      result[i] = "let value" & $i & " = " & $i & "; // note " & $i

  test "budget stops the re-parse early and returns true":
    var buffer = rustLines(250)
    var (ih, segs) = parseFullIncremental(buffer, SourceLanguage.langRust)
    buffer.insert("/* inserted", 10)

    let getLine = proc(i: int): string =
      buffer[i]
    let ongoing = reparseAndDraw(
      buffer.len, getLine, ih, segs, 10, @[], SourceLanguage.langRust, 0, 100
    )

    # Budget 100 < the ~240 lines below the change point: one chunk parsed,
    # still going.
    check ongoing
    check ih.settled < ih.lineCount
    check ih.settled > 10
    # No segment may point at a row the re-parse has not produced yet: the
    # pre-change segments below the trim point were dropped at the start.
    for seg in segs:
      check seg.firstRow <= ih.settled - 1

  test "resume calls finish the re-parse and match a full parse":
    var buffer = rustLines(250)
    var (ih, segs) = parseFullIncremental(buffer, SourceLanguage.langRust)
    buffer.insert("/* inserted", 10)

    let getLine = proc(i: int): string =
      buffer[i]
    var calls = 0
    while reparseAndDraw(
      buffer.len, getLine, ih, segs, 10, @[], SourceLanguage.langRust, 0, 100
    )
    :
      inc calls
    inc calls

    check calls >= 2
    check ih.settled == ih.lineCount
    checkMatchesFullParse(buffer, segs, SourceLanguage.langRust)
    check ih.lineStates.len == buffer.len

  test "mid-re-parse segments stay sorted across calls":
    var buffer = rustLines(250)
    var (ih, segs) = parseFullIncremental(buffer, SourceLanguage.langRust)
    buffer.insert("/* inserted", 10)

    let getLine = proc(i: int): string =
      buffer[i]
    var ongoing = true
    while ongoing:
      ongoing = reparseAndDraw(
        buffer.len, getLine, ih, segs, 10, @[], SourceLanguage.langRust, 0, 100
      )
      for i in 1 ..< segs.len:
        check segs[i].firstRow >= segs[i - 1].firstRow
    checkMatchesFullParse(buffer, segs, SourceLanguage.langRust)

  test "an edit during the re-parse restarts from the new anchor":
    var buffer = rustLines(250)
    var (ih, segs) = parseFullIncremental(buffer, SourceLanguage.langRust)
    buffer.insert("/* inserted", 10)

    let getLine = proc(i: int): string =
      buffer[i]
    # Consume one budget slice
    discard reparseAndDraw(
      buffer.len, getLine, ih, segs, 10, @[], SourceLanguage.langRust, 0, 100
    )
    check ih.settled < ih.lineCount

    # A new edit (line-count change) arrives while the re-parse is in flight.
    buffer.insert("let another = 2;", 2)
    discard reparseAndDraw(
      buffer.len, getLine, ih, segs, 2, @[], SourceLanguage.langRust, 0, 100
    )

    # From the new anchor (2-line backward margin), not from where the parse
    # was; far more than one budget remains below it.
    check ih.settled == 100

    while reparseAndDraw(
      buffer.len, getLine, ih, segs, 2, @[], SourceLanguage.langRust, 0, 100
    )
    :
      discard
    checkMatchesFullParse(buffer, segs, SourceLanguage.langRust)

  test "an edit on the same line during the re-parse restarts":
    var buffer = rustLines(250)
    var (ih, segs) = parseFullIncremental(buffer, SourceLanguage.langRust)
    buffer.insert("/* inserted", 10)

    let getLine = proc(i: int): string =
      buffer[i]
    discard reparseAndDraw(
      buffer.len, getLine, ih, segs, 10, @[], SourceLanguage.langRust, 0, 100, 1
    )
    check ih.settled < ih.lineCount
    let oldFrontier = ih.settled - 1

    # Same line, new content (version 1 -> 2).
    buffer[10] = "/* inserted, changed again"
    discard reparseAndDraw(
      buffer.len, getLine, ih, segs, 10, @[], SourceLanguage.langRust, 0, 100, 2
    )
    check ih.settled < ih.lineCount
    # Again from near the edit, not from where the parse was.
    check ih.settled == oldFrontier + 1

    while reparseAndDraw(
      buffer.len, getLine, ih, segs, 10, @[], SourceLanguage.langRust, 0, 100, 2
    )
    :
      discard
    checkMatchesFullParse(buffer, segs, SourceLanguage.langRust)

  test "same-line-count edit with a tiny budget re-attaches the valid tail":
    # Convergence stops the re-parse at the first chunk boundary whose end
    # state matches the cache; the untouched tail rows keep their old
    # segments via the stashed tail.
    var buffer = rustLines(250)
    var (ih, segs) = parseFullIncremental(buffer, SourceLanguage.langRust)
    buffer[5] = "let changed = 1; // edited"

    let getLine = proc(i: int): string =
      buffer[i]
    while reparseAndDraw(
      buffer.len, getLine, ih, segs, 5, @[], SourceLanguage.langRust, 0, 100
    )
    :
      discard
    check ih.settled == ih.lineCount
    checkMatchesFullParse(buffer, segs, SourceLanguage.langRust)
    check ih.lineStates.len == buffer.len

  test "empty buffer with a budget completes immediately":
    var (ih, segs) = parseFullIncremental(@[], SourceLanguage.langRust)
    let getLine = proc(i: int): string =
      ""
    check not reparseAndDraw(
      0, getLine, ih, segs, 0, @[], SourceLanguage.langRust, 0, 100
    )
    check ih.settled == ih.lineCount

  test "budgeted YAML re-parse resumes across a block scalar":
    # The scalar is resumable across chunk boundaries (its context is
    # persisted on the boundary capture), so the budget spreads the re-parse
    # across calls instead of doubling the window until it spans the scalar.
    var buffer = @["long: |"]
    for i in 0 ..< 150:
      buffer.add("  scalar content " & $i)
    buffer.add("after: tail")
    var (ih, segs) = parseFullIncremental(buffer, SourceLanguage.langYaml)
    buffer[1] = "  edited scalar content"

    let getLine = proc(i: int): string =
      buffer[i]
    var calls = 0
    while reparseAndDraw(
      buffer.len, getLine, ih, segs, 1, @[], SourceLanguage.langYaml, 0, 100
    )
    :
      inc calls
      check calls < 50 # must terminate
    check ih.settled == ih.lineCount
    checkMatchesFullParse(buffer, segs, SourceLanguage.langYaml)

  test "budgeted YAML re-parse inside a large block scalar stays within the budget":
    # Regression: a window fully inside a block scalar used to double
    # geometrically until it spanned the scalar's remainder — the per-frame
    # freeze the budget exists to prevent. The scalar is now resumable, so
    # each call accepts a budget-sized chunk; the varying content indentation
    # keeps convergence off, so the flight genuinely spans calls.
    var buffer = @["long: |"]
    for i in 0 ..< 250:
      buffer.add("    deeper content " & $i)
    for i in 0 ..< 250:
      buffer.add("  shallow content " & $i)
    buffer.add("after: tail")
    var (ih, _) = parseFullIncremental(buffer, SourceLanguage.langYaml)
    ih.noteWrite(1 .. 1, buffer.len)
    buffer[1] = "    edited deeper content"

    let getLine = proc(i: int): string =
      buffer[i]
    var maxParsed = 0
    while true:
      var parsed = 0
      if not ih.advanceParse(
        buffer.len, getLine, SourceLanguage.langYaml, 0, 100, parsed
      ):
        break
      maxParsed = max(maxParsed, parsed)
    check maxParsed <= 100
    check ih.settled == ih.lineCount
    let segs = ih.drawnSegments(buffer.len, getLine, @[], SourceLanguage.langYaml)
    checkMatchesFullParse(buffer, segs, SourceLanguage.langYaml)

  test "a write below the rows that kept their states leaves them of use":
    # A load in progress: lines 500 on are not parsed yet.
    var buffer = newSeqWith(1000, "int a = 1;")
    let states = parseFullIncremental(buffer, SourceLanguage.langC)[0].lineStates.toSeq
    var ih = initIncrementalHighlight(
      hbBuiltin, TokenizerState(), states.toOpenArray(0, 499), buffer.len
    )
    for row in [10, 800]:
      ih.noteWrite(row .. row, buffer.len)
      buffer[row] = "int b = 2;"
    check ih.settled == 8
    check ih.reuse == 10 .. 499

    # Written in the middle, only the rows above it are left.
    ih.noteWrite(300 .. 600, buffer.len)
    for row in 300 .. 600:
      buffer[row] = "int c = 3;"
    check ih.reuse == 10 .. 297

    let getLine = proc(i: int): string =
      buffer[i]
    var parsed = 0
    check ih.advanceParse(buffer.len, getLine, SourceLanguage.langC, 0, 1, parsed)
    check ih.settled == 298
    ih.parseOn(buffer.len, getLine, SourceLanguage.langC)
    let segs = ih.drawnSegments(buffer.len, getLine, @[], SourceLanguage.langC)
    checkMatchesFullParse(buffer, segs, SourceLanguage.langC)

  test "budgeted YAML re-parse across a long blank run stays within the budget":
    # Regression: a window inside a blank run used to double geometrically and
    # the doubled window PERSISTED across frames (the per-frame freeze the
    # budget exists to prevent). Each call must accept a budget-sized chunk.
    # Counts `getLine`: a doubling window refunds `parsedLines`, so only the
    # reads show the work.
    const BlankRun = 20000
    var buffer = @["a: 1", "b: 2"]
    for i in 0 ..< BlankRun:
      buffer.add("")
    buffer.add("after: tail")
    var (ih, _) = parseFullIncremental(buffer, SourceLanguage.langYaml)
    ih.reuseNothingFrom(1)
    buffer.insert("b2: 22", 1)

    var reads = 0
    let getLine = proc(i: int): string =
      inc reads
      buffer[i]
    var maxParsed = 0
    var maxReads = 0
    while true:
      var parsed = 0
      reads = 0
      let ongoing =
        ih.advanceParse(buffer.len, getLine, SourceLanguage.langYaml, 0, 100, parsed)
      maxReads = max(maxReads, reads)
      if not ongoing:
        break
      maxParsed = max(maxParsed, parsed)
    check maxParsed in 1 .. 100
    check maxReads <= 200
    check ih.settled == ih.lineCount
    let segs = ih.drawnSegments(buffer.len, getLine, @[], SourceLanguage.langYaml)
    checkMatchesFullParse(buffer, segs, SourceLanguage.langYaml)

  test "an edit past the settled rows does not move the parse":
    var buffer = @["  long: |"]
    for i in 1 ..< 1500:
      buffer.add("key" & $i & ": value")
    buffer.add("after: tail")
    var (ih, segs) = parseFullIncremental(buffer, SourceLanguage.langYaml)
    buffer.insert("open: \"", 1)

    let getLine = proc(i: int): string =
      buffer[i]
    # First call: one chunk, then the budget (50) is exhausted.
    check reparseAndDraw(
      buffer.len, getLine, ih, segs, 1, @[], SourceLanguage.langYaml, 0, 50, 1
    )
    check ih.settled < ih.lineCount
    check ih.settled == ChunkSize

    # The parse has yet to come there.
    buffer.insert("let second = 1;", 500)
    check reparseAndDraw(
      buffer.len, getLine, ih, segs, 500, @[], SourceLanguage.langYaml, 0, 1000, 2
    )
    check ih.settled == 1100

    while reparseAndDraw(
      buffer.len, getLine, ih, segs, 500, @[], SourceLanguage.langYaml, 0, 1000, 2
    )
    :
      discard
    check ih.settled == ih.lineCount
    checkMatchesFullParse(buffer, segs, SourceLanguage.langYaml)

  test "an edit past a budgeted flight's frontier does not fall back to a full rebuild":
    # Regression (review finding): `updateHighlight`'s cache-validity gate
    # used to treat a live flight with a trimmed state cache as "no cache"
    # and rebuild the whole file in one unbudgeted call.
    var content = "  long: |\n"
    for i in 0 ..< 1500:
      content.add("key" & $i & ": value\n")
    content.add("after: tail\n")
    let buf = newTextBuffer(content)
    buf.language = SourceLanguage.langYaml
    buf.highlightNeedsUpdate = true
    buf.updateHighlight()
    check not buf.highlightLeft

    discard buf.beginTransaction()
    discard buf.insert(1, "open: \"")
    discard buf.commitTransaction()
    check buf.updateHighlight(50)
    check buf.highlightLeft
    check buf.incrementalHighlight.settled == ChunkSize

    # A second edit must go on with the parse, not rebuild the whole file in
    # one call (which would leave nothing to go on with).
    discard buf.beginTransaction()
    discard buf.insert(500, "let second = 1;")
    discard buf.commitTransaction()
    check buf.updateHighlight(1000)
    check buf.highlightLeft
    check buf.incrementalHighlight.settled == 1100
    while buf.continueHighlight(1000):
      discard
    check not buf.highlightLeft
    var lines = newSeq[string](buf.len)
    for i in 0 ..< buf.len:
      lines[i] = buf.getLine(i)
    checkMatchesFullParse(lines, buf.drawnSegments, SourceLanguage.langYaml)

  test "an empty chunk cut right after a YAML block-scalar header keeps the end checks":
    # Regression: a chunk ending at the blank line right after a block-scalar
    # header (header at row ChunkSize - 2, blank at the chunk's last row)
    # used to persist `blockScalarMinIndent = 0`. The resume then compared
    # every later line against 0, so a `#` comment less indented than the
    # scalar's content was swallowed as content.
    var buffer = newSeq[string](ChunkSize - 2)
    for i in 0 ..< ChunkSize - 2:
      buffer[i] = "key" & $i & ": value"
    buffer.add("long: |")
    buffer.add("")
    buffer.add("  scalar content")
    buffer.add("  more content")
    buffer.add(" # comment below the content indent")
    buffer.add("after: tail")
    var (ih, segs) = parseFullIncremental(buffer, SourceLanguage.langYaml)
    buffer[1] = "b2: 22"

    let getLine = proc(i: int): string =
      buffer[i]
    var calls = 0
    while reparseAndDraw(
      buffer.len, getLine, ih, segs, 1, @[], SourceLanguage.langYaml, 0, 100
    )
    :
      inc calls
      check calls < 50 # must terminate
    check ih.settled == ih.lineCount
    checkMatchesFullParse(buffer, segs, SourceLanguage.langYaml)

  test "an edit below an alone YAML header sees the line above the blank one":
    # Regression: the re-parse margin started on the blank line, so the alone
    # header found no line above and took the next line as scalar content.
    var buffer = @["a", "", ">", "b"]
    var (ih, segs) = parseFullIncremental(buffer, SourceLanguage.langYaml)
    buffer[3] = "bb"

    let getLine = proc(i: int): string =
      buffer[i]
    reparseAndDraw(buffer.len, getLine, ih, segs, 3, @[], SourceLanguage.langYaml)
    checkMatchesFullParse(buffer, segs, SourceLanguage.langYaml)

  test "a bare CR before an alone YAML header does not hide it":
    # The lexer ends a line at a bare CR, so `\r>` is an alone header.
    var buffer = @["a", "\r>", "", "b"]
    var (ih, segs) = parseFullIncremental(buffer, SourceLanguage.langYaml)
    buffer[3] = "bb"

    let getLine = proc(i: int): string =
      buffer[i]
    reparseAndDraw(buffer.len, getLine, ih, segs, 3, @[], SourceLanguage.langYaml)
    checkMatchesFullParse(buffer, segs, SourceLanguage.langYaml)

  test "an edit in the blank lines after an empty YAML scalar reaches the header":
    # The scalar ended at `b`, but indenting `b` makes it content again, which
    # only a parse from the header can see.
    var buffer = @["a: |", "", "", "b: 1"]
    var (ih, segs) = parseFullIncremental(buffer, SourceLanguage.langYaml)
    buffer[3] = "  b: 1"

    let getLine = proc(i: int): string =
      buffer[i]
    reparseAndDraw(buffer.len, getLine, ih, segs, 3, @[], SourceLanguage.langYaml)
    checkMatchesFullParse(buffer, segs, SourceLanguage.langYaml)

  test "a resumed YAML block scalar ends at a comment below the persisted minimum":
    # Regression: a chunk boundary landing right before a `#` comment less
    # indented than the scalar's content must end the scalar like a
    # single-buffer scan. The resume must not fold the comment's indent into
    # the minimum before the end check — that would swallow the comment as
    # content.
    var buffer = @["long: |"]
    for i in 0 ..< ChunkSize - 1:
      buffer.add("  scalar content " & $i)
    buffer.add(" # comment below the content indent")
    buffer.add("after: tail")
    var (ih, segs) = parseFullIncremental(buffer, SourceLanguage.langYaml)
    buffer[1] = "  edited scalar content"

    let getLine = proc(i: int): string =
      buffer[i]
    var calls = 0
    while reparseAndDraw(
      buffer.len, getLine, ih, segs, 1, @[], SourceLanguage.langYaml, 0, 100
    )
    :
      inc calls
      check calls < 50 # must terminate
    check ih.settled == ih.lineCount
    checkMatchesFullParse(buffer, segs, SourceLanguage.langYaml)

  test "an indicator header cut right after it keeps a shallow first-line comment as content":
    # Regression: a chunk boundary right after an indicator header (`key: |4`)
    # used to persist the indicator alone as the minimum, so a resume ended
    # the scalar at a `#` comment shallower than the indicator — while a
    # single-buffer scan folds the first content line into the indicator and
    # keeps the comment as content.
    var buffer = newSeq[string](ChunkSize)
    for i in 0 ..< ChunkSize - 1:
      buffer[i] = "key" & $i & ": value"
    buffer[ChunkSize - 1] = "long: |4"
    buffer.add("  # comment below the indicator")
    buffer.add("  scalar content")
    buffer.add("after: tail")
    var (ih, segs) = parseFullIncremental(buffer, SourceLanguage.langYaml)
    buffer[1] = "b2: 22"

    let getLine = proc(i: int): string =
      buffer[i]
    var calls = 0
    while reparseAndDraw(
      buffer.len, getLine, ih, segs, 1, @[], SourceLanguage.langYaml, 0, 100, 1
    )
    :
      inc calls
      check calls < 50 # must terminate
    check ih.settled == ih.lineCount
    checkMatchesFullParse(buffer, segs, SourceLanguage.langYaml)

  test "updateHighlight and continueHighlight drive the re-parse":
    var buf = newTextBuffer()
    let path = getTempDir() / "moe_test_budgeted_update.rs"
    defer:
      removeFile(path)
    var content = ""
    for i in 0 ..< 2500:
      content.add("let value" & $i & " = " & $i & ";\n")
    writeFile(path, content)
    discard buf.loadFile(path)
    while buf.continueHighlight(1000):
      discard

    discard buf.beginTransaction()
    discard buf.insert(0, "/* inserted")
    discard buf.commitTransaction()

    check buf.updateHighlight(100)
    var frames = 1
    while buf.continueHighlight(100):
      inc frames
    check frames > 1
    check not buf.highlightLeft
    check buf.incrementalHighlight.lineStates.len == buf.len
    var lines = newSeq[string](buf.len)
    for i in 0 ..< buf.len:
      lines[i] = buf.getLine(i)
    checkMatchesFullParse(lines, buf.drawnSegments, SourceLanguage.langRust)

  test "a line-count change undone mid-re-parse leaves every row right":
    # Regression: a restart discarded the flight's original tail, leaving
    # rows beyond its start without segments. The undo moves the rows below
    # back (251 -> 250), some of them parsed again meanwhile.
    var buffer = rustLines(250)
    var (ih, segs) = parseFullIncremental(buffer, SourceLanguage.langRust)
    buffer.insert("/* inserted", 10)

    let getLine = proc(i: int): string =
      buffer[i]
    discard reparseAndDraw(
      buffer.len, getLine, ih, segs, 10, @[], SourceLanguage.langRust, 0, 100, 1
    )
    check ih.settled < ih.lineCount

    # Undo the insert.
    buffer.delete(10)
    while reparseAndDraw(
      buffer.len, getLine, ih, segs, 10, @[], SourceLanguage.langRust, 0, 100, 2
    )
    :
      discard
    check ih.settled == ih.lineCount
    checkMatchesFullParse(buffer, segs, SourceLanguage.langRust)

  test "a mid-re-parse line-count change below leaves every row right":
    # The count matches the cached length again, but the rows between moved.
    var buffer = newSeq[string](300)
    for i in 0 ..< 300:
      case i mod 3
      of 0:
        buffer[i] = "let value" & $i & " = " & $i & "; // note " & $i
      of 1:
        buffer[i] = "const S" & $i & ": &str = \"string " & $i & "\";"
      else:
        buffer[i] = "fn f" & $i & "() { let x = " & $i & "; }"
    var (ih, segs) = parseFullIncremental(buffer, SourceLanguage.langRust)
    buffer.insert("/* inserted", 10)

    let getLine = proc(i: int): string =
      buffer[i]
    discard reparseAndDraw(
      buffer.len, getLine, ih, segs, 10, @[], SourceLanguage.langRust, 0, 100, 1
    )
    check ih.settled < ih.lineCount

    # A line-count change lands while the re-parse is in flight.
    buffer.delete(200)
    while reparseAndDraw(
      buffer.len, getLine, ih, segs, 200, @[], SourceLanguage.langRust, 0, 100, 2
    )
    :
      discard
    check ih.settled == ih.lineCount
    checkMatchesFullParse(buffer, segs, SourceLanguage.langRust)

  test "an edit below the old frontier re-covers the gap on restart":
    # Regression: a restart from a lower anchor left the rows between the
    # old frontier and the new anchor without segments.
    var buffer = rustLines(300)
    var (ih, segs) = parseFullIncremental(buffer, SourceLanguage.langRust)
    buffer.insert("/* inserted", 10)

    let getLine = proc(i: int): string =
      buffer[i]
    discard reparseAndDraw(
      buffer.len, getLine, ih, segs, 10, @[], SourceLanguage.langRust, 0, 100, 1
    )
    check ih.settled < ih.lineCount

    # A new edit below the flight's frontier: restarting from the new anchor
    # alone would skip rows [oldFrontier, newAnchor], which exist in no cache.
    buffer.insert("let another = 2;", 200)
    while reparseAndDraw(
      buffer.len, getLine, ih, segs, 200, @[], SourceLanguage.langRust, 0, 100, 2
    )
    :
      discard
    check ih.settled == ih.lineCount
    checkMatchesFullParse(buffer, segs, SourceLanguage.langRust)

  test "an edit below a load under way leaves the load where it is":
    # Nothing is known of the rows between, so what is parsed from the edit on
    # would be parsed again.
    var buf = newTextBuffer()
    let path = getTempDir() / "moe_test_band_construct.rs"
    defer:
      removeFile(path)
    var content = ""
    for i in 0 ..< 2500:
      if i == 2100:
        content.add("/*\n")
      elif i == 2300:
        content.add("*/\n")
      elif i in 2101 .. 2299:
        content.add("  comment body " & $i & "\n")
      else:
        content.add("let value" & $i & " = " & $i & "; // note " & $i & "\n")
    writeFile(path, content)
    discard buf.loadFile(path)
    check buf.incrementalHighlight.settled == 1000

    discard buf.beginTransaction()
    discard buf.insert(2200, "let inserted = 1;")
    discard buf.commitTransaction()
    var parsed, total = 0
    check buf.updateHighlight(100, parsed)
    total += parsed
    check buf.incrementalHighlight.settled == 1100
    while buf.continueHighlight(100, parsed):
      total += parsed
    total += parsed
    check total == buf.len - 1000

    let incrResult = Highlight(colorSegments: buf.drawnSegments)
    let lines = buf.lines.toSeq
    let fullResult = initHighlight(lines, @[], SourceLanguage.langRust)
    for row in 0 ..< buf.len:
      for col in 0 ..< lines[row].len:
        check incrResult.getColorPair(row, col) == fullResult.getColorPair(row, col)

  test "edits far apart in one frame are all reached":
    # Regression: the parse stopped at the first row it met a state again
    # after the topmost edit, though another was below.
    let buf = newTextBuffer(newSeqWith(1000, "int a;").join("\n"))
    buf.setSyntaxLanguage(SourceLanguage.langC)
    buf.updateHighlight()
    discard buf.replaceLine(10, "int b;")
    discard buf.replaceLine(500, "/* open")
    buf.updateHighlight()
    check buf.getColorPair(500, 0) == EditorColorPairIndex.longComment
    check buf.getColorPair(900, 0) == EditorColorPairIndex.longComment

  test "an edit keeps the rows a parse under way settled above it":
    # Regression: an edit below the load's own rows, though among those a
    # parse under way had settled, took the colors of all between.
    let buf = newTextBuffer(newSeqWith(20000, "int a;").join("\n"))
    buf.setSyntaxLanguage(SourceLanguage.langC)
    discard buf.updateHighlight(1000)
    discard buf.insert(10, "/* b")
    discard buf.updateHighlight(8000)
    let settled = buf.incrementalHighlight.settled
    check settled in 8008 ..< 8108
    discard buf.replaceLine(5000, "int c;")
    check buf.incrementalHighlight.settled == 4998
    discard buf.updateHighlight(100)
    check buf.isColored(5000)
    check buf.incrementalHighlight.settled == settled

  test "an edit meets the states below it again and parses no more":
    let buf = newTextBuffer(newSeqWith(20000, "int a;").join("\n"))
    buf.setSyntaxLanguage(SourceLanguage.langC)
    buf.updateHighlight()
    discard buf.replaceLine(10, "int b;")
    discard buf.replaceLine(500, "int c;")
    var parsed = 0
    check not buf.updateHighlight(0, parsed)
    check parsed <= 600

  test "an edit that moves rows meets their states where they went":
    let buf = newTextBuffer(newSeqWith(20000, "int a;").join("\n"))
    buf.setSyntaxLanguage(SourceLanguage.langC)
    discard buf.replaceLine(15000, "/* open")
    buf.updateHighlight()

    proc checkMet(opened: int) =
      var parsed = 0
      check not buf.updateHighlight(0, parsed)
      check parsed <= 600
      check buf.incrementalHighlight.lineStates.len == buf.len
      check buf.getColorPair(opened - 1, 0) != EditorColorPairIndex.longComment
      check buf.getColorPair(opened, 0) == EditorColorPairIndex.longComment
      check buf.getColorPair(buf.len - 1, 0) == EditorColorPairIndex.longComment

    discard buf.insert(10, "int b;")
    checkMet(15001)
    discard buf.deleteLine(10)
    discard buf.deleteLine(500)
    checkMet(14999)

  test "a restarted re-parse does not converge inside the old flight's window":
    # Regression: after a restart, cached states inside the old flight's
    # window are its fresh states while the tail holds the ORIGINAL
    # segments; converging there would splice a stale tail (here: a comment
    # closed early below the old frontier keeps comment colors on code).
    var buffer = newSeq[string](300)
    for i in 0 ..< 300:
      if i == 100:
        buffer[i] = "/*"
      elif i == 299:
        buffer[i] = "*/"
      elif i > 100:
        buffer[i] = "  comment body " & $i
      else:
        buffer[i] = "let value" & $i & " = " & $i & "; // note " & $i
    var (ih, segs) = parseFullIncremental(buffer, SourceLanguage.langRust)

    let getLine = proc(i: int): string =
      buffer[i]
    # Close the comment early: the state sequence below the edit diverges
    # from the original cache, so the re-parse keeps flying.
    buffer[120] = "*/"
    discard reparseAndDraw(
      buffer.len, getLine, ih, segs, 120, @[], SourceLanguage.langRust, 0, 100, 1
    )
    check ih.settled == 200

    # A second edit above restarts the flight. Its first chunk re-parses the
    # still-open comment, so its end state matches the discarded flight's
    # cache inside the old window; that convergence must be rejected (the
    # tail is the ORIGINAL comment, stale now that the comment closes early).
    buffer[5] = "let edited = 1; // changed"
    while reparseAndDraw(
      buffer.len, getLine, ih, segs, 5, @[], SourceLanguage.langRust, 0, 100, 2
    )
    :
      discard
    check ih.settled == ih.lineCount
    checkMatchesFullParse(buffer, segs, SourceLanguage.langRust)

  test "a re-restarted re-parse does not converge inside the inherited barrier":
    # `reuse` must start below every row parsed since the states in it were
    # made, however the edits moved the parse back meanwhile: the third restart's first chunk ends inside the
    # first flight's window with matching states — accepting convergence
    # would splice the ORIGINAL tail (rows below the comment's early close
    # stay comment-colored).
    var buffer = newSeq[string](600)
    for i in 0 ..< 600:
      if i == 100:
        buffer[i] = "/*"
      elif i == 350:
        buffer[i] = "*/"
      elif i > 100:
        buffer[i] = "  comment body " & $i
      else:
        buffer[i] = "let value" & $i & " = " & $i & "; // note " & $i
    var (ih, segs) = parseFullIncremental(buffer, SourceLanguage.langRust)

    let getLine = proc(i: int): string =
      buffer[i]
    # Close the comment early: rows below diverge from the original cache, so
    # the flight cannot converge; one 100-line chunk leaves it in flight with
    # frontier 199.
    buffer[120] = "*/"
    discard reparseAndDraw(
      buffer.len, getLine, ih, segs, 120, @[], SourceLanguage.langRust, 0, 100, 1
    )
    check ih.settled == 200

    # A second edit (line-count-preserving, so the cache stays full and
    # convergence stays live) restarts from above. Its first chunk re-parses
    # the still-open comment and its end state matches the discarded flight's
    # cache inside the old window; the inherited barrier (199) rejects it,
    # and the flight persists at frontier 102 — BELOW the barrier.
    buffer[5] = "let edited = 1; // changed"
    discard reparseAndDraw(
      buffer.len, getLine, ih, segs, 5, @[], SourceLanguage.langRust, 0, 100, 2
    )
    check ih.settled == 103

    # A third edit inside the comment rewinds the re-parse to the `/*`
    # opener (100): its first chunk re-parses rows 100..199 and the entering
    # state at 200 matches the first flight's fresh cache. Only the INHERITED
    # barrier (199) rejects that convergence — a "last frontier only"
    # implementation would accept it and splice the original tail, coloring
    # rows 200+ (now code) as comment.
    buffer[105] = "  edited comment body"
    while reparseAndDraw(
      buffer.len, getLine, ih, segs, 105, @[], SourceLanguage.langRust, 0, 100, 3
    )
    :
      discard
    check ih.settled == ih.lineCount
    # Inline comparison instead of `checkMatchesFullParse`: a `check` inside
    # a helper proc does not fail the test in std/unittest, so the checks
    # must live in the test body.
    let incrResult = Highlight(colorSegments: segs)
    let fullResult = initHighlight(buffer, @[], SourceLanguage.langRust)
    for row in 0 ..< buffer.len:
      for col in 0 ..< buffer[row].len:
        check incrResult.getColorPair(row, col) == fullResult.getColorPair(row, col)

  test "an edit above a load under way is parsed on into the load":
    var buf = newTextBuffer()
    let path = getTempDir() / "moe_test_budgeted_initial.rs"
    defer:
      removeFile(path)
    var content = ""
    for i in 0 ..< 2500:
      if i == 2000:
        content.add("let x = 1; // see https://example.com/api\n")
      else:
        content.add("let value" & $i & " = " & $i & ";\n")
    writeFile(path, content)
    discard buf.loadFile(path)
    # Only one chunk of the initial load, then an edit below its frontier.
    check buf.continueHighlight(1000)
    check buf.highlightLeft

    discard buf.beginTransaction()
    discard buf.insert(0, "let inserted = 1;")
    discard buf.commitTransaction()

    check buf.updateHighlight(100)
    check buf.highlightLeft
    while buf.continueHighlight(100):
      discard
    check not buf.highlightLeft
    check buf.incrementalHighlight.lineStates.len == buf.len
    var lines = newSeq[string](buf.len)
    for i in 0 ..< buf.len:
      lines[i] = buf.getLine(i)
    checkMatchesFullParse(lines, buf.drawnSegments, SourceLanguage.langRust)

  test "an unclosed Nim block comment spans chunk boundaries":
    # Regression (found by the budgeted fuzz): the Nim tokenizer never set a
    # state for an unclosed `#[` comment, so the continuation re-lexed the
    # comment body as code and convergence spuriously matched the neutral
    # cached state, stopping the re-parse at the boundary.
    var buffer = rustLines(2 * ChunkSize + 50)
    var (ih, segs) = parseFullIncremental(buffer, SourceLanguage.langNim)
    buffer[ChunkSize + 30] = "#[ outer block"

    let getLine = proc(i: int): string =
      buffer[i]
    while reparseAndDraw(
      buffer.len,
      getLine,
      ih,
      segs,
      ChunkSize + 30,
      @[],
      SourceLanguage.langNim,
      0,
      100,
      1,
    )
    :
      discard
    check ih.settled == ih.lineCount
    checkMatchesFullParse(buffer, segs, SourceLanguage.langNim)

  test "an odd-run ##[ marker across a chunk boundary nests like the same-chunk scan":
    # Regression (review finding): the resume branch matches `##[`
    # positionally like the opener scan, so an odd run (`###[`) spanning a
    # chunk boundary must open a nested level and close at the SECOND `]##`,
    # mirroring the same-chunk scan and the real Nim lexer. The opener at
    # row 80 leaves the first chunk unclosed; only the resume branch sees
    # the odd run.
    var buffer = rustLines(2 * ChunkSize + 50)
    var (ih, segs) = parseFullIncremental(buffer, SourceLanguage.langNim)
    buffer[80] = "##[ doc"
    let oddRun = 78 + ChunkSize + 3
    buffer[oddRun] = "  ###[ odd run"
    buffer[oddRun + 9] = "]##"
    buffer[oddRun + 10] = "let tail = 1"
    buffer[oddRun + 11] = "]##"
    buffer[oddRun + 12] = "let real = 2"

    let getLine = proc(i: int): string =
      buffer[i]
    while reparseAndDraw(
      buffer.len, getLine, ih, segs, 80, @[], SourceLanguage.langNim, 0, 100, 1
    )
    :
      discard
    check ih.settled == ih.lineCount
    let incrResult = Highlight(colorSegments: segs)
    # One level deep from the odd run: the first `]##` does not close.
    check incrResult.getColorPair(oddRun + 10, 4) == EditorColorPairIndex.docLongComment
    # The second `]##` closes; the code below is code again.
    check incrResult.getColorPair(oddRun + 12, 4) != EditorColorPairIndex.docLongComment
    checkMatchesFullParse(buffer, segs, SourceLanguage.langNim)

  test "an unclosed Python docstring spans chunk boundaries":
    # Regression (found by the budgeted fuzz): the Python tokenizer's EOF
    # guard wiped the docstring state at the chunk end, so the continuation
    # re-lexed the docstring body as code (and convergence spuriously
    # matched the neutral cached state).
    var buffer = rustLines(2 * ChunkSize + 50)
    var (ih, segs) = parseFullIncremental(buffer, SourceLanguage.langPython)
    buffer[ChunkSize + 31] = "y = '''"

    let getLine = proc(i: int): string =
      buffer[i]
    while reparseAndDraw(
      buffer.len,
      getLine,
      ih,
      segs,
      ChunkSize + 31,
      @[],
      SourceLanguage.langPython,
      0,
      100,
      1,
    )
    :
      discard
    check ih.settled == ih.lineCount
    checkMatchesFullParse(buffer, segs, SourceLanguage.langPython)

  test "a draw does not read the long lines above it again every few rows":
    var buffer = newSeqWith(ChunkSize, "x".repeat(3000))
    buffer[0] = "/*"
    buffer[^1] = "*/"
    let (ih, _) = parseFullIncremental(buffer, SourceLanguage.langC)
    proc run(line: int): ColorRun =
      ih.colorRun(
        line,
        buffer.len,
        buffer.len,
        proc(text: var CappedText, row: int) =
          text.addLine(buffer[row], 0),
        @[],
        SourceLanguage.langC,
      )

    # Every state inside the comment is inexact, so a run reads it from the top.
    check run(40).lastRow >= 40 + 38
    # Nothing above: only the text of the rows counts.
    check run(0).lastRow < 15

  test "a Markdown thematic break at a chunk boundary keeps its color":
    # Regression (found by the budgeted fuzz): Markdown's line-start checks
    # rely on the state a trailing newline leaves (`gtWhitespace`), which the
    # chunk-END capture could not see — a `---` at a chunk boundary was lexed
    # as gtNone and rendered uncolored.
    var buffer = rustLines(ChunkSize + 160)
    var (ih, segs) = parseFullIncremental(buffer, SourceLanguage.langMarkdown)
    let markerLine = 102 + ChunkSize
    buffer[markerLine] = "---"
    let getLine = proc(i: int): string =
      buffer[i]
    discard reparseAndDraw(
      buffer.len,
      getLine,
      ih,
      segs,
      markerLine,
      @[],
      SourceLanguage.langMarkdown,
      0,
      100,
      1,
    )
    # An edit above moves the re-parse across a chunk boundary exactly at the
    # marker line.
    buffer[104] = "edited paragraph"
    while reparseAndDraw(
      buffer.len, getLine, ih, segs, 104, @[], SourceLanguage.langMarkdown, 0, 100, 2
    )
    :
      discard
    check ih.settled == ih.lineCount
    checkMatchesFullParse(buffer, segs, SourceLanguage.langMarkdown)

  test "a JS doc comment brace block spans chunk boundaries":
    # Regression (found by the budgeted fuzz): the `{...}` preprocessor block
    # inside a doc comment kept its nesting depth in a local variable, so a
    # chunk boundary inside the block lost it and the next chunk resumed the
    # comment body.
    var buffer = rustLines(2 * ChunkSize + 50)
    var (ih, segs) = parseFullIncremental(buffer, SourceLanguage.langJavaScript)
    let openerLine = ChunkSize - 20
    buffer[openerLine] = "/**"
    let getLine = proc(i: int): string =
      buffer[i]
    discard reparseAndDraw(
      buffer.len,
      getLine,
      ih,
      segs,
      openerLine,
      @[],
      SourceLanguage.langJavaScript,
      0,
      100,
      1,
    )
    # The `{` opens the block; the MultiLineKinds rewind pushes the re-parse
    # back to the comment opener, so the chunk boundary falls inside the block.
    let braceLine = openerLine + ChunkSize - 6
    buffer[braceLine] = "async function compute(x) {"
    while reparseAndDraw(
      buffer.len,
      getLine,
      ih,
      segs,
      braceLine,
      @[],
      SourceLanguage.langJavaScript,
      0,
      100,
      2,
    )
    :
      discard
    check ih.settled == ih.lineCount
    checkMatchesFullParse(buffer, segs, SourceLanguage.langJavaScript)

  test "a JS doc comment block abandoned at the comment close resumes":
    # Regression (found in review): when a chunk boundary splits a `{...}`
    # block and the comment closes (`*/`) before the block's `}`, the
    # persisted depth must be dropped at the `*/` — otherwise the resume
    # branch returns a zero-length token at the `*/` forever and everything
    # below the comment is re-lexed as comment/preprocessor.
    var buffer = rustLines(2 * ChunkSize + 50)
    var (ih, segs) = parseFullIncremental(buffer, SourceLanguage.langJavaScript)
    buffer[0] = "/**"
    buffer[ChunkSize - 1] = " * @param {abc"
    buffer[ChunkSize] = " */"
    let getLine = proc(i: int): string =
      buffer[i]
    # The re-parse starts at the top, so the chunk boundary at
    # ChunkSize - 1 / ChunkSize falls inside the `{` block opened on row
    # ChunkSize - 1, and the next chunk starts with the comment close.
    buffer[0] = "/** edited"
    while reparseAndDraw(
      buffer.len, getLine, ih, segs, 0, @[], SourceLanguage.langJavaScript, 0, 100, 1
    )
    :
      discard
    check ih.settled == ih.lineCount
    checkMatchesFullParse(buffer, segs, SourceLanguage.langJavaScript)

  test "a fenced code block sub-language construct spans chunk boundaries":
    # Regression (found in review): the chunk-END capture must not normalize
    # a sub-language continuation state (an open Python docstring here) to
    # `gtWhitespace` — syntax_markdown resumes on exactly the continuation-
    # state set, so a normalized state re-lexes the construct as fresh code,
    # the closing `'''` opens a NEW docstring and swallows the closing fence.
    var buffer = rustLines(2 * ChunkSize + 50)
    var (ih, segs) = parseFullIncremental(buffer, SourceLanguage.langMarkdown)
    buffer[ChunkSize - 2] = "```python"
    buffer[ChunkSize - 1] = "x = '''"
    buffer[ChunkSize] = "continued"
    buffer[ChunkSize + 1] = "'''"
    buffer[ChunkSize + 2] = "y = 1"
    buffer[ChunkSize + 3] = "```"
    let getLine = proc(i: int): string =
      buffer[i]
    # The re-parse starts at the top, so the chunk boundary at
    # ChunkSize - 1 / ChunkSize falls inside the docstring opened on row
    # ChunkSize - 1.
    buffer[0] = "paragraph 0 edited"
    while reparseAndDraw(
      buffer.len, getLine, ih, segs, 0, @[], SourceLanguage.langMarkdown, 0, 100, 1
    )
    :
      discard
    check ih.settled == ih.lineCount
    checkMatchesFullParse(buffer, segs, SourceLanguage.langMarkdown)

  test "a closing fence that ends an open string in the next chunk":
    # The fence ends the docstring; a chunk resuming inside the block must
    # stop the docstring there exactly as the full parse does.
    var buffer = rustLines(2 * ChunkSize + 50)
    var (ih, segs) = parseFullIncremental(buffer, SourceLanguage.langMarkdown)
    buffer[ChunkSize - 2] = "```python"
    buffer[ChunkSize - 1] = "x = \"\"\"doc"
    buffer[ChunkSize] = "continued"
    buffer[ChunkSize + 1] = "  ```"
    buffer[ChunkSize + 2] = "# after"
    let getLine = proc(i: int): string =
      buffer[i]
    buffer[0] = "paragraph 0 edited"
    while reparseAndDraw(
      buffer.len, getLine, ih, segs, 0, @[], SourceLanguage.langMarkdown, 0, 100, 1
    )
    :
      discard
    check ih.settled == ih.lineCount
    checkMatchesFullParse(buffer, segs, SourceLanguage.langMarkdown)

  test "a restart does not converge inside the discarded flight's window":
    # Regression (found by the budgeted fuzz): a restart inherited the
    # ORIGINAL tail while the discarded flight had refreshed the cached
    # states up to its frontier. The convergence guard was lost on resume
    # calls, so the flight converged inside that window and spliced the
    # ORIGINAL (pre-edit) segments — here an unclosed Nim triple-quoted
    # string was colored as code below the convergence point.
    var buffer = rustLines(250)
    var (ih, segs) = parseFullIncremental(buffer, SourceLanguage.langNim)
    buffer[130] = "const greeting = \"\"\""
    let getLine = proc(i: int): string =
      buffer[i]
    # Start a flight at the string and leave it in flight.
    check reparseAndDraw(
      buffer.len, getLine, ih, segs, 130, @[], SourceLanguage.langNim, 0, 1, 1
    )
    # A second edit restarts the flight from above.
    buffer[8] = buffer[8].substr(0, 5) & "|" & buffer[8].substr(6)
    discard reparseAndDraw(
      buffer.len, getLine, ih, segs, 8, @[], SourceLanguage.langNim, 0, 37, 2
    )
    while reparseAndDraw(
      buffer.len, getLine, ih, segs, 8, @[], SourceLanguage.langNim, 0, 37, 2
    )
    :
      discard
    check ih.settled == ih.lineCount
    checkMatchesFullParse(buffer, segs, SourceLanguage.langNim)

suite "Highlight - Nim Incremental Comment/String":
  test "insert comment in Nim source":
    var buffer = @[
      "import std/os", "", "type", "  Foo = object", "    name: string",
      "    value: int", "", "proc bar(f: Foo): string =", "  result = f.name",
    ]

    let (seg0, ls0) = initHighlightIncremental(
      buffer, 0, buffer.high, TokenizerState(), @[], SourceLanguage.langNim
    )
    var segs = seg0
    var ih = parsedCache(ls0)
    checkMatchesFullParse(buffer, segs, SourceLanguage.langNim)

    # Insert comment before proc bar
    buffer.insert("# Helper function", 7)
    reparseAndDraw(
      buffer.len,
      proc(i: int): string =
        buffer[i],
      ih,
      segs,
      7,
      @[],
      SourceLanguage.langNim,
    )
    checkMatchesFullParse(buffer, segs, SourceLanguage.langNim)

  test "multiline string then insert comment":
    var buffer = @["let s = \"\"\"", "hello", "world", "\"\"\"", "echo s"]

    let (seg0, ls0) = initHighlightIncremental(
      buffer, 0, buffer.high, TokenizerState(), @[], SourceLanguage.langNim
    )
    var segs = seg0
    var ih = parsedCache(ls0)
    checkMatchesFullParse(buffer, segs, SourceLanguage.langNim)

    # Insert comment after the multiline string
    buffer.insert("# done", 5)
    reparseAndDraw(
      buffer.len,
      proc(i: int): string =
        buffer[i],
      ih,
      segs,
      5,
      @[],
      SourceLanguage.langNim,
    )
    checkMatchesFullParse(buffer, segs, SourceLanguage.langNim)

  test "simulate typing comment char by char":
    var buffer = @["import std/os", "", "proc main() =", "  echo \"hello\""]

    let (seg0, ls0) = initHighlightIncremental(
      buffer, 0, buffer.high, TokenizerState(), @[], SourceLanguage.langNim
    )
    var segs = seg0
    var ih = parsedCache(ls0)
    checkMatchesFullParse(buffer, segs, SourceLanguage.langNim)

    # Insert empty line at 3
    buffer.insert("", 3)
    reparseAndDraw(
      buffer.len,
      proc(i: int): string =
        buffer[i],
      ih,
      segs,
      3,
      @[],
      SourceLanguage.langNim,
    )
    checkMatchesFullParse(buffer, segs, SourceLanguage.langNim)

    # Type '#'
    buffer[3] = "#"
    reparseAndDraw(
      buffer.len,
      proc(i: int): string =
        buffer[i],
      ih,
      segs,
      3,
      @[],
      SourceLanguage.langNim,
    )
    checkMatchesFullParse(buffer, segs, SourceLanguage.langNim)

    # Type '# comment'
    buffer[3] = "# comment"
    reparseAndDraw(
      buffer.len,
      proc(i: int): string =
        buffer[i],
      ih,
      segs,
      3,
      @[],
      SourceLanguage.langNim,
    )
    checkMatchesFullParse(buffer, segs, SourceLanguage.langNim)

  test "odd hash runs inside a ##[ doc comment nest positionally":
    # Pins the doc-comment nesting semantics (review finding): the `##[`
    # marker is matched at any offset, so an odd run like `###[` opens a
    # nested level — the comment closes at the SECOND `]##`, exactly as the
    # real Nim lexer behaves. The pre-budget lexHash consumed `##` in pairs
    # and skipped odd runs; the positional behavior is intentional.
    var buffer =
      @["##[ outer doc", "  ###[ odd run", "]##", "let tail = 1", "]##", "let real = 2"]

    let (seg0, _) = initHighlightIncremental(
      buffer, 0, buffer.high, TokenizerState(), @[], SourceLanguage.langNim
    )
    checkMatchesFullParse(buffer, seg0, SourceLanguage.langNim)

    let incrResult = Highlight(colorSegments: seg0)
    # One level deep from the odd run: the first `]##` does not close.
    check incrResult.getColorPair(3, 4) == EditorColorPairIndex.docLongComment
    # The second `]##` closes; the code below is code again.
    check incrResult.getColorPair(5, 4) != EditorColorPairIndex.docLongComment

  test "even hash runs inside a ##[ doc comment nest once":
    # Even runs (`####[`) must open exactly one nested level too: the
    # positional scan matches the marker at the last two hashes, matching the
    # old pair-consuming lexHash's depth. Pin the parity so a future refactor
    # cannot flip it.
    var buffer = @[
      "##[ outer doc", "  ####[ even run", "]##", "let tail = 1", "]##", "let real = 2"
    ]

    let (seg0, _) = initHighlightIncremental(
      buffer, 0, buffer.high, TokenizerState(), @[], SourceLanguage.langNim
    )
    checkMatchesFullParse(buffer, seg0, SourceLanguage.langNim)

    let incrResult = Highlight(colorSegments: seg0)
    check incrResult.getColorPair(3, 4) == EditorColorPairIndex.docLongComment
    check incrResult.getColorPair(5, 4) != EditorColorPairIndex.docLongComment

suite "Highlight - Block Comment Multiline State":
  test "C: insert after multiline block comment":
    var buffer = @["int x = 1;", "/* this is", "   a comment", "*/", "int y = 2;"]

    let (seg0, ls0) = initHighlightIncremental(
      buffer, 0, buffer.high, TokenizerState(), @[], SourceLanguage.langC
    )
    var segs = seg0
    var ih = parsedCache(ls0)

    buffer.insert("int z = 3;", 5)
    reparseAndDraw(
      buffer.len,
      proc(i: int): string =
        buffer[i],
      ih,
      segs,
      5,
      @[],
      SourceLanguage.langC,
    )
    checkMatchesFullParse(buffer, segs, SourceLanguage.langC)

  test "Rust: insert after multiline block comment":
    var buffer = @["fn main() {", "/* block", "   comment */", "let x = 1;", "}"]

    let (seg0, ls0) = initHighlightIncremental(
      buffer, 0, buffer.high, TokenizerState(), @[], SourceLanguage.langRust
    )
    var segs = seg0
    var ih = parsedCache(ls0)

    buffer.insert("let z = 2;", 4)
    reparseAndDraw(
      buffer.len,
      proc(i: int): string =
        buffer[i],
      ih,
      segs,
      4,
      @[],
      SourceLanguage.langRust,
    )
    checkMatchesFullParse(buffer, segs, SourceLanguage.langRust)

  test "JavaScript: insert after multiline block comment":
    var buffer = @["let x = 1;", "/* block", "   comment */", "let y = 2;"]

    let (seg0, ls0) = initHighlightIncremental(
      buffer, 0, buffer.high, TokenizerState(), @[], SourceLanguage.langJavaScript
    )
    var segs = seg0
    var ih = parsedCache(ls0)

    buffer.insert("let z = 3;", 4)
    reparseAndDraw(
      buffer.len,
      proc(i: int): string =
        buffer[i],
      ih,
      segs,
      4,
      @[],
      SourceLanguage.langJavaScript,
    )
    checkMatchesFullParse(buffer, segs, SourceLanguage.langJavaScript)

  test "TypeScript: insert after multiline block comment":
    var buffer =
      @["let x: number = 1;", "/* block", "   comment */", "let y: number = 2;"]

    let (seg0, ls0) = initHighlightIncremental(
      buffer, 0, buffer.high, TokenizerState(), @[], SourceLanguage.langTypeScript
    )
    var segs = seg0
    var ih = parsedCache(ls0)

    buffer.insert("let z: number = 3;", 4)
    reparseAndDraw(
      buffer.len,
      proc(i: int): string =
        buffer[i],
      ih,
      segs,
      4,
      @[],
      SourceLanguage.langTypeScript,
    )
    checkMatchesFullParse(buffer, segs, SourceLanguage.langTypeScript)

  test "Haskell: insert after multiline block comment":
    var buffer =
      @["module Main where", "{- block", "   comment -}", "main = putStrLn \"hello\""]

    let (seg0, ls0) = initHighlightIncremental(
      buffer, 0, buffer.high, TokenizerState(), @[], SourceLanguage.langHaskell
    )
    var segs = seg0
    var ih = parsedCache(ls0)

    buffer.insert("foo = 1", 4)
    reparseAndDraw(
      buffer.len,
      proc(i: int): string =
        buffer[i],
      ih,
      segs,
      4,
      @[],
      SourceLanguage.langHaskell,
    )
    checkMatchesFullParse(buffer, segs, SourceLanguage.langHaskell)

  test "TOML: insert after multiline string":
    var buffer = @["name = \"\"\"", "hello", "world\"\"\"", "value = 42"]

    let (seg0, ls0) = initHighlightIncremental(
      buffer, 0, buffer.high, TokenizerState(), @[], SourceLanguage.langToml
    )
    var segs = seg0
    var ih = parsedCache(ls0)

    buffer.insert("other = 1", 4)
    reparseAndDraw(
      buffer.len,
      proc(i: int): string =
        buffer[i],
      ih,
      segs,
      4,
      @[],
      SourceLanguage.langToml,
    )
    checkMatchesFullParse(buffer, segs, SourceLanguage.langToml)

proc loadProgressiveScalarFixture(filename: string, scalarLines = 1200): TextBuffer =
  ## A YAML file whose block scalar spans continueHighlight's
  ## ChunkSize=1000 chunk boundary, so the progressive load resumes inside it
  ## (the stored boundary state at the chunk edge is gtLongStringLit).
  result = newTextBuffer()
  let path = getTempDir() / filename
  defer:
    removeFile(path)
  var content = "top: value\nscalar: |\n"
  for i in 0 ..< scalarLines:
    content.add("  block scalar line " & $i & "\n")
  content.add("after: tail\n")
  writeFile(path, content)
  discard result.loadFile(path)

suite "Highlight - YAML internal chunk boundary handoff":
  # advanceParse parses in ChunkSize=100 chunks and feeds each
  # chunk's final tokenizer state to the next chunk. A multi-line construct
  # crossing that internal boundary must highlight exactly as a full parse:
  # the tokenizer must not park gtOther at the chunk buffer's NUL while still
  # inside the construct. Regression tests for the chunk-handoff state loss
  # (fuzz cannot see this class: its buffers stay far below 100 lines).
  proc checkIncrementalMatchesFull(
      original: seq[string], editRow: int, insertLine = false
  ) =
    var buffer = original
    let (seg0, ls0) = initHighlightIncremental(
      buffer, 0, buffer.high, TokenizerState(), @[], SourceLanguage.langYaml
    )
    var segs = seg0
    var ih = parsedCache(ls0)

    ih.reuseNothingFrom(editRow)
    if insertLine:
      buffer.insert("inserted: line", editRow)
    else:
      buffer[editRow] = buffer[editRow] & "x"
    reparseAndDraw(
      buffer.len,
      proc(i: int): string =
        buffer[i],
      ih,
      segs,
      editRow,
      @[],
      SourceLanguage.langYaml,
    )

    checkMatchesFullParse(buffer, segs, SourceLanguage.langYaml)

  test "double-quoted string crossing the chunk boundary":
    var buffer = @["multi: \"first line of string"]
    for i in 0 ..< 150:
      buffer.add("  still inside the string " & $i)
    buffer.add("  the end\"")
    buffer.add("afterkey: plainvalue")
    checkIncrementalMatchesFull(buffer, 2)

  test "single-quoted string crossing the chunk boundary":
    var buffer = @["multi: 'first line of string"]
    for i in 0 ..< 150:
      buffer.add("  still inside the string " & $i)
    buffer.add("  the end'")
    buffer.add("afterkey: plainvalue")
    checkIncrementalMatchesFull(buffer, 2)

  test "block scalar crossing the chunk boundary":
    var buffer = @["top: value", "long: |"]
    for i in 0 ..< 160:
      buffer.add("  scalar content " & $i)
    buffer.add("after: tail")
    for i in 0 ..< 20:
      buffer.add("k" & $i & ": v" & $i)
    checkIncrementalMatchesFull(buffer, 3)

  test "block scalar header as the chunk's last line":
    # The header (`block: |`) lands exactly on a 100-line chunk's last line,
    # so the boundary state is the pending-header gtCommand — which a fresh
    # chunk cannot resume; the handoff must rewind past it.
    var buffer: seq[string]
    for i in 0 ..< 99:
      buffer.add("key" & $i & ": value" & $i)
    buffer.add("block: |")
    for i in 0 ..< 30:
      buffer.add("  scalar content " & $i)
    buffer.add("after: tail")
    checkIncrementalMatchesFull(buffer, 0)

  test "block scalar header flipped mid-chunk, blank line at the boundary":
    # The header is not the chunk's last line, so its trailing newline flips
    # the state to gtLongStringLit inside the chunk; the blank line after it
    # starts the scalar (persisting `blockScalarActive`) and is then cut by
    # the chunk end. The next chunk must resume the scalar from the
    # persisted context, not fall back to plain parsing.
    var buffer: seq[string]
    for i in 0 ..< 98:
      buffer.add("key" & $i & ": value" & $i)
    buffer.add("block: |")
    buffer.add("") # the chunk [0..99] ends here, one row past the header
    for i in 0 ..< 30:
      buffer.add("  scalar content " & $i)
    buffer.add("after: tail")
    checkIncrementalMatchesFull(buffer, 0)

  test "block scalar first content line at the chunk boundary":
    # The header's newline is inside the chunk, so the flip happens
    # mid-chunk; the very first content line then starts the scalar and is
    # cut by the chunk end. The next chunk resumes the scalar mid-flight
    # from the persisted context.
    var buffer: seq[string]
    for i in 0 ..< 98:
      buffer.add("key" & $i & ": value" & $i)
    buffer.add("block: |")
    buffer.add("  first scalar content") # the chunk [0..99] ends here
    for i in 0 ..< 29:
      buffer.add("  more scalar content " & $i)
    buffer.add("after: tail")
    checkIncrementalMatchesFull(buffer, 0)

  test "alone block scalar header at an internal chunk boundary":
    # The alone header takes its indentation from the parent line above it.
    # When the header becomes a chunk's first line, the parent search runs off
    # the chunk's top; the state must supply the parent, or the header would
    # be top level and swallow the following keys.
    var buffer: seq[string]
    for i in 0 ..< 100:
      buffer.add("key" & $i & ": value" & $i)
    buffer.add("  parent:")
    buffer.add("    |")
    buffer.add("      folded content one")
    buffer.add("      folded content two")
    buffer.add("  next: outside")
    checkIncrementalMatchesFull(buffer, 4, insertLine = true)

  proc paddedTo(rows: int, tail: openArray[string]): seq[string] =
    ## `tail` placed so that its first line lands on row `rows`.
    for i in 0 ..< rows:
      result.add("key" & $i & ": value")
    result.add(tail)

  test "blank line and alone header on either side of the chunk boundary":
    checkIncrementalMatchesFull(
      paddedTo(ChunkSize - 1, ["", ">", "f: 1", "g: 2"]), 1, insertLine = true
    )

  test "alone header on the chunk boundary right after a block scalar":
    # The chunk ends inside the scalar, which the header then ends; its parent
    # is the scalar's last line, above the chunk.
    checkIncrementalMatchesFull(
      paddedTo(ChunkSize - 3, ["a: |", "  x", ">", "f: 1"]), 1, insertLine = true
    )
    checkIncrementalMatchesFull(
      paddedTo(ChunkSize - 3, ["a: |", "", ">", "f: 1"]), 1, insertLine = true
    )

  test "alone header after a document marker across the chunk boundary":
    # `---` above forces top level, so the header's scalar takes `f: 1`.
    checkIncrementalMatchesFull(
      paddedTo(ChunkSize - 1, ["---", ">", "f: 1"]), 1, insertLine = true
    )

  test "a chunk starting on a bare CR line stays in the block scalar":
    checkIncrementalMatchesFull(
      paddedTo(ChunkSize - 3, ["a: |", "  x", "\r  y", "  z", "b: 1"]),
      1,
      insertLine = true,
    )

  test "a block scalar ending at a header on the chunk's last line":
    # The handoff moves back past the scalar instead of landing on the boundary
    # the finished scalar crossed.
    checkIncrementalMatchesFull(
      paddedTo(ChunkSize - 3, ["  k: |", "  k: |", "  k: |", "  l: 1"]),
      1,
      insertLine = true,
    )

  test "an indent edit reaches an alone header across a blank run":
    # No line count change, so the parse could stop early: the lines in between
    # are blank and only the state says that the header's parent changed.
    var lines = @["a: 1"]
    for i in 0 ..< ChunkSize * 2:
      lines.add("")
    lines.add(">")
    lines.add("  f: 1")
    var (segs, ls) = initHighlightIncremental(
      lines, 0, lines.high, TokenizerState(), @[], SourceLanguage.langYaml
    )
    var ih = parsedCache(ls)
    lines[0] = "    a: 1"
    reparseAndDraw(
      lines.len,
      proc(i: int): string =
        lines[i],
      ih,
      segs,
      0,
      @[],
      SourceLanguage.langYaml,
    )
    checkMatchesFullParse(lines, segs, SourceLanguage.langYaml)

  test "blank line inside a block scalar at the chunk boundary":
    # A chunk cut at a blank line inside the scalar must not end the scalar:
    # the blank line's indentation is unknowable until the next real line.
    var buffer = @["long: |"]
    for i in 0 ..< 98:
      buffer.add("  scalar content " & $i)
    buffer.add("") # the blank line lands at the 100-line chunk boundary
    for i in 0 ..< 30:
      buffer.add("  more content " & $i)
    buffer.add("after: tail")
    checkIncrementalMatchesFull(buffer, 1)

  test "progressive initial load resumes a block scalar across chunks":
    # continueHighlight (ChunkSize=1000) must resume when the stored
    # boundary state sits inside a block scalar: opening a large YAML file
    # must highlight it exactly as a full parse, no edits required.
    var buf = loadProgressiveScalarFixture("moe_test_yaml_progressive_scalar.yaml")

    while buf.continueHighlight(1000):
      discard
    check not buf.highlightLeft

    var lines = newSeq[string](buf.len)
    for i in 0 ..< buf.len:
      lines[i] = buf.getLine(i)
    checkMatchesFullParse(lines, buf.drawnSegments, SourceLanguage.langYaml)

  test "progressive load advances a chunk-spanning block scalar linearly":
    # A chunk-spanning block scalar used to force a rewind to its header
    # every tick, re-parsing the whole prefix each time (quadratic total).
    # The scalar is now resumable across chunk boundaries, so the load
    # advances by a clean ChunkSize per tick — linear total.
    var buf = loadProgressiveScalarFixture(
      "moe_test_yaml_progressive_geometric.yaml", scalarLines = 10_000
    )

    var ticks = 0
    var maxLines = 0
    var consumed = 0
    while buf.highlightLeft:
      discard buf.continueHighlight(1000, consumed)
      inc ticks
      maxLines = max(maxLines, consumed)
    check not buf.highlightLeft
    # loadFile already parsed the first chunk; the remaining 9k scalar lines
    # advance one ChunkSize per tick plus the trailing tail chunk — no
    # rewinds.
    check ticks == 10
    check maxLines <= 1000

  test "budgeted progressive load crosses a long blank run in budget-sized steps":
    # Regression: each tick rewound over every blank line, so the load was
    # quadratic in the run's length and overran the tick's budget.
    const Budget = 1000
    let path = getTempDir() / "moe_test_yaml_progressive_blank_run.yaml"
    defer:
      removeFile(path)
    var content = ""
    for i in 0 ..< 1500:
      content.add("key" & $i & ": value\n")
    content.add("\n".repeat(20_000))
    content.add("after: tail\n")
    writeFile(path, content)
    var buf = newTextBuffer()
    discard buf.loadFile(path)

    var parsed = 0
    var maxParsed = 0
    while buf.continueHighlight(Budget, parsed):
      maxParsed = max(maxParsed, parsed)
    check maxParsed <= Budget
    check not buf.highlightLeft

    var lines = newSeq[string](buf.len)
    for i in 0 ..< buf.len:
      lines[i] = buf.getLine(i)
    checkMatchesFullParse(lines, buf.drawnSegments, SourceLanguage.langYaml)

  test "edit during progressive load does not duplicate cached rows":
    var buf = newTextBuffer()
    let path = getTempDir() / "moe_test_yaml_edit_during_load.yaml"
    defer:
      removeFile(path)
    var content = ""
    for i in 0 ..< 2500:
      content.add("key" & $i & ": value" & $i & "\n")
    writeFile(path, content)
    discard buf.loadFile(path)
    check buf.highlightLeft

    # Edit while the progressive load is still behind.
    discard buf.beginTransaction()
    discard buf.deleteLine(5)
    discard buf.insert(5, "edited: line")
    discard buf.commitTransaction()
    buf.updateHighlight()

    while buf.continueHighlight(1000):
      discard

    check not buf.highlightLeft
    check buf.incrementalHighlight.lineStates.len == buf.len
    checkMatchesFullParse(buf.lines.toSeq, buf.drawnSegments, SourceLanguage.langYaml)

suite "Highlight - a lexer that stops early":
  # The states must still be one per line: the drivers index into them by
  # position.

  test "interior NUL pads lineStates to one per line":
    let bufferStr = "key: a\0b\nsecond: x\nthird: y"
    let (_, lineStates) = initHighlightIncrementalFromStr(
      bufferStr, 0, 2, TokenizerState(), @[], SourceLanguage.langYaml
    )
    check lineStates.len == 3

  test "markdown early stop pads every row with a resumable state":
    # Regression: the boundary normalization used to fire only for a
    # single-row pad; every padded row must be resumable or the next chunk
    # mis-lexes markdown line-start tokens (`---`, `#`).
    let bufferStr = "text a\0b\nplain body\nmore text\neven more"
    let (_, lineStates) = initHighlightIncrementalFromStr(
      bufferStr, 0, 3, TokenizerState(), @[], SourceLanguage.langMarkdown
    )
    check lineStates.len == 4
    const Resumable = {
      gtWhitespace, gtDocLongComment, gtLongStringLit, gtLongComment, gtStringLit,
      gtCData,
    }
    for state in lineStates:
      check state.state in Resumable

  test "a chunk entered below a block scalar's header colors its lines":
    # Starting on a newline in `gtCommand`, the lexer once ended at once.
    let (segments, lineStates) = initHighlightIncrementalFromStr(
      "\n  content\nafter: x",
      100,
      102,
      TokenizerState(state: gtCommand),
      @[],
      SourceLanguage.langYaml,
    )
    check lineStates.len == 3
    check segments.len > 0

suite "Highlight - inside a token over many lines":
  proc cacheOf(lines: seq[string], language: SourceLanguage): IncrementalHighlight =
    parsedCache(lines, language)

  proc edit(
      lines: seq[string],
      incr: var IncrementalHighlight,
      row: int,
      language: SourceLanguage,
  ): int =
    ## The lines a re-parse for an edit of `row` reads.
    let getLine = proc(i: int): string =
      lines[i]
    incr.noteWrite(row .. row, lines.len)
    check not incr.advanceParse(lines.len, getLine, language, 0, 0, result)

  test "a parse starts at most a chunk above any line":
    var lines = newSeqWith(1000, "text")
    lines[3] = "\"\"\""
    let incr = cacheOf(lines, SourceLanguage.langPython)
    for line in 0 ..< lines.len:
      check line - incr.resumePoint(line, line, line).get.line <= ChunkSize

  test "an edit re-parses the lines around it, not the token":
    for (language, open) in {
      SourceLanguage.langPython: "\"\"\"",
      SourceLanguage.langC: "/*",
      SourceLanguage.langNim: "#[",
      SourceLanguage.langBash: "cat <<EOF",
    }:
      var lines = newSeqWith(3000, "text")
      lines[3] = open
      var incr = cacheOf(lines, language)
      for row in [1540, 1599, 1600, 1601]:
        lines[row] = "other"
        check lines.edit(incr, row, language) <= 3 * ChunkSize
      checkMatchesFullParse(
        lines,
        incr.drawnSegments(
          lines.len,
          proc(i: int): string =
            lines[i],
          @[],
          language,
        ),
        language,
      )

  test "a state inside a nested comment is not taken for the one at its end":
    # The edit opens a comment around the one at row 160. Every state of rows
    # 200 to 229 held the depth past row 230, which is what they have now.
    var lines = newSeqWith(400, "text")
    lines[160] = "/*"
    lines[230] = "/*"
    lines[350] = "*/"
    lines[351] = "*/"
    lines[352] = "fn f() {}"
    var incr = cacheOf(lines, SourceLanguage.langRust)
    lines[113] = "/*"
    discard lines.edit(incr, 113, SourceLanguage.langRust)
    checkMatchesFullParse(
      lines,
      incr.drawnSegments(
        lines.len,
        proc(i: int): string =
          lines[i],
        @[],
        SourceLanguage.langRust,
      ),
      SourceLanguage.langRust,
    )

suite "Highlight - JS/TS String Line Bounding":
  # JS/TS string tokens (and the isKey lookahead) must not cross a newline:
  # a line's tokens may depend only on the tokenizer state at the line's
  # start, never on later lines, or incremental re-parsing (which resumes
  # from per-line states) diverges from a full reparse.
  proc runEditBelow(
      lang: SourceLanguage, buffer0: seq[string], editRow: int, newLine: string
  ) =
    var buffer = buffer0
    let (seg0, ls0) =
      initHighlightIncremental(buffer, 0, buffer.high, TokenizerState(), @[], lang)
    var segs = seg0
    var ih = parsedCache(ls0)
    buffer[editRow] = newLine
    reparseAndDraw(
      buffer.len,
      proc(i: int): string =
        buffer[i],
      ih,
      segs,
      editRow,
      @[],
      lang,
    )
    checkMatchesFullParse(buffer, segs, lang)

  proc runColonBelowString(lang: SourceLanguage) =
    # Fuzz seed 180608 shape: an unterminated string on row 0 with a closing
    # quote + colon appearing rows below. A newline-crossing isKey lookahead
    # made row 0 gtKey in a full reparse, while the incremental pass (which
    # never re-tokenizes row 0 for an edit on row 4) kept gtStringLit.
    var buffer = @["s = \"abc", "1", "2", "3", "q\" 1"]
    let (seg0, ls0) =
      initHighlightIncremental(buffer, 0, buffer.high, TokenizerState(), @[], lang)
    var segs = seg0
    var ih = parsedCache(ls0)
    # Introduce the colon after the closing quote on row 4
    buffer[4] = "q\": 1"
    reparseAndDraw(
      buffer.len,
      proc(i: int): string =
        buffer[i],
      ih,
      segs,
      4,
      @[],
      lang,
    )
    checkMatchesFullParse(buffer, segs, lang)
    # Row 0's string must stay a string: its color may not depend on row 4.
    check Highlight(colorSegments: segs).getColorPair(0, 4) ==
      EditorColorPairIndex.stringLit

  test "JS: escaped newline ends the string at EOL (edit below the margin)":
    # `"a\` once continued onto the next line; the continuation line's state
    # was captured as plain code, so an edit 3+ lines below (outside
    # the parse's 2-line backward margin) resumed the
    # continuation line fresh and diverged from a full reparse.
    runEditBelow(
      SourceLanguage.langJavaScript,
      @["x = \"a\\", "b\" + 1", "foo()", "bar()"],
      3,
      "bar(1)",
    )

  test "JS: escaped-newline chain longer than the backward margin":
    runEditBelow(
      SourceLanguage.langJavaScript,
      @["x = \"a\\", "b\\", "c\\", "d\" + 1"],
      3,
      "d\" + 11",
    )

  test "TS: escaped newline ends the string at EOL (edit below the margin)":
    runEditBelow(
      SourceLanguage.langTypeScript,
      @["x = \"a\\", "b\" + 1", "foo()", "bar()"],
      3,
      "bar(1)",
    )

  test "TS: escaped-newline chain longer than the backward margin":
    runEditBelow(
      SourceLanguage.langTypeScript,
      @["x = \"a\\", "b\\", "c\\", "d\" + 1"],
      3,
      "d\" + 11",
    )

  test "JS: isKey lookahead must not see a colon on a later line":
    runColonBelowString(SourceLanguage.langJavaScript)

  test "TS: isKey lookahead must not see a colon on a later line":
    runColonBelowString(SourceLanguage.langTypeScript)

suite "Highlight - detectLanguage with [Filetype.Extension]":
  teardown:
    setFiletypeExtensions(initTable[string, string]())

  test "A mapped extension takes the configured language":
    setFiletypeExtensions({"foo": "java", "h": "cpp"}.toTable)
    check detectLanguage("/src/a.foo") == SourceLanguage.langJava
    check detectLanguage("a.h") == SourceLanguage.langCpp

  test "none maps an extension to plain text":
    setFiletypeExtensions({"c": "none"}.toTable)
    check detectLanguage("a.c") == SourceLanguage.langNone

  test "Unknown names are skipped":
    setFiletypeExtensions({"c": "nosuchlang"}.toTable)
    check detectLanguage("a.c") == SourceLanguage.langC

  test "Extensions match case-sensitively":
    setFiletypeExtensions({"foo": "java"}.toTable)
    check detectLanguage("a.FOO") == SourceLanguage.langNone

  test "File name rules still win over the mapping":
    setFiletypeExtensions({"prod": "yaml"}.toTable)
    check detectLanguage("Dockerfile.prod") == SourceLanguage.langDockerfile

  test "Installing a new mapping drops the old one":
    setFiletypeExtensions({"foo": "java"}.toTable)
    setFiletypeExtensions({"bar": "nim"}.toTable)
    check detectLanguage("a.foo") == SourceLanguage.langNone
    check detectLanguage("a.bar") == SourceLanguage.langNim

suite "Highlight - detectLanguage":
  # Check basename for special files (no extension)
  test "detectLanguage for COMMIT_EDITMSG":
    check detectLanguage("COMMIT_EDITMSG") == SourceLanguage.langCommitEditMsg

  test "detectLanguage for COMMIT_EDITMSG with path":
    check detectLanguage("/repo/.git/COMMIT_EDITMSG") == SourceLanguage.langCommitEditMsg

  test "detectLanguage for git-rebase-todo":
    check detectLanguage("git-rebase-todo") == SourceLanguage.langGitRebaseTodo

  test "detectLanguage for git-rebase-todo with path":
    check detectLanguage("/repo/.git/rebase-merge/git-rebase-todo") ==
      SourceLanguage.langGitRebaseTodo

  test "detectLanguage for .gitignore":
    check detectLanguage(".gitignore") == SourceLanguage.langGitignore

  test "detectLanguage for .gitignore with path":
    check detectLanguage("/repo/.gitignore") == SourceLanguage.langGitignore

  test "detectLanguage for nimble.lock":
    check detectLanguage("nimble.lock") == SourceLanguage.langJson
    check detectLanguage("/repo/nimble.lock") == SourceLanguage.langJson

  test "detectLanguage for hyprland.conf":
    check detectLanguage("hyprland.conf") == SourceLanguage.langHyprland
    check detectLanguage("/home/user/.config/hypr/hyprland.conf") ==
      SourceLanguage.langHyprland

  test "detectLanguage for bash startup files":
    for name in [
      ".bashrc", ".bash_profile", "bash_profile", ".bash_login", ".bash_logout",
      ".bash_aliases", ".profile",
    ]:
      check detectLanguage(name) == SourceLanguage.langBash
      check detectLanguage("/home/user/" & name) == SourceLanguage.langBash

  test "detectLanguage for zsh startup files":
    for name in [".zshrc", ".zprofile", "zprofile", ".zshenv", ".zlogin", ".zlogout"]:
      check detectLanguage(name) == SourceLanguage.langZsh
      check detectLanguage("/home/user/" & name) == SourceLanguage.langZsh

  test "detectLanguage for Dockerfile variants":
    for name in ["Dockerfile", "Dockerfile.prod", "Dockerfile.dev"]:
      check detectLanguage(name) == SourceLanguage.langDockerfile
      check detectLanguage("/repo/" & name) == SourceLanguage.langDockerfile

  test "detectLanguage for vimrc files":
    for name in [
      ".vimrc", "_vimrc", "vimrc", ".gvimrc", "_gvimrc", "gvimrc", ".exrc", "_exrc",
      ".nvimrc",
    ]:
      check detectLanguage(name) == SourceLanguage.langVim
      check detectLanguage("/home/user/" & name) == SourceLanguage.langVim

  # Check file extensions
  test "detectLanguage for Astro":
    check detectLanguage("page.astro") == SourceLanguage.langAstro

  test "detectLanguage for C":
    for ext in [".c", ".dox", ".h", ".i"]:
      check detectLanguage("test" & ext) == SourceLanguage.langC

  test "detectLanguage for C++":
    for ext in [
      ".C", ".CPP", ".H", ".HPP", ".c++", ".cc", ".cp", ".cpp", ".cxx", ".h++", ".hh",
      ".hp", ".hpp", ".hxx", ".ii", ".tcc",
    ]:
      check detectLanguage("test" & ext) == SourceLanguage.langCpp

  test "detectLanguage is case-sensitive for C and C++":
    check detectLanguage("test.c") == SourceLanguage.langC
    check detectLanguage("test.C") == SourceLanguage.langCpp
    check detectLanguage("test.h") == SourceLanguage.langC
    check detectLanguage("test.H") == SourceLanguage.langCpp

  test "detectLanguage for C#":
    check detectLanguage("test.cs") == SourceLanguage.langCsharp

  test "detectLanguage for .dockerfile":
    check detectLanguage("app.dockerfile") == SourceLanguage.langDockerfile

  test "detectLanguage for Go":
    check detectLanguage("main.go") == SourceLanguage.langGo

  test "detectLanguage for Haskell":
    for ext in [".cabal", ".hs"]:
      check detectLanguage("test" & ext) == SourceLanguage.langHaskell

  test "detectLanguage for HTML":
    check detectLanguage("index.html") == SourceLanguage.langHtml

  test "detectLanguage for Java":
    check detectLanguage("Main.java") == SourceLanguage.langJava

  test "detectLanguage for JavaScript":
    check detectLanguage("test.js") == SourceLanguage.langJavaScript

  test "detectLanguage for JSX":
    check detectLanguage("App.jsx") == SourceLanguage.langJsx

  test "detectLanguage for TypeScript":
    check detectLanguage("test.ts") == SourceLanguage.langTypeScript

  test "detectLanguage for TSX":
    check detectLanguage("App.tsx") == SourceLanguage.langTsx

  test "detectLanguage for Markdown":
    check detectLanguage("test.markdown") == SourceLanguage.langMarkdown
    check detectLanguage("test.md") == SourceLanguage.langMarkdown

  test "detectLanguage for R Markdown":
    check detectLanguage("test.Rmd") == SourceLanguage.langMarkdown
    check detectLanguage("test.rmd") == SourceLanguage.langMarkdown

  test "detectLanguage for Nim":
    for ext in [".nim", ".nimble", ".nims"]:
      check detectLanguage("test" & ext) == SourceLanguage.langNim

  test "detectLanguage for Nim with path":
    for ext in [".nim", ".nimble", ".nims"]:
      check detectLanguage("/path/to/test" & ext) == SourceLanguage.langNim

  test "detectLanguage for Python":
    for ext in [".py", ".pyw", ".pyx"]:
      check detectLanguage("test" & ext) == SourceLanguage.langPython

  test "detectLanguage for Rust":
    check detectLanguage("test.rs") == SourceLanguage.langRust

  test "detectLanguage for Bash":
    for ext in [".bash", ".sh"]:
      check detectLanguage("script" & ext) == SourceLanguage.langBash

  test "detectLanguage for Fish":
    check detectLanguage("config.fish") == SourceLanguage.langFish

  test "detectLanguage for Zsh":
    check detectLanguage("script.zsh") == SourceLanguage.langZsh
    check detectLanguage("custom.zshrc") == SourceLanguage.langZsh
    check detectLanguage("env.zshenv") == SourceLanguage.langZsh
    check detectLanguage("login.zlogin") == SourceLanguage.langZsh
    check detectLanguage("logout.zlogout") == SourceLanguage.langZsh
    check detectLanguage("profile.zprofile") == SourceLanguage.langZsh

  test "detectLanguage for Tcl":
    check detectLanguage("script.tcl") == SourceLanguage.langTcl
    check detectLanguage("gui.tk") == SourceLanguage.langTcl
    check detectLanguage("class.itcl") == SourceLanguage.langTcl
    check detectLanguage("widget.itk") == SourceLanguage.langTcl

  test "detectLanguage for CSS and SCSS":
    check detectLanguage("style.css") == SourceLanguage.langCss
    check detectLanguage("main.scss") == SourceLanguage.langScss
    check detectLanguage("legacy.less") == SourceLanguage.langNone

  test "detectLanguage for TOML":
    check detectLanguage("config.toml") == SourceLanguage.langToml

  test "detectLanguage for YAML":
    for ext in [".cff", ".yaml", ".yml"]:
      check detectLanguage("test" & ext) == SourceLanguage.langYaml

  test "detectLanguage for JSON":
    check detectLanguage("data.json") == SourceLanguage.langJson

  test "detectLanguage for JSONC":
    check detectLanguage("settings.jsonc") == SourceLanguage.langJsonc

  test "detectLanguage for LaTeX":
    check detectLanguage("main.tex") == SourceLanguage.langLatex
    check detectLanguage("custom.sty") == SourceLanguage.langLatex
    check detectLanguage("myclass.cls") == SourceLanguage.langLatex
    check detectLanguage("file.ltx") == SourceLanguage.langLatex
    check detectLanguage("package.dtx") == SourceLanguage.langLatex

  test "detectLanguage for Lisp":
    for ext in [".lisp", ".lsp", ".cl", ".el", ".scm", ".ss", ".rkt", ".asd", ".fasl"]:
      check detectLanguage("test" & ext) == SourceLanguage.langLisp

  test "detectLanguage for Log":
    check detectLanguage("app.log") == SourceLanguage.langLog

  test "detectLanguage for Lua":
    check detectLanguage("init.lua") == SourceLanguage.langLua
    check detectLanguage("script.luau") == SourceLanguage.langLua
    check detectLanguage("mylib-1.0-1.rockspec") == SourceLanguage.langLua

  test "detectLanguage for Hyprland":
    check detectLanguage("config.hl") == SourceLanguage.langHyprland

  test "detectLanguage for Vim script":
    check detectLanguage("init.vim") == SourceLanguage.langVim

  test "detectLanguage for XML":
    check detectLanguage("config.xml") == SourceLanguage.langXml
    check detectLanguage("icon.svg") == SourceLanguage.langXml
    check detectLanguage("schema.xsd") == SourceLanguage.langXml
    check detectLanguage("style.xsl") == SourceLanguage.langXml
    check detectLanguage("transform.xslt") == SourceLanguage.langXml
    check detectLanguage("feed.rss") == SourceLanguage.langXml
    check detectLanguage("feed.atom") == SourceLanguage.langXml
    check detectLanguage("Info.plist") == SourceLanguage.langXml

  # Fallbacks
  test "detectLanguage for unknown extension":
    check detectLanguage("test.xyz") == SourceLanguage.langNone

  test "detectLanguage for no extension":
    check detectLanguage("README") == SourceLanguage.langNone

  test "detectLanguage for a name containing vimrc, as Vim's *vimrc*":
    for name in [
      ".vimrc.local", ".vimrc.bundles", "vimrc.before", "_vimrc_local", "my_vimrc"
    ]:
      check detectLanguage(name) == SourceLanguage.langVim
    check detectLanguage("vimrc.lua") == SourceLanguage.langLua
    check detectLanguage("/home/user/vimrc.d/init.conf") == SourceLanguage.langNone

  test "a compressed vimrc is not Vim script, as Vim's g:ft_ignore_pat":
    for name in [".vimrc.gz", "vimrc.Z", ".vimrc.bz2", "vimrc.zip", ".vimrc.tgz"]:
      check detectLanguage(name) == SourceLanguage.langNone
    for name in [".vimrc.swp", "vimrc.txt", ".vimrc~", ".vimrc.GZ"]:
      check detectLanguage(name) == SourceLanguage.langVim

suite "Highlight - getSegmentModifiers":
  test "Empty highlight returns empty modifiers":
    let h = Highlight(colorSegments: @[])
    check h.getSegmentModifiers(0, 0) == {}

  test "syntaxExtra joins the syntax layer, also with no segment there":
    let h = Highlight(colorSegments: @[])
    check h.getSegmentModifiers(0, 0, {Underline}) == {Underline}

  test "a diagnostic replaces syntaxExtra with the syntax layer":
    var h = Highlight(colorSegments: @[])
    h.diagnosticOverlay[0] = DiagnosticOverlayLine(
      cells: @[
        DiagnosticOverlayCell(
          firstColumn: 0,
          lastColumn: 5,
          color: EditorColorPairIndex.syntaxCheckErr,
          style: Style(modifiers: {Undercurl}),
        )
      ]
    )
    check h.getSegmentModifiers(0, 2, {Underline}) == {Undercurl}

  test "a semantic token keeps syntaxExtra":
    var h = Highlight(colorSegments: @[])
    h.semantic[0] = SemanticOverlayLine(
      tokens: @[
        SemanticOverlayToken(
          firstColumn: 0,
          length: 5,
          color: EditorColorPairIndex.functionName,
          style: Style(modifiers: {Bold}),
        )
      ]
    )
    check h.getSegmentModifiers(0, 2, {Underline}) == {Underline, Bold}

  test "Position outside range returns empty modifiers":
    let h = Highlight(
      colorSegments: @[
        ColorSegment(
          firstRow: 0,
          firstColumn: 0,
          lastRow: 0,
          lastColumn: 5,
          color: EditorColorPairIndex.default,
          style: Style(modifiers: {StyleModifier.Undercurl}),
        )
      ]
    )
    check h.getSegmentModifiers(1, 0) == {}

  test "Position inside segment returns segment modifiers":
    let h = Highlight(
      colorSegments: @[
        ColorSegment(
          firstRow: 0,
          firstColumn: 0,
          lastRow: 0,
          lastColumn: 10,
          color: EditorColorPairIndex.default,
          style: Style(modifiers: {StyleModifier.Undercurl}),
        )
      ]
    )
    check h.getSegmentModifiers(0, 3) == {StyleModifier.Undercurl}

  test "Segment without modifiers returns empty set":
    let h = Highlight(
      colorSegments: @[
        ColorSegment(
          firstRow: 0,
          firstColumn: 0,
          lastRow: 0,
          lastColumn: 10,
          color: EditorColorPairIndex.default,
          style: Style(modifiers: {}),
        )
      ]
    )
    check h.getSegmentModifiers(0, 3) == {}

suite "Highlight - overwrite":
  test "Empty highlight is unchanged":
    var h = Highlight(colorSegments: @[])
    h.overwrite(
      ColorSegment(
        firstRow: 0,
        firstColumn: 0,
        lastRow: 0,
        lastColumn: 10,
        color: EditorColorPairIndex.keyword,
        style: defaultStyle,
      )
    )
    check h.colorSegments.len == 0

  test "Non-intersecting segment is preserved":
    # Segment on row 0, overwrite on row 5
    var h = Highlight(
      colorSegments: @[
        ColorSegment(
          firstRow: 0,
          firstColumn: 0,
          lastRow: 0,
          lastColumn: 10,
          color: EditorColorPairIndex.default,
          style: defaultStyle,
        )
      ]
    )
    h.overwrite(
      ColorSegment(
        firstRow: 5,
        firstColumn: 0,
        lastRow: 5,
        lastColumn: 10,
        color: EditorColorPairIndex.keyword,
        style: defaultStyle,
      )
    )
    check h.colorSegments.len == 1
    check h.colorSegments[0].color == EditorColorPairIndex.default

  test "Overwrite segment fully contained — color replaced":
    var h = Highlight(
      colorSegments: @[
        ColorSegment(
          firstRow: 0,
          firstColumn: 0,
          lastRow: 0,
          lastColumn: 10,
          color: EditorColorPairIndex.default,
          style: defaultStyle,
        )
      ]
    )
    # overwrite range fully contains the existing segment
    h.overwrite(
      ColorSegment(
        firstRow: 0,
        firstColumn: 0,
        lastRow: 0,
        lastColumn: 20,
        color: EditorColorPairIndex.keyword,
        style: defaultStyle,
      )
    )
    check h.colorSegments.len == 1
    check h.colorSegments[0].color == EditorColorPairIndex.keyword
    check h.colorSegments[0].firstColumn == 0
    check h.colorSegments[0].lastColumn == 10

  test "Overwrite in the middle splits into 3":
    # existing 0..20, overwrite 5..10 — splits into [0..4, 5..10, 11..20]
    var h = Highlight(
      colorSegments: @[
        ColorSegment(
          firstRow: 0,
          firstColumn: 0,
          lastRow: 0,
          lastColumn: 20,
          color: EditorColorPairIndex.default,
          style: defaultStyle,
        )
      ]
    )
    h.overwrite(
      ColorSegment(
        firstRow: 0,
        firstColumn: 5,
        lastRow: 0,
        lastColumn: 10,
        color: EditorColorPairIndex.keyword,
        style: defaultStyle,
      )
    )
    check h.colorSegments.len == 3
    check h.colorSegments[0].firstColumn == 0
    check h.colorSegments[0].lastColumn == 4
    check h.colorSegments[0].color == EditorColorPairIndex.default
    check h.colorSegments[1].firstColumn == 5
    check h.colorSegments[1].lastColumn == 10
    check h.colorSegments[1].color == EditorColorPairIndex.keyword
    check h.colorSegments[2].firstColumn == 11
    check h.colorSegments[2].lastColumn == 20
    check h.colorSegments[2].color == EditorColorPairIndex.default

  test "Overwrite partial overlap from the left":
    # existing 5..15, overwrite 0..10 — yields [0..10 keyword, 11..15 default]
    var h = Highlight(
      colorSegments: @[
        ColorSegment(
          firstRow: 0,
          firstColumn: 5,
          lastRow: 0,
          lastColumn: 15,
          color: EditorColorPairIndex.default,
          style: defaultStyle,
        )
      ]
    )
    h.overwrite(
      ColorSegment(
        firstRow: 0,
        firstColumn: 0,
        lastRow: 0,
        lastColumn: 10,
        color: EditorColorPairIndex.keyword,
        style: defaultStyle,
      )
    )
    check h.colorSegments.len == 2
    check h.colorSegments[0].color == EditorColorPairIndex.keyword
    check h.colorSegments[0].lastColumn == 10
    check h.colorSegments[1].color == EditorColorPairIndex.default
    check h.colorSegments[1].firstColumn == 11
    check h.colorSegments[1].lastColumn == 15

  test "Overwrite partial overlap from the right":
    # existing 0..10, overwrite 5..15 — yields [0..4 default, 5..10 keyword]
    var h = Highlight(
      colorSegments: @[
        ColorSegment(
          firstRow: 0,
          firstColumn: 0,
          lastRow: 0,
          lastColumn: 10,
          color: EditorColorPairIndex.default,
          style: defaultStyle,
        )
      ]
    )
    h.overwrite(
      ColorSegment(
        firstRow: 0,
        firstColumn: 5,
        lastRow: 0,
        lastColumn: 15,
        color: EditorColorPairIndex.keyword,
        style: defaultStyle,
      )
    )
    check h.colorSegments.len == 2
    check h.colorSegments[0].color == EditorColorPairIndex.default
    check h.colorSegments[0].lastColumn == 4
    check h.colorSegments[1].color == EditorColorPairIndex.keyword
    check h.colorSegments[1].firstColumn == 5
    check h.colorSegments[1].lastColumn == 10

  test "Overwrite preserves segments outside affected row range":
    # 5 segments on rows 0..4, overwrite only row 2
    var h = Highlight(colorSegments: @[])
    for r in 0 .. 4:
      h.colorSegments.add(
        ColorSegment(
          firstRow: r,
          firstColumn: 0,
          lastRow: r,
          lastColumn: 10,
          color: EditorColorPairIndex.default,
          style: defaultStyle,
        )
      )
    h.overwrite(
      ColorSegment(
        firstRow: 2,
        firstColumn: 0,
        lastRow: 2,
        lastColumn: 10,
        color: EditorColorPairIndex.keyword,
        style: defaultStyle,
      )
    )
    check h.colorSegments.len == 5
    check h.colorSegments[0].color == EditorColorPairIndex.default
    check h.colorSegments[1].color == EditorColorPairIndex.default
    check h.colorSegments[2].color == EditorColorPairIndex.keyword
    check h.colorSegments[3].color == EditorColorPairIndex.default
    check h.colorSegments[4].color == EditorColorPairIndex.default

  test "Overwrite spanning multiple rows":
    # Rows 0..3 each fully covered, overwrite spans rows 1..2 entirely.
    var h = Highlight(colorSegments: @[])
    for r in 0 .. 3:
      h.colorSegments.add(
        ColorSegment(
          firstRow: r,
          firstColumn: 0,
          lastRow: r,
          lastColumn: 10,
          color: EditorColorPairIndex.default,
          style: defaultStyle,
        )
      )
    h.overwrite(
      ColorSegment(
        firstRow: 1,
        firstColumn: 0,
        lastRow: 2,
        lastColumn: 10,
        color: EditorColorPairIndex.keyword,
        style: defaultStyle,
      )
    )
    check h.colorSegments.len == 4
    check h.colorSegments[0].color == EditorColorPairIndex.default
    check h.colorSegments[1].color == EditorColorPairIndex.keyword
    check h.colorSegments[2].color == EditorColorPairIndex.keyword
    check h.colorSegments[3].color == EditorColorPairIndex.default

  test "Overwrite same-row column-only no overlap is preserved":
    # Two segments on row 0 — left at 0..5, right at 20..30.
    # Overwrite range 10..15 is on row 0 but doesn't intersect either.
    var h = Highlight(
      colorSegments: @[
        ColorSegment(
          firstRow: 0,
          firstColumn: 0,
          lastRow: 0,
          lastColumn: 5,
          color: EditorColorPairIndex.default,
          style: defaultStyle,
        ),
        ColorSegment(
          firstRow: 0,
          firstColumn: 20,
          lastRow: 0,
          lastColumn: 30,
          color: EditorColorPairIndex.default,
          style: defaultStyle,
        ),
      ]
    )
    h.overwrite(
      ColorSegment(
        firstRow: 0,
        firstColumn: 10,
        lastRow: 0,
        lastColumn: 15,
        color: EditorColorPairIndex.keyword,
        style: defaultStyle,
      )
    )
    check h.colorSegments.len == 2
    check h.colorSegments[0].lastColumn == 5
    check h.colorSegments[0].color == EditorColorPairIndex.default
    check h.colorSegments[1].firstColumn == 20
    check h.colorSegments[1].color == EditorColorPairIndex.default

suite "Highlight - Progressive Initial Highlighting":
  test "continueHighlight parses remaining lines":
    # A buffer larger than InitialChunkSize (1000 lines) should be
    # partially highlighted on load and completed via continueHighlight.
    var buf = newTextBuffer()

    # Create a temp file with 2500 lines of Rust code
    let path = getTempDir() / "test_progressive_highlight.rs"
    defer:
      removeFile(path)
    var content = ""
    for i in 0 ..< 2500:
      content.add("let v" & $i & " = " & $i & ";\n")
    writeFile(path, content)
    discard buf.loadFile(path)

    # After loadFile, only first 1000 lines should be parsed
    check buf.incrementalHighlight != nil
    check buf.incrementalHighlight.settled == 1000
    check buf.incrementalHighlight.lineStates.len == 1000

    # First call should parse next 1000 lines (1000..1999)
    check buf.continueHighlight(1000) == true
    check buf.incrementalHighlight.settled == 2000

    # Second call should parse remaining 500 lines (2000..2499)
    check buf.continueHighlight(1000) == false
    check buf.incrementalHighlight.settled == 2500

  test "continueHighlight hands CDATA state across the chunk boundary":
    # A CDATA section spanning the InitialChunkSize (1000 lines) boundary:
    # the initial chunk ends mid-CDATA and `continueHighlight` must
    # resume from the carried `gtCData` state instead of re-tokenizing the
    # rest as markup. The fuzz corpus can never reach this boundary, so it
    # is pinned here deterministically.
    var buf = newTextBuffer()

    let path = getTempDir() / "moe_test_progressive_cdata.xml"
    defer:
      removeFile(path)
    var
      content = ""
      lines: seq[string]
    for i in 0 ..< 1100:
      let line =
        if i == 990:
          "<![CDATA["
        elif i == 1010:
          "]]>"
        else:
          "<item id=\"" & $i & "\"/>"
      lines.add(line)
      content.add(line & "\n")
    writeFile(path, content)
    discard buf.loadFile(path)

    check buf.language == SourceLanguage.langXml
    check buf.incrementalHighlight.settled == 1000

    # Complete the progressive parse (lines 1000..1099).
    check buf.continueHighlight(1000) == false

    # Compare against a full one-shot parse. Whitespace columns are exempt
    # for the same reason as in the incremental fuzz: tokenizers may differ
    # on which adjacent token absorbs spaces, with no visible effect.
    let full = initHighlight(lines, @[], SourceLanguage.langXml)

    var firstMismatch = (row: -1, col: -1)
    block compare:
      for row in 0 ..< lines.len:
        for col in 0 ..< lines[row].len: # ASCII-only: byte cols == rune cols
          if lines[row][col] in {' ', '\t'}:
            continue
          if buf.getColorPair(row, col) != full.getColorPair(row, col):
            firstMismatch = (row: row, col: col)
            break compare
    check firstMismatch == (row: -1, col: -1)

suite "Highlight - Markdown Incremental":
  # Regression coverage for multi-line Markdown constructs whose highlighting
  # used to break after an edit because their state was not preserved across
  # line boundaries during incremental re-parsing.
  test "edit inside frontmatter keeps following lines highlighted":
    # The reported bug: editing a line after `---` broke the highlight of the
    # rest of the frontmatter block (and everything below it).
    var buffer = @[
      "---", "title: Hello", "author: Me", "date: 2024", "tags: a", "---", "",
      "# Heading", "body text",
    ]
    let (seg0, ls0) = initHighlightIncremental(
      buffer, 0, buffer.high, TokenizerState(), @[], SourceLanguage.langMarkdown
    )
    var segs = seg0
    var ih = parsedCache(ls0)
    checkMatchesFullParse(buffer, segs, SourceLanguage.langMarkdown)

    # Edit a line in the middle of the frontmatter block.
    buffer[4] = "tags: ab"
    reparseAndDraw(
      buffer.len,
      proc(i: int): string =
        buffer[i],
      ih,
      segs,
      4,
      @[],
      SourceLanguage.langMarkdown,
    )
    checkMatchesFullParse(buffer, segs, SourceLanguage.langMarkdown)

  test "edit after a thematic-break --- keeps lines highlighted":
    var buffer =
      @["# Title", "", "para one", "---", "para two", "more text", "even more"]
    let (seg0, ls0) = initHighlightIncremental(
      buffer, 0, buffer.high, TokenizerState(), @[], SourceLanguage.langMarkdown
    )
    var segs = seg0
    var ih = parsedCache(ls0)
    checkMatchesFullParse(buffer, segs, SourceLanguage.langMarkdown)

    buffer[5] = "more text edited"
    reparseAndDraw(
      buffer.len,
      proc(i: int): string =
        buffer[i],
      ih,
      segs,
      5,
      @[],
      SourceLanguage.langMarkdown,
    )
    checkMatchesFullParse(buffer, segs, SourceLanguage.langMarkdown)

  test "edit a second indented code line does not crash":
    # Previously asserted with "produced an empty token (indented code)".
    var buffer = @["text", "", "    code line one", "    code line two", "", "more"]
    let (seg0, ls0) = initHighlightIncremental(
      buffer, 0, buffer.high, TokenizerState(), @[], SourceLanguage.langMarkdown
    )
    var segs = seg0
    var ih = parsedCache(ls0)
    buffer[3] = "    code line TWO"
    reparseAndDraw(
      buffer.len,
      proc(i: int): string =
        buffer[i],
      ih,
      segs,
      3,
      @[],
      SourceLanguage.langMarkdown,
    )
    checkMatchesFullParse(buffer, segs, SourceLanguage.langMarkdown)

  test "edit far below an unclosed inline backtick":
    var buffer =
      @["a `code here", "line 1", "line 2", "line 3", "line 4", "line 5", "line 6"]
    let (seg0, ls0) = initHighlightIncremental(
      buffer, 0, buffer.high, TokenizerState(), @[], SourceLanguage.langMarkdown
    )
    var segs = seg0
    var ih = parsedCache(ls0)
    buffer[5] = "line FIVE"
    reparseAndDraw(
      buffer.len,
      proc(i: int): string =
        buffer[i],
      ih,
      segs,
      5,
      @[],
      SourceLanguage.langMarkdown,
    )
    checkMatchesFullParse(buffer, segs, SourceLanguage.langMarkdown)

  test "edit inside fenced code block with language keeps nested highlight":
    var buffer = @["# test", "", "```nim", "import std/io", "", "proc hello() =", "```"]
    let (seg0, ls0) = initHighlightIncremental(
      buffer, 0, buffer.high, TokenizerState(), @[], SourceLanguage.langMarkdown
    )
    var segs = seg0
    var ih = parsedCache(ls0)
    checkMatchesFullParse(buffer, segs, SourceLanguage.langMarkdown)

    buffer[3] = "import std/strutils"
    reparseAndDraw(
      buffer.len,
      proc(i: int): string =
        buffer[i],
      ih,
      segs,
      3,
      @[],
      SourceLanguage.langMarkdown,
    )
    checkMatchesFullParse(buffer, segs, SourceLanguage.langMarkdown)

  test "reparse from multi-line string inside fenced code block with backtick line":
    var buffer = @["```nim", "let x = \"\"\"", "```", "\"\"\"", "```"]
    let (seg0, ls0) = initHighlightIncremental(
      buffer, 0, buffer.high, TokenizerState(), @[], SourceLanguage.langMarkdown
    )
    var segs = seg0
    var ih = parsedCache(ls0)
    checkMatchesFullParse(buffer, segs, SourceLanguage.langMarkdown)

    buffer[2] = "````"
    reparseAndDraw(
      buffer.len,
      proc(i: int): string =
        buffer[i],
      ih,
      segs,
      2,
      @[],
      SourceLanguage.langMarkdown,
    )
    checkMatchesFullParse(buffer, segs, SourceLanguage.langMarkdown)

  test "edits around a closing fence that ends an open string":
    var buffer = @[
      "```python", "x = 1", "\"\"\"doc", "more", "  ```", "# Heading", "```go",
      "y := `raw", "```", "after",
    ]
    let (seg0, ls0) = initHighlightIncremental(
      buffer, 0, buffer.high, TokenizerState(), @[], SourceLanguage.langMarkdown
    )
    var segs = seg0
    var ih = parsedCache(ls0)
    checkMatchesFullParse(buffer, segs, SourceLanguage.langMarkdown)

    # Inside the open string, then the fence itself: four spaces stop it
    # closing, and restoring it closes the block again.
    for (row, text) in [(3, "more edited"), (4, "    ```"), (4, "```")]:
      buffer[row] = text
      reparseAndDraw(
        buffer.len,
        proc(i: int): string =
          buffer[i],
        ih,
        segs,
        row,
        @[],
        SourceLanguage.langMarkdown,
      )
      checkMatchesFullParse(buffer, segs, SourceLanguage.langMarkdown)

  test "editing a list marker moves where a closing fence may be indented":
    var buffer = @["10. ```sh", "make", "    ```", "# Heading", "text"]
    let (seg0, ls0) = initHighlightIncremental(
      buffer, 0, buffer.high, TokenizerState(), @[], SourceLanguage.langMarkdown
    )
    var segs = seg0
    var ih = parsedCache(ls0)
    checkMatchesFullParse(buffer, segs, SourceLanguage.langMarkdown)

    # Without the marker the 4-space fence no longer closes the block, and
    # with it back the block closes again.
    for text in ["```sh", "10. ```sh"]:
      buffer[0] = text
      reparseAndDraw(
        buffer.len,
        proc(i: int): string =
          buffer[i],
        ih,
        segs,
        0,
        @[],
        SourceLanguage.langMarkdown,
      )
      checkMatchesFullParse(buffer, segs, SourceLanguage.langMarkdown)

  test "editing a continuation-line fence's indent moves where its closing fence may be":
    var buffer = @["1. item", "", "   ```sh", "make", "    ```", "# Heading", "text"]
    let (seg0, ls0) = initHighlightIncremental(
      buffer, 0, buffer.high, TokenizerState(), @[], SourceLanguage.langMarkdown
    )
    var segs = seg0
    var ih = parsedCache(ls0)
    checkMatchesFullParse(buffer, segs, SourceLanguage.langMarkdown)

    # Unindented, the opening fence no longer lets the 4-space fence close the
    # block, and indented again it does.
    for text in ["```sh", "   ```sh"]:
      buffer[2] = text
      reparseAndDraw(
        buffer.len,
        proc(i: int): string =
          buffer[i],
        ih,
        segs,
        2,
        @[],
        SourceLanguage.langMarkdown,
      )
      checkMatchesFullParse(buffer, segs, SourceLanguage.langMarkdown)

suite "Highlight - Markdown isCodeBlockLine during multi-frame flight":
  test "the states below a line-count-changing edit answer for the rows they moved to":
    # Regression: they were left bound to the rows' old numbers, so
    # `isCodeBlockLine` gave the pre-edit answer for another row.
    var content = ""
    for i in 0 ..< 100:
      content.add("intro line " & $i & "\n")
    content.add("```nim\n")
    for i in 0 ..< 50:
      content.add("let x" & $i & " = " & $i & "\n")
    content.add("```\n")
    for i in 0 ..< 200:
      content.add("outro line " & $i & "\n")
    let buf = newTextBuffer(content)
    buf.language = SourceLanguage.langMarkdown
    buf.highlightNeedsUpdate = true
    buf.updateHighlight()
    check buf.isCodeBlockLine(100) # opening fence
    check buf.isCodeBlockLine(120) # interior
    check not buf.isCodeBlockLine(200) # outro

    # The fence moves to rows 101-152.
    discard buf.insert(0, "new line")
    check not buf.isCodeBlockLine(120)
    check not buf.updateHighlight(5)
    check not buf.isCodeBlockLine(100)
    check buf.isCodeBlockLine(101)
    check buf.isCodeBlockLine(152)
    check not buf.isCodeBlockLine(153)

  test "a line the parse has not reached is no code block line":
    let buf = newTextBuffer(
      "intro\n".repeat(10) & "```nim\n" & "let x = 1\n".repeat(400) & "```\n"
    )
    buf.language = SourceLanguage.langMarkdown
    buf.highlightNeedsUpdate = true
    buf.updateHighlight()
    check buf.isCodeBlockLine(300)

    # The number of lines stays, and so do the states below.
    check buf.replaceLine(10, "no fence").isOk
    check buf.updateHighlight(5)
    check buf.highlightLeft
    check not buf.isCodeBlockLine(300)

suite "Highlight - updateHighlight cache reuse":
  test "empty-line buffer reuses the incremental cache on re-edit":
    # All-blank buffer: `segments` stays empty but `lineStates` is populated.
    # Cache must be reused on the next edit, not rebuilt.
    var buf = newTextBuffer("\n\n")
    buf.language = SourceLanguage.langNim
    buf.highlightNeedsUpdate = true
    buf.updateHighlight()

    check buf.incrementalHighlight != nil
    check buf.drawnSegments.len == 0
    check buf.incrementalHighlight.lineStates.len == buf.len

    let cached = buf.incrementalHighlight
    buf.noteWrite(0 .. 0)
    buf.updateHighlight()

    check buf.incrementalHighlight == cached

suite "Highlight - line state cache":
  privateAccess(LineStateCache)
  privateAccess(StateEntry)

  proc depthState(depth: int): TokenizerState =
    result.lang.rust.commentDepth = depth

  proc liveCount(c: LineStateCache): int =
    c.entries.len - c.free.len

  template checkCounts(c: LineStateCache) =
    ## Each entry counts the lines using it, and each live one is indexed.
    var lines = newSeq[int32](c.entries.len)
    for id in c.ids:
      inc lines[id]
    var free = 0
    for id, entry in c.entries:
      check entry.lines == lines[id]
      if entry.lines > 0:
        check c.find(entry.state, entry.hash) == id
      else:
        inc free
    check free == c.free.len

  test "lines with equal states share one entry":
    var states: seq[TokenizerState]
    for i in 0 ..< 1000:
      states.add(depthState(i mod 3))
    let cache = initLineStateCache(states)

    check cache.len == 1000
    check cache.entries.len == 3
    for i, state in states:
      check cache[i] == state

  test "overwriting lines frees the states they no longer use":
    var
      expected = newSeq[TokenizerState](10)
      cache = initLineStateCache(expected)
    for i in 1 .. 10_000:
      cache[i mod 10] = depthState(i)
      expected[i mod 10] = depthState(i)
      check cache.liveCount <= 10
      check cache.entries.len <= 11
    cache.checkCounts()

    for line, state in expected:
      check cache[line] == state

  test "shrinking frees the states only the cut lines used":
    var states: seq[TokenizerState]
    for i in 0 ..< 1000:
      states.add(depthState(i))
    var cache = initLineStateCache(states)
    check cache.liveCount == 1000

    cache.setLen(10)
    check cache.liveCount == 10
    for id in cache.free:
      check cache.entries[id].state == TokenizerState()
    for line in 0 ..< 10:
      check cache[line] == states[line]
    cache.checkCounts()

  test "setLen pads with the default state and an empty cache drops the table":
    var cache = initLineStateCache([depthState(1), depthState(2)])
    cache.setLen(5)
    check cache.len == 5
    check cache[1] == depthState(2)
    check cache[4] == TokenizerState()

    cache.setLen(0)
    check cache.len == 0
    check cache.entries.len == 0
    cache.add(depthState(7))
    check cache[0] == depthState(7)

  test "reads back what a plain seq would hold under random edits":
    var
      rng = initRand(20261120)
      cache: LineStateCache
      model: seq[TokenizerState]
    for step in 0 ..< 20_000:
      let state = depthState(rng.rand(200))
      case rng.rand(11)
      of 0 .. 5:
        if model.len > 0:
          let line = rng.rand(model.high)
          cache[line] = state
          model[line] = state
      of 6, 7:
        cache.add(state)
        model.add(state)
      of 8:
        if model.len > 0:
          let
            line = rng.rand(model.high)
            by = 1 + rng.rand(10)
          cache.moveLines(line, by)
          model.insert(newSeqWith(by, model[line]), line)
      of 9:
        if model.len > 0:
          let
            line = rng.rand(model.len)
            by = rng.rand(min(line, 10))
          cache.moveLines(line, -by)
          model = model[0 ..< line - by] & model[line .. ^1]
      else:
        let newLen = rng.rand(model.len + 20)
        cache.setLen(newLen)
        model.setLen(newLen)
      check cache.len == model.len
      if step mod 50 == 0:
        cache.checkCounts()
        for line, expected in model:
          check cache[line] == expected
    cache.checkCounts()
    var line = 0
    for state in cache:
      check state == model[line]
      inc line

  test "a highlighted file keeps a few distinct states":
    var lines: seq[string]
    for i in 0 ..< 500:
      lines.add("/* a comment")
      lines.add("   spanning lines */")
      lines.add("int f" & $i & "(void) { return \"s\"; }")
    let buf = newTextBuffer(lines.join("\n"))
    buf.language = SourceLanguage.langC
    buf.highlightNeedsUpdate = true
    buf.updateHighlight()

    let cache = buf.incrementalHighlight.lineStates
    check cache.len == buf.len
    check cache.liveCount <= 4

suite "Highlight - line-length cap (synmaxcol)":
  test "buildBufferStrCapped truncates long lines and emits a default tail":
    let lines = @["short", "a".repeat(50)]
    let (str, tails) = buildBufferStrCapped(lines, 0, 1, 10)
    # First line untouched; second truncated to 10 runes.
    check str == "short\n" & "a".repeat(10) & "\n"
    check tails.len == 1
    check tails[0].firstRow == 1
    check tails[0].lastRow == 1
    check tails[0].firstColumn == 10
    check tails[0].color == EditorColorPairIndex.default

  test "buildBufferStrCapped with cap 0 disables capping (no truncation, no tails)":
    let lines = @["x".repeat(5000), "y"]
    let (str, tails) = buildBufferStrCapped(lines, 0, 1, 0)
    check tails.len == 0
    check str == lines.join("\n") & "\n" # full lines, nothing dropped

  test "cap counts runes, not bytes":
    # 5 multibyte runes = 15 bytes, under a 10-rune cap → not truncated.
    let lines = @["あ".repeat(5)]
    let (str, tails) = buildBufferStrCapped(lines, 0, 0, 10)
    check tails.len == 0
    check str == lines[0] & "\n"
    # 20 runes (60 bytes) over the 10-rune cap → truncated to exactly 10 runes.
    let lines2 = @["あ".repeat(20)]
    let (str2, tails2) = buildBufferStrCapped(lines2, 0, 0, 10)
    check tails2.len == 1
    check tails2[0].firstColumn == 10
    check str2.runeLen == 11

  test "line with exactly cap runes (multibyte, byteLen > cap) is not truncated":
    # 10 multibyte runes = 30 bytes: byteLen (30) > cap (10) so the rune scan
    # runs, but runeLen (10) == cap, so the line must be kept whole with no tail.
    # Guards the boundary where a naive runeOffset(s, cap) would report -1.
    let lines = @["あ".repeat(10)]
    let (str, tails) = buildBufferStrCapped(lines, 0, 0, 10)
    check tails.len == 0
    check str == lines[0] & "\n"

  test "absurdly large cap does not overflow the capacity hint":
    # maxLineLen * 4 would overflow int for a near-high(int) cap; the saturating
    # hint must keep newStringOfCap non-negative and leave the line untruncated.
    let lines = @["x".repeat(5000)]
    let (str, tails) = buildBufferStrCapped(lines, 0, 0, high(int))
    check tails.len == 0
    check str == lines[0] & "\n"

  test "capped line: prefix highlighted, remainder rendered as default":
    let lines = @["# " & "a".repeat(50)] # Nim line comment, 52 chars
    let (segments, _) = initHighlightIncremental(
      lines, 0, 0, TokenizerState(), @[], SourceLanguage.langNim, 10
    )
    let hl = Highlight(colorSegments: segments)
    check hl.getColorPair(0, 0) == EditorColorPairIndex.comment # within cap
    check hl.getColorPair(0, 5) == EditorColorPairIndex.comment
    check hl.getColorPair(0, 25) == EditorColorPairIndex.default # past cap

  test "cap 0 leaves the whole long line highlighted":
    let lines = @["# " & "a".repeat(50)]
    let (segments, _) = initHighlightIncremental(
      lines, 0, 0, TokenizerState(), @[], SourceLanguage.langNim, 0
    )
    let hl = Highlight(colorSegments: segments)
    check hl.getColorPair(0, 40) == EditorColorPairIndex.comment

  test "multi-line state continues across a capped line":
    # A block comment opens within the cap on a long line; the boundary state
    # captured at the cap must carry the open construct so the next line stays
    # colored as a long comment.
    let lines = @["#[ " & "a".repeat(50), "x"]
    let (segments, _) = initHighlightIncremental(
      lines, 0, 1, TokenizerState(), @[], SourceLanguage.langNim, 10
    )
    let hl = Highlight(colorSegments: segments)
    check hl.getColorPair(0, 1) == EditorColorPairIndex.longComment # '[' of #[
    check hl.getColorPair(0, 5) == EditorColorPairIndex.longComment # within cap
    check hl.getColorPair(1, 0) == EditorColorPairIndex.longComment # continued

  proc matchesFullParse(buf: TextBuffer, cap: int): bool =
    ## Whether the states of `buf` and what it draws are those of a parse of
    ## all its lines in one go.
    var lines: seq[string]
    for i in 0 ..< buf.len:
      lines.add buf.getLine(i)
    let (segments, states) = initHighlightIncremental(
      lines, 0, lines.high, TokenizerState(), @[], buf.language, cap
    )
    result = not buf.highlightLeft and buf.drawnSegments == segments.filled
    for i, state in states:
      # A longer read knows only past a token what it left open.
      let cached = buf.incrementalHighlight.lineStates[i]
      if not state.inexact and not cached.inexact:
        result = result and cached == state

  proc colorsBelow(
      language: SourceLanguage, lines: seq[string], cap: int
  ): tuple[cut, short: seq[EditorColorPairIndex]] =
    ## The colors of the last line, below a line the cap cuts and with that
    ## line gone.
    proc last(lines: seq[string]): seq[EditorColorPairIndex] =
      let
        (segments, _) = initHighlightIncremental(
          lines, 0, lines.high, TokenizerState(), @[], language, cap
        )
        highlight = Highlight(colorSegments: segments)
      for column in 0 ..< lines[^1].len:
        result.add highlight.getColorPair(lines.high, column)

    var short = lines
    short.delete(lines.high - 1)
    (last(lines), last(short))

  test "what a capped line closes past the cap is closed below it":
    let long = "a".repeat(50)
    for (language, line, below) in [
      (SourceLanguage.langNim, "#[ " & long & " ]#", "let x = 1"),
      (SourceLanguage.langNim, "let s = \"\"\"" & long & "\"\"\"", "let x = 1"),
      (SourceLanguage.langC, "int a; /* " & long & " */", "int x = 1;"),
      (SourceLanguage.langJavaScript, "let s = `" & long & "`", "let x = 1"),
      (SourceLanguage.langJavaScript, "let s = `${f(" & long & ")}`", "let x = 1"),
      (SourceLanguage.langPython, "s = \"\"\"" & long & "\"\"\"", "def f():"),
      (SourceLanguage.langCss, "a{b:c} d{e:" & long & "}", "a:hover { b: c }"),
      (SourceLanguage.langHtml, "<a><script>" & long & "</script>", "<b>if</b>"),
      (SourceLanguage.langBash, "P=\"" & long & "\"", "if ls; then"),
      (SourceLanguage.langBash, "P=$(f \"" & long & "\")", "if ls; then"),
      (SourceLanguage.langLua, "s = [[" & long & "]]", "local x = 1"),
      (SourceLanguage.langRust, "/* /* " & long & " */ */", "let x = 1;"),
      (SourceLanguage.langJsx, "<div title=\"" & long & "\"/>", "let x = 1"),
    ]:
      checkpoint $language & ": " & line
      let (cut, short) = colorsBelow(language, @[line, below], 20)
      check cut == short

  test "what is open above a capped line stays open":
    let long = "a".repeat(50)
    for (language, above, below) in [
      (SourceLanguage.langNim, "#[ #[", "let x = 1"),
      (SourceLanguage.langC, "/*", "int x = 1;"),
      (SourceLanguage.langJavaScript, "let s = `", "let x = 1"),
      (SourceLanguage.langBash, "P=\"", "if ls; then"),
      (SourceLanguage.langBash, "cat <<EOF", "if ls; then"),
      (SourceLanguage.langMarkdown, "```nim", "let x = 1"),
      (SourceLanguage.langHtml, "<script>", "let x = 1"),
      (SourceLanguage.langJsx, "<div>", "let x = 1"),
    ]:
      checkpoint $language & ": " & above
      let (cut, short) = colorsBelow(language, @[above, long, below], 20)
      check cut == short

  test "what a capped line closes stays closed":
    let long = "a".repeat(50)
    for (language, above, line, below) in [
      (SourceLanguage.langJavaScript, "/*!", "*/" & long, "let x = 1"),
      (SourceLanguage.langJavaScript, "/*!", "*/ f(\"" & long & "\")", "let x = 1"),
      (SourceLanguage.langJavaScript, "/*!", "*/ f(`" & long & "`)", "let x = 1"),
      (SourceLanguage.langNim, "#[ #[", "]# ]# #[ " & long & "]#", "let x = 1"),
      (SourceLanguage.langBash, "P=\"", "${a}\"; Q=\"" & long & "\"", "if ls; then"),
      (SourceLanguage.langHtml, "<script>", "</script><b>" & long, "<b>if</b>"),
    ]:
      checkpoint $language & ": " & line
      let
        (cut, _) = colorsBelow(language, @[above, line, below], 20)
        (fresh, _) = colorsBelow(language, @["", below], 20)
      check cut == fresh

  test "what a capped line leaves open past the cap is open below it":
    let
      long = "a".repeat(50)
      (cut, _) = colorsBelow(
        SourceLanguage.langJavaScript, @["f(`a`, `" & long, "let x = 1"], 20
      )
    check cut[0] == EditorColorPairIndex.stringLit

  test "what a capped line opens past the cap is open below it":
    let long = "a;".repeat(50)
    for (language, opener, below, color) in [
      (
        SourceLanguage.langJavaScript, "x = `", "let x = 1",
        EditorColorPairIndex.stringLit,
      ),
      (
        SourceLanguage.langJavaScript, "/* x", "let x = 1",
        EditorColorPairIndex.longComment,
      ),
      (SourceLanguage.langC, "/* x", "int x = 1;", EditorColorPairIndex.longComment),
    ]:
      checkpoint $language & ": " & opener
      let (cut, _) = colorsBelow(language, @[long & opener, below], 20)
      check cut[0] == color

  test "a long line read through a window ends as one read in one go":
    # Tokens shorter and longer than the window, and what spans many tokens.
    const Pieces = [
      "`", "${", "}", "/*", "*/", "\"", "'", "f(", ")", "{", ";", "<a b=\"", "\">",
      "</a>", "css`", "#{", "a[", "]", "$(", "/x/", "\\", "#[", "]#", "\"\"\"", "$$",
      "[x](", "あ", "@media x{", "url(", "<script>", "</script>", "<!--", "-->",
      "r#\"", "\"#", "[[", "]]", "a<b<c>>",
    ]
    var r = initRand(7)
    proc last(
        line: string, above: TokenizerState, language: SourceLanguage, cap: int
    ): TokenizerState =
      result = parseLineStates(
        proc(i: int): string =
          line,
        1,
        1,
        above,
        language,
        cap,
      ).states[0]
      result.cut = false
      if result.state == gtEof:
        result.state = gtNone # Both say that nothing is open.

    for language in SourceLanguage:
      if language == SourceLanguage.langNone:
        continue
      for round in 0 ..< 12:
        # What opens closes close by, as lexers look ahead only so far.
        var line = r.sample(Pieces)
        while line.len < 30_000:
          if r.rand(60) == 0:
            line.add "/*" & "b ".repeat(r.rand(6000)) & "*/"
          else:
            line.add "x" &
              r.sample(["(y) ", "{y} ", "[y] ", "\"y\" ", "'y' ", "; ", "/*y*/ "])
        line.add r.sample(Pieces)
        checkpoint $language & " round " & $round
        let above = TokenizerState()
        check last(line, above, language, 20) == last(line, above, language, 0)

  test "what a lexer looks ahead in a long line counts, up to a limit":
    proc cost(language: SourceLanguage, line: string): int =
      parseLineStates(
        proc(i: int): string =
          line,
        0,
        0,
        TokenizerState(),
        language,
        3000,
      ).cost

    const Len = 240_000
    for (language, piece) in [
      (SourceLanguage.langBash, "a["),
      (SourceLanguage.langScss, "a{#{"),
      (SourceLanguage.langMarkdown, "["),
      (SourceLanguage.langMarkdown, "\e[0;31mok \e[0m"),
      (SourceLanguage.langJavaScript, "=/["),
    ]:
      checkpoint $language & ": " & piece.escape
      let
        looking = cost(language, piece.repeat(Len div piece.len))
        plain = cost(language, "a ".repeat(Len div 2))
      check looking > plain
      # Bytes looked ahead are charged 64 to one lexed, and the head is read too.
      check looking < plain + 2 * (MaxStateLookahead div 64) div 256

  test "a lexer that looks far ahead in a long line sees what it looks for":
    for (language, line, below) in [
      (
        SourceLanguage.langJavaScript,
        "x = /[" & "\\u1234".repeat(1500) & "`]/g; f(1);",
        "let y = 1",
      ),
      (SourceLanguage.langBash, "a[" & "1 + ".repeat(3000) & "1 << 2]=3", "if ls; then"),
      (
        SourceLanguage.langMarkdown,
        "costs $5 " & "prose ".repeat(2000) & "then US$$ end",
        "# Title",
      ),
      (
        SourceLanguage.langMarkdown,
        "```json {" & "\"key\": 1, ".repeat(1200) & "}```",
        "# Title",
      ),
    ]:
      checkpoint $language
      let lines = @["", line, below]
      check colorsBelow(language, lines, 3000).cut == colorsBelow(language, lines, 0).cut

  test "a CSS value too long to read ends on its line":
    for language in [SourceLanguage.langCss, SourceLanguage.langScss]:
      for value in [
        "url(data:font/woff2;base64," & "A".repeat(300_000) & ") format(\"woff2\");",
        "a, ".repeat(100_000) & "b;",
      ]:
        checkpoint $language & ": " & value[0 .. 8]
        let lines = @["@font-face {", "  src: " & value, "  font-weight: bold;"]
        check colorsBelow(language, lines, 3000).cut ==
          colorsBelow(language, lines, 0).cut

  test "what a value too long to read is in stays open unless the line closes it":
    let data = "A".repeat(300_000)
    for (language, above, line, below) in [
      (SourceLanguage.langCss, "", "a { b: url(data:" & data & ");", "  color: red;"),
      (SourceLanguage.langCss, "", "a { b: url(\"" & data & "\");", "  color: red;"),
      (SourceLanguage.langScss, "a {", "b { c: url(" & data & ");", "  color: red;"),
      (SourceLanguage.langCss, "", "a { b: url(" & data & ") }", "i:hover { b: c }"),
      (
        SourceLanguage.langJavaScript,
        "x = css`",
        "a { b: url(" & data & ");",
        "  c: d;",
      ),
      (SourceLanguage.langJsx, "", "x = <img src=\"" & data & "\"", "  alt=\"b\" id />"),
      (SourceLanguage.langJsx, "", "x = <img src=\"" & data & "\" />", "let x = 1"),
    ]:
      checkpoint $language & ": " & line[0 .. 12] & " ... " & line[^3 .. ^1]
      let lines = @[above, line, below]
      check colorsBelow(language, lines, 3000).cut == colorsBelow(language, lines, 0).cut

  test "data embedded in a line too long to read changes nothing below it":
    const Base64 = Letters + Digits + {'+', '/'}
    var
      r = initRand(3)
      data = newString(1_000_000)
    for c in data.mitems:
      c = r.sample(Base64)
    for (language, line, below) in [
      (SourceLanguage.langJsx, "x = <img src=\"" & data & "\" />;", "const y = 1"),
      (
        SourceLanguage.langJsx,
        "x = <svg><path d=\"" & "M0 1.5L-2,3".repeat(30_000) & "\" /></svg>;",
        "const y = 1",
      ),
      (
        SourceLanguage.langCss,
        "@font-face{src:url(data:" & data & ")}",
        "i:hover{color:red}",
      ),
      (SourceLanguage.langCss, "a { b: url(" & data & ") } /* x */", "i:hover{b:c}"),
      (SourceLanguage.langCss, "@media x { a { b: url(" & data & ") }", "  color: red;"),
      (SourceLanguage.langScss, ".a { .b { c: url(" & data & ") }", "  color: red;"),
      (
        SourceLanguage.langJavaScript,
        "const a = { logo: \"" & data & "\",",
        "  default: 1, delete() {}",
      ),
      (SourceLanguage.langToml, "a = [\"" & data & "\",", "[\"b\"]"),
      (SourceLanguage.langJavaScript, "x = '" & data & "' // it's `", "const y = 1"),
      (
        SourceLanguage.langJavaScript,
        "x = 1" & " ".repeat(600) & "// `" & data,
        "const y = 1",
      ),
      (SourceLanguage.langJavaScript, "x = `" & data, "const y = 1"),
    ]:
      checkpoint $language & ": " & line[0 .. 12] & " ... " & line[^3 .. ^1]
      let lines = @["", line, below]
      check colorsBelow(language, lines, 3000).cut == colorsBelow(language, lines, 0).cut

  test "a comment opened amid data in a line too long to read hides its end":
    let data = "iVBORw0KGgo".repeat(30_000)
    for (language, line, below) in [
      (
        SourceLanguage.langLua,
        "x = 1" & " ".repeat(600) & "-- " & data & " [[",
        "local x = 1",
      ),
      (
        SourceLanguage.langHaskell,
        "x = 1" & " ".repeat(600) & "-- " & data & " {-",
        "module A where",
      ),
      (SourceLanguage.langLatex, "x " & "y ".repeat(600) & "% " & data & " $", "a $b$"),
      (
        SourceLanguage.langLisp,
        "x" & " ".repeat(600) & "; " & data & " \"",
        "(defun f ())",
      ),
      (
        SourceLanguage.langJavaScript,
        "a=1;".repeat(200) & "//" & data & "`",
        "const y = 1",
      ),
      (
        SourceLanguage.langJavaScript,
        "a=" & "b+".repeat(200) & "c=/" & "d".repeat(200) & "`/; e='" & data & "'",
        "const y = 1",
      ),
    ]:
      checkpoint $language & ": " & line[0 .. 12] & " ... " & line[^3 .. ^1]
      let lines = @["", line, below]
      check colorsBelow(language, lines, 3000).cut == colorsBelow(language, lines, 0).cut

  test "a long run of blanks in a cut line is not the start of it":
    for blanks in [2000, 2100, 9000]:
      checkpoint $blanks
      let lines =
        @["", "key =" & " ".repeat(blanks) & "[" & "[\"x\"], ".repeat(1000), "[\"a\"]"]
      check colorsBelow(SourceLanguage.langToml, lines, 3000).cut ==
        colorsBelow(SourceLanguage.langToml, lines, 0).cut

  test "lines are read past the cap up to a limit in all":
    proc below(maxRead: int): TokenClass =
      initHighlightIncremental(
        @["/*" & "a ".repeat(5000) & "*/ `", "x"],
        0,
        1,
        TokenizerState(),
        @[],
        SourceLanguage.langJavaScript,
        3000,
        maxRead,
      ).lineStates[0].state

    # In this order, as a line once read is remembered.
    check below(0) != gtLongStringLit
    check below(int.high) == gtLongStringLit

  test "a lexer at the end of a CSS template asks for no more of a long line":
    # The last declaration has no `;`, so the lexer looks for one up to the end.
    let line =
      "const B=styled.button`color:red;padding:${p=>p.theme.x}px`;".repeat(1000)
    var g = GeneralTokenizer()
    g.initGeneralTokenizer(line)
    var asked = 0
    while true:
      lookahead = Lookahead()
      g.getNextToken(SourceLanguage.langJavaScript)
      if g.kind == gtEof or g.pos > line.len - 100:
        break
      asked += ord(lookahead.cutShort)
    check asked == 0

  test "a cut line read again gives what it gave, for what it was entered in":
    let
      line = "f(1); ".repeat(3000)
      head = line[0 ..< 3000] & "\n"
    proc ended(state: TokenClass): tuple[state: TokenizerState, read: int] =
      stateAfterCutLine(
        line, head, 1, TokenizerState(state: state), SourceLanguage.langJavaScript
      )

    let
      code = ended(gtNone)
      comment = ended(gtLongComment)
    check comment.state.state == gtLongComment
    check code.state.state != gtLongComment
    check ended(gtNone) == code
    check ended(gtLongComment) == comment

  test "a cut line keeps a declaration with a long comment before its name":
    for (word, braces) in [("interface", "C"), ("type", "H")]:
      for blanks in [10, 7000]:
        checkpoint word & ": " & $blanks
        let line = "f(1); ".repeat(340) & word & " /*" & " ".repeat(blanks) & "*/ A\n"
        check stateAfterCutLine(
          line, line, 1, TokenizerState(), SourceLanguage.langTypeScript
        ).state.lang.jslike.braces == braces

  test "an HTML comment in a template goes on below a capped line":
    let
      lines = @["x = `", "<!-- a", "b " & "c".repeat(50), "d -->`", "let x = 1"]
      colors = proc(cap: int): seq[EditorColorPairIndex] =
        let h = Highlight(
          colorSegments: initHighlightIncremental(
            lines,
            0,
            lines.high,
            TokenizerState(),
            @[],
            SourceLanguage.langJavaScript,
            cap,
          ).segments
        )
        for (row, column) in [(1, 0), (2, 0), (3, 0), (3, 5), (4, 0)]:
          result.add h.getColorPair(row, column)
    check colors(20) == colors(0)
    check colors(0) ==
      @[
        EditorColorPairIndex.longComment, EditorColorPairIndex.longComment,
        EditorColorPairIndex.longComment, EditorColorPairIndex.stringLit,
        EditorColorPairIndex.keyword,
      ]

  test "a block scalar a capped line opens ends where its key's indent says":
    let key = "  \"" & "kkk\\n".repeat(3000) & "\": |"
    for lineEnd in ["", "\r"]:
      checkpoint "line end: " & lineEnd.escape
      let lines = @["a:", key & lineEnd, "    text", "  next: 1"]
      check colorsBelow(SourceLanguage.langYaml, lines, 20).cut ==
        colorsBelow(SourceLanguage.langYaml, lines, 0).cut

  test "a JSX attribute a capped line leaves open is open below it":
    let (cut, _) = colorsBelow(
      SourceLanguage.langJsx, @["<div title=\"" & "a".repeat(50), "let x = 1"], 20
    )
    check cut[0] == EditorColorPairIndex.stringLit

  test "a capped line too long to read goes on from where the cap cut it":
    let long = "~".repeat(MaxStateLineLen)
    for (language, above, line, below) in [
      (SourceLanguage.langJavaScript, "", "f(`" & long & "`", "let x = 1"),
      (SourceLanguage.langJavaScript, "/*!", "\0*/ f(" & long, "let x = 1"),
      (SourceLanguage.langJavaScript, "/*!", long & "*/", "let x = 1"),
      (SourceLanguage.langBash, "P=\"", "${a}" & long, "if ls; then"),
      (
        SourceLanguage.langScss,
        "",
        ".a { .b { c: d } /* " & long & " */",
        "  color: red;",
      ),
    ]:
      checkpoint $language & ": " & above & " " & line[0 .. 8]
      let head = line[0 ..< 20]
      check colorsBelow(language, @[above, line, below], 20).cut ==
        colorsBelow(language, @[above, head, below], 20).cut

  test "a heredoc a capped line opens is open below it":
    let (cut, _) = colorsBelow(
      SourceLanguage.langBash, @["cat <<EOF | " & "a".repeat(50), "if ls; then"], 20
    )
    check cut[0] == EditorColorPairIndex.stringLit

  test "lines read past the cap count as more than one of a budget":
    const cap = 20
    let line = "f(" & "a".repeat(10_000) & ")"
    let buf = newTextBuffer()
    buf.language = SourceLanguage.langJavaScript
    buf.setMaxHighlightLineLength(cap)
    var lines = newSeq[string](300)
    for l in lines.mitems:
      l = line
    discard buf.insertText(BufferPosition(line: 0, column: 0), lines.join("\n"))

    var parsed: int
    discard buf.updateHighlight(1000, parsed)
    check parsed >= 1000
    check buf.incrementalHighlight.settled < 50
    while buf.continueHighlight(1000):
      discard
    check buf.incrementalHighlight.settled == buf.len

    # An edit reads a few lines before it finds the states below unchanged.
    discard buf.insertText(BufferPosition(line: 100, column: 0), "x")
    var ongoing = buf.updateHighlight(100, parsed)
    check parsed < 200
    while ongoing:
      ongoing = buf.continueHighlight(100, parsed)
    check buf.matchesFullParse(cap)

  proc cutLines(count, len: int, open: string, language: SourceLanguage): TextBuffer =
    ## `count` lines past a cap of 20 that leave `open` open there.
    result = newTextBuffer()
    result.language = language
    result.setMaxHighlightLineLength(20)
    let line = open & "a".repeat(len) & (if open == "f(": ")" else: "")
    discard result.insertText(
      BufferPosition(line: 0, column: 0), (line & "\n").repeat(count - 1) & line
    )

  test "cut lines of a language that carries nothing over lines cost one each":
    let buf = cutLines(300, 10_000, "\"a\": 1, ", SourceLanguage.langJson)
    var parsed: int
    discard buf.updateHighlight(200, parsed)
    check parsed == 200
    check buf.incrementalHighlight.settled == 200

  test "lines of a language said to carry nothing over lines carry nothing":
    for language in [SourceLanguage.langJson, SourceLanguage.langLog]:
      for line in [
        "\"a", "\"a\\", "'a", "/* a", "[{(", "\"a\": \"b\\\"", "// a", "a: |", "\\"
      ]:
        checkpoint $language & ": " & line
        let (cut, _) = colorsBelow(language, @[line, "\"a\": 1"], 0)
        let (fresh, _) = colorsBelow(language, @["", "\"a\": 1"], 0)
        check cut == fresh

  test "loading a file reads no more long lines than a budget":
    let path = getTempDir() / "moe_test_long_lines_load.js"
    writeFile(path, ("f(" & "a".repeat(20_000) & ")\n").repeat(300))
    defer:
      removeFile(path)
    let buf = newTextBuffer()
    require buf.loadFile(path).isOk
    check buf.incrementalHighlight.settled in 1 .. 100
    while buf.continueHighlight():
      discard
    check buf.incrementalHighlight.settled == buf.len

  test "an edit among the longest lines is parsed in one call":
    # The lines above the edit are not read again.
    let buf = cutLines(8, MaxStateLineLen - 10, "f(", SourceLanguage.langJavaScript)
    buf.updateHighlight()
    for (row, text) in [(5, "x"), (3, "y"), (4, "z")]:
      discard buf.insertText(BufferPosition(line: row, column: 0), text)
      var parsed: int
      check not buf.updateHighlight(1000, parsed)
      check parsed < 1100

  test "edits during a re-parse of cut lines end as a full parse":
    var r = initRand(42)
    const Pieces = ["`", "/*", "*/", "f(", "${", "}", "x", "\"", "\n", "\n"]
    for round in 0 ..< 60:
      let buf = cutLines(40, 400, "f(", SourceLanguage.langJavaScript)
      var parsed: int
      for edit in 0 ..< 12:
        let
          row = r.rand(buf.len - 1)
          column = r.rand(min(60, buf.getLine(row).len))
        if r.rand(3) == 0 and buf.len > 5:
          discard buf.deleteRange(
            BufferPosition(line: max(0, row - 1), column: 0),
            BufferPosition(line: row, column: 0),
          )
        else:
          discard
            buf.insertText(BufferPosition(line: row, column: column), r.sample(Pieces))
        discard buf.updateHighlight(1 + r.rand(12), parsed)
        for _ in 0 ..< r.rand(3):
          discard buf.continueHighlight(1 + r.rand(12))
      discard buf.updateHighlight(50, parsed)
      while buf.continueHighlight(50):
        discard
      checkpoint "round " & $round
      check buf.matchesFullParse(20)

  test "an edit of several cut lines recolors the rows below them":
    # Few lines are read in one go here, so their states meet the old ones soon.
    let buf = cutLines(60, 20_000, "f(", SourceLanguage.langJavaScript)
    for row in [30, 50]:
      discard buf.insertText(BufferPosition(line: row, column: 0), "x = 1\n")
    buf.updateHighlight()
    check buf.matchesFullParse(20)
    discard buf.beginTransaction()
    for row in [10, 30, 50]:
      discard buf.insertText(BufferPosition(line: row, column: 0), "/* ")
    discard buf.commitTransaction()
    var ongoing = buf.updateHighlight(10)
    while ongoing:
      ongoing = buf.continueHighlight(10)
    check buf.getColorPair(51, 0) == EditorColorPairIndex.longComment
    check buf.matchesFullParse(20)

  test "reserved words set after a load show below cut lines":
    let path = getTempDir() / "moe_test_long_lines_todo.js"
    writeFile(path, ("f(" & "a".repeat(20_000) & ")\n").repeat(150) & "// TODO\n")
    defer:
      removeFile(path)
    let buf = newTextBuffer()
    require buf.loadFile(path).isOk
    buf.setReservedWords(toReservedWords(@["TODO"]))
    while buf.continueHighlight(1000):
      discard
    check buf.getColorPair(150, 3) == EditorColorPairIndex.reservedWord

  test "incremental update stays consistent with a full capped parse":
    const cap = 10
    var buffer = @["# " & "a".repeat(40), "let x = 1", "let y = 2"]
    let (seg0, ls0) = initHighlightIncremental(
      buffer, 0, buffer.high, TokenizerState(), @[], SourceLanguage.langNim, cap
    )
    var segs = seg0
    var ih = parsedCache(ls0)
    # Edit a non-capped line; the capped line above must remain consistent.
    buffer[1] = "let x = 100"
    reparseAndDraw(
      buffer.len,
      proc(i: int): string =
        buffer[i],
      ih,
      segs,
      1,
      @[],
      SourceLanguage.langNim,
      cap,
    )
    let (segFull, _) = initHighlightIncremental(
      buffer, 0, buffer.high, TokenizerState(), @[], SourceLanguage.langNim, cap
    )
    let incrHl = Highlight(colorSegments: segs)
    let fullHl = Highlight(colorSegments: segFull)
    for row in 0 ..< buffer.len:
      for col in 0 ..< buffer[row].len:
        check incrHl.getColorPair(row, col) == fullHl.getColorPair(row, col)

  test "newTextBuffer defaults the cap and updateHighlight honors it":
    var buf = newTextBuffer("# " & "a".repeat(50))
    check buf.maxHighlightLineLength == DefaultMaxHighlightLineLength
    buf.language = SourceLanguage.langNim
    buf.setMaxHighlightLineLength(10)
    buf.updateHighlight()
    check buf.getColorPair(0, 0) == EditorColorPairIndex.comment
    check buf.getColorPair(0, 30) == EditorColorPairIndex.default

  test "loadFile honors the cap on the synchronous initial highlight":
    # Regression: buffer/file_io.loadFile builds the first-chunk highlight
    # directly and must pass maxHighlightLineLength, or a long line in the
    # first chunk is tokenized uncapped on every open/reload (the on-load
    # stall the cap exists to prevent).
    let path = getTempDir() / "moe_test_highlight_cap_load.nim"
    defer:
      removeFile(path)
    writeFile(path, "# " & "a".repeat(50) & "\n")
    var buf = newTextBuffer("")
    buf.setMaxHighlightLineLength(10)
    check buf.loadFile(path).isOk
    check buf.language == SourceLanguage.langNim
    # Built at load time (no updateHighlight call): within the cap stays a
    # comment, past the cap renders as default — proving the load path capped.
    check buf.getColorPair(0, 0) == EditorColorPairIndex.comment
    check buf.getColorPair(0, 30) == EditorColorPairIndex.default

  test "setMaxHighlightLineLength rebuild honors the frame budget":
    # Regression: the rebuild path (cache invalid) used to parse the whole
    # buffer in one call, ignoring the budget. It must chunk under a
    # non-zero budget; unlimited (0) keeps the synchronous rebuild.
    var content = ""
    for i in 0 ..< 3000:
      content.add("let v" & $i & " = " & $i & ";\n")
    var buf = newTextBuffer(content)
    buf.language = SourceLanguage.langRust
    buf.highlightNeedsUpdate = true
    buf.updateHighlight() # unlimited: prime the cache
    check not buf.highlightLeft

    buf.setMaxHighlightLineLength(80) # drops cache, sets highlightNeedsUpdate
    check buf.incrementalHighlight == nil
    discard buf.updateHighlight(1000)
    # First frame parses only one chunk instead of the whole file.
    check buf.incrementalHighlight != nil
    check buf.highlightLeft

    # Successive frames complete it via continueHighlight.
    while buf.continueHighlight(1000):
      discard
    check not buf.highlightLeft

suite "Highlight - Semantic overlay":
  # Small legend used across the tests; index 0=variable, 1=function, 2=type.
  let legend = SemanticTokensLegend(
    tokenTypes: @["variable", "function", "type"], tokenModifiers: @[]
  )
  let colorTab = buildSemanticTypeColorTable(legend)

  proc mkResp(data: seq[int]): JsonNode =
    let arr = newJArray()
    for v in data:
      arr.add(newJInt(v))
    result = %*{"data": arr}

  test "buildSemanticTypeColorTable maps each type once":
    check colorTab.baseColors.len == 3
    check colorTab.baseColors[0] == EditorColorPairIndex.variable
    check colorTab.baseColors[1] == EditorColorPairIndex.function
    check colorTab.baseColors[2] == EditorColorPairIndex.typeName

  test "Empty data leaves an empty overlay":
    let h = Highlight(colorSegments: @[])
    let outcome = applySemanticTokens(h, mkResp(@[]), colorTab, 1)
    check outcome == saoDone
    check h.semantic.len == 0
    check h.semanticContentVersion == 1

  test "Single-row token becomes one overlay entry":
    # [deltaLine=0, deltaStart=2, len=3, type=1(function), mods=0]
    let h = Highlight(colorSegments: @[])
    let outcome = applySemanticTokens(h, mkResp(@[0, 2, 3, 1, 0]), colorTab, 5)
    check outcome == saoDone
    check h.semanticContentVersion == 5
    check h.semantic.len == 1
    check h.semantic[0].tokens.len == 1
    let t = h.semantic[0].tokens[0]
    check t.firstColumn == 2
    check t.length == 3
    check t.color == EditorColorPairIndex.function
    # Overlay wins over empty colorSegments.
    check h.getColorPair(0, 3) == EditorColorPairIndex.function
    check h.getColorPair(0, 5) == EditorColorPairIndex.default

  test "Delta encoding across rows produces separate SemanticOverlayLine":
    # Token A: line 0, col 0, len 2, type 0(variable)
    # Token B: line 2, col 4, len 3, type 2(type)
    let h = Highlight(colorSegments: @[])
    let outcome =
      applySemanticTokens(h, mkResp(@[0, 0, 2, 0, 0, 2, 4, 3, 2, 0]), colorTab, 1)
    check outcome == saoDone
    check h.semantic.len == 2
    check h.semantic[0].tokens[0].color == EditorColorPairIndex.variable
    check h.semantic[2].tokens[0].firstColumn == 4
    check h.semantic[2].tokens[0].color == EditorColorPairIndex.typeName
    # Row 1 has no overlay.
    check h.getColorPair(1, 0) == EditorColorPairIndex.default

  test "Overlay wins over syntax colorSegments":
    let h = Highlight(
      colorSegments: @[
        ColorSegment(
          firstRow: 0,
          firstColumn: 0,
          lastRow: 0,
          lastColumn: 9,
          color: EditorColorPairIndex.keyword,
          style: defaultStyle,
        )
      ]
    )
    # Function token at col 2..4.
    let outcome = applySemanticTokens(h, mkResp(@[0, 2, 3, 1, 0]), colorTab, 1)
    check outcome == saoDone
    check h.getColorPair(0, 0) == EditorColorPairIndex.keyword
    check h.getColorPair(0, 3) == EditorColorPairIndex.function
    check h.getColorPair(0, 5) == EditorColorPairIndex.keyword

  test "Diagnostic overlay beats semantic overlay":
    # Regression: an earlier code path short-circuited on any semantic overlay
    # hit, so a diagnostic on a semantic-token-covered identifier stayed
    # invisible.
    let h = Highlight(colorSegments: @[])
    var diag: DiagnosticOverlayLine
    diag.cells.add(
      DiagnosticOverlayCell(
        firstColumn: 0,
        lastColumn: 9,
        color: EditorColorPairIndex.syntaxCheckErr,
        style: Style(modifiers: {StyleModifier.Undercurl}),
      )
    )
    h.diagnosticOverlay[0] = diag
    let outcome = applySemanticTokens(h, mkResp(@[0, 2, 3, 1, 0]), colorTab, 1)
    check outcome == saoDone
    check h.getColorPair(0, 3) == EditorColorPairIndex.syntaxCheckErr
    check h.getSegmentModifiers(0, 3) == {StyleModifier.Undercurl}

  test "getSegmentModifiers unions overlay + syntax modifiers":
    # Syntax segment has Undercurl (e.g. diagnostic); overlay carries Bold.
    var h = Highlight(
      colorSegments: @[
        ColorSegment(
          firstRow: 0,
          firstColumn: 0,
          lastRow: 0,
          lastColumn: 9,
          color: EditorColorPairIndex.default,
          style: Style(modifiers: {StyleModifier.Undercurl}),
        )
      ]
    )
    var line: SemanticOverlayLine
    line.tokens.add(
      SemanticOverlayToken(
        firstColumn: 2,
        length: 3,
        color: EditorColorPairIndex.function,
        style: Style(modifiers: {StyleModifier.Bold}),
      )
    )
    h.semantic[0] = line
    # Position under the overlay: colour switches, both modifiers survive.
    check h.getColorPair(0, 3) == EditorColorPairIndex.function
    check h.getSegmentModifiers(0, 3) == {StyleModifier.Undercurl, StyleModifier.Bold}
    # Outside the overlay: syntax only.
    check h.getColorPair(0, 6) == EditorColorPairIndex.default
    check h.getSegmentModifiers(0, 6) == {StyleModifier.Undercurl}

  test "Malformed data.len (not multiple of 5) is rejected":
    let h = Highlight(colorSegments: @[])
    h.semantic[0] = SemanticOverlayLine(tokens: @[])
    let outcome = applySemanticTokens(h, mkResp(@[0, 1, 2, 0]), colorTab, 1)
    check outcome == saoRejectedMalformed

  test "Out-of-range deltaLine/deltaStart/length are rejected (no OverflowDefect)":
    let h = Highlight(colorSegments: @[])
    let over = int(high(uint32)) + 1
    check applySemanticTokens(h, mkResp(@[over, 0, 3, 0, 0]), colorTab, 1) ==
      saoRejectedMalformed
    check applySemanticTokens(h, mkResp(@[0, over, 3, 0, 0]), colorTab, 1) ==
      saoRejectedMalformed
    check applySemanticTokens(h, mkResp(@[0, 0, over, 0, 0]), colorTab, 1) ==
      saoRejectedMalformed
    check applySemanticTokens(h, mkResp(@[0, 0, -1, 0, 0]), colorTab, 1) ==
      saoRejectedMalformed

  test "Response above MaxSemanticTokens cap is rejected without decoding":
    let h = Highlight(colorSegments: @[])
    # Craft an over-cap response cheaply: length = cap*5 + 5.
    let overCap = newSeq[int](MaxSemanticTokens * 5 + 5)
    let outcome = applySemanticTokens(h, mkResp(overCap), colorTab, 1)
    check outcome == saoRejectedCap
    # Overlay remains empty; version stays at the "no overlay applied yet"
    # sentinel (-1), distinct from a legitimate contentVersion of 0.
    check h.semantic.len == 0
    check h.semanticContentVersion == -1

  test "Second apply replaces the whole overlay":
    let h = Highlight(colorSegments: @[])
    discard applySemanticTokens(h, mkResp(@[0, 0, 3, 0, 0]), colorTab, 1)
    check h.semantic.len == 1
    # Second response has one token on a different line.
    discard applySemanticTokens(h, mkResp(@[3, 0, 2, 1, 0]), colorTab, 2)
    check h.semantic.len == 1
    check 3 in h.semantic
    check 0 notin h.semantic

  test "Overlay in sync with contentVersion survives incremental reparse":
    # An LSP response applied at the current buffer.contentVersion must not be
    # wiped by a reparse that is not triggered by a real edit.
    var buf = newTextBuffer("let x = 1\nlet y = 2\n")
    buf.language = SourceLanguage.langNim
    buf.updateHighlight()
    check buf.highlight != nil
    let outcome = applySemanticTokens(
      buf.highlight, mkResp(@[0, 4, 1, 1, 0]), colorTab, buf.contentVersion
    )
    check outcome == saoDone
    check buf.highlight.getColorPair(0, 4) == EditorColorPairIndex.function

    # Reparse without an edit: contentVersion unchanged, overlay survives.
    buf.highlightNeedsUpdate = true
    buf.updateHighlight()
    check buf.highlight.semantic.len == 1
    check buf.highlight.getColorPair(0, 4) == EditorColorPairIndex.function

  test "Forward edit preserves overlay via the extmark shift (design doc §6)":
    # Design doc §6: stale-but-close colouring beats flicker on every keystroke.
    # `pushUndoChange` calls `followChange`, which advances
    # `semanticContentVersion` so `updateHighlight`'s fallback clear stays quiet
    # for rows untouched by the edit.
    var buf = newTextBuffer("let x = 1\nlet y = 2\n")
    buf.language = SourceLanguage.langNim
    buf.updateHighlight()
    discard applySemanticTokens(
      buf.highlight, mkResp(@[0, 4, 1, 1, 0]), colorTab, buf.contentVersion
    )
    check buf.highlight.semantic.len == 1
    # Edit on row 1 (col 0) leaves row 0's token untouched.
    check buf.insertText(BufferPosition(line: 1, column: 0), "z").isOk
    buf.updateHighlight()
    check buf.highlight.semantic.len == 1
    check buf.highlight.getColorPair(0, 4) == EditorColorPairIndex.function
    check buf.highlight.semanticContentVersion == buf.contentVersion

  test "Undo triggers the safety-net clear (no extmark inversion)":
    # Undo/redo bypass `pushUndoChange`, so the safety net in
    # `buffer/highlight.updateHighlight` still clears the overlay on version
    # mismatch — this is intentional: undo can reshuffle many lines.
    var buf = newTextBuffer("let x = 1\nlet y = 2\n")
    buf.language = SourceLanguage.langNim
    buf.updateHighlight()
    # Prime an edit so there's something to undo.
    check buf.insertText(BufferPosition(line: 0, column: 0), "a").isOk
    discard applySemanticTokens(
      buf.highlight, mkResp(@[0, 4, 1, 1, 0]), colorTab, buf.contentVersion
    )
    check buf.highlight.semantic.len == 1
    check buf.undo().isOk
    buf.updateHighlight()
    check buf.highlight.semantic.len == 0
    check buf.highlight.getColorPair(0, 4) != EditorColorPairIndex.function

  test "loadFile clears any prior overlay":
    var buf = newTextBuffer("let x = 1\n")
    buf.language = SourceLanguage.langNim
    buf.updateHighlight()
    discard applySemanticTokens(buf.highlight, mkResp(@[0, 4, 1, 1, 0]), colorTab, 7)
    check buf.highlight.semantic.len == 1

    let path = getTempDir() / "moe_test_semantic_overlay_reload.nim"
    defer:
      removeFile(path)
    writeFile(path, "let y = 2\n")
    check buf.loadFile(path).isOk
    # `loadFile` replaces `b.highlight` with a fresh one; overlay is gone.
    check buf.highlight.semantic.len == 0
    check buf.highlight.getColorPair(0, 4) != EditorColorPairIndex.function

  test "Rejected apply preserves the prior overlay":
    let h = Highlight(colorSegments: @[])
    # Prime the overlay with a valid apply.
    discard applySemanticTokens(h, mkResp(@[0, 2, 3, 1, 0]), colorTab, 3)
    check h.semantic.len == 1
    let priorLen = h.semantic[0].tokens.len
    let priorColor = h.semantic[0].tokens[0].color
    let priorVersion = h.semanticContentVersion

    # Malformed response leaves the overlay untouched.
    let outcome = applySemanticTokens(h, mkResp(@[0, 1, 2, 0]), colorTab, 4)
    check outcome == saoRejectedMalformed
    check h.semantic.len == 1
    check h.semantic[0].tokens.len == priorLen
    check h.semantic[0].tokens[0].color == priorColor
    check h.semanticContentVersion == priorVersion

    # Over-cap response also leaves the overlay untouched.
    let overCap = newSeq[int](MaxSemanticTokens * 5 + 5)
    check applySemanticTokens(h, mkResp(overCap), colorTab, 5) == saoRejectedCap
    check h.semantic.len == 1
    check h.semantic[0].tokens[0].color == priorColor
    check h.semanticContentVersion == priorVersion

  test "findOverlayToken boundaries (start / end-exclusive / gap)":
    let h = Highlight(colorSegments: @[])
    # Two tokens: [2..4] variable, [6..8] function. Gap at col 5.
    discard applySemanticTokens(h, mkResp(@[0, 2, 3, 0, 0, 0, 4, 3, 1, 0]), colorTab, 1)
    check h.semantic[0].tokens.len == 2
    # Before the first token.
    check h.getColorPair(0, 0) == EditorColorPairIndex.default
    check h.getColorPair(0, 1) == EditorColorPairIndex.default
    # Exactly at token start.
    check h.getColorPair(0, 2) == EditorColorPairIndex.variable
    # Inside.
    check h.getColorPair(0, 3) == EditorColorPairIndex.variable
    # Last covered column (start + length - 1).
    check h.getColorPair(0, 4) == EditorColorPairIndex.variable
    # Gap between tokens (length is exclusive at the far end).
    check h.getColorPair(0, 5) == EditorColorPairIndex.default
    # Second token.
    check h.getColorPair(0, 6) == EditorColorPairIndex.function
    check h.getColorPair(0, 8) == EditorColorPairIndex.function
    # After all tokens.
    check h.getColorPair(0, 9) == EditorColorPairIndex.default

  test "Multiple tokens on one line stay sorted by firstColumn":
    let h = Highlight(colorSegments: @[])
    # Three in-order tokens on the same line (LSP delta encoding is monotonic).
    discard applySemanticTokens(
      h, mkResp(@[0, 0, 2, 0, 0, 0, 3, 2, 1, 0, 0, 3, 2, 2, 0]), colorTab, 1
    )
    let toks = h.semantic[0].tokens
    check toks.len == 3
    check toks[0].firstColumn < toks[1].firstColumn
    check toks[1].firstColumn < toks[2].firstColumn
    # Distinct colours in position order.
    check toks[0].color == EditorColorPairIndex.variable
    check toks[1].color == EditorColorPairIndex.function
    check toks[2].color == EditorColorPairIndex.typeName

  test "Empty legend preserves prior overlay and rejects":
    # A transiently-empty legend (mid registerCapability) must not wipe the
    # existing colouring.
    let h = Highlight(colorSegments: @[])
    discard applySemanticTokens(h, mkResp(@[0, 0, 3, 0, 0]), colorTab, 1)
    check h.semantic.len == 1
    let priorVersion = h.semanticContentVersion
    let emptyTab = buildSemanticTypeColorTable(
      SemanticTokensLegend(tokenTypes: @[], tokenModifiers: @[])
    )
    let outcome = applySemanticTokens(h, mkResp(@[0, 0, 3, 0, 0]), emptyTab, 2)
    check outcome == saoRejectedNoLegend
    check h.semantic.len == 1
    check h.semanticContentVersion == priorVersion

  test "Unknown tokenType / non-positive length / default-colour type are skipped":
    let h = Highlight(colorSegments: @[])
    # Token A: tokenType=99 (out of range) — skipped.
    # Token B: length=0 — skipped.
    # Token C: tokenType=0(variable), length=2, col=6 — kept.
    # Delta encoding: A@col0 len1, B@col2 len0, C@col6 len2.
    let outcome = applySemanticTokens(
      h, mkResp(@[0, 0, 1, 99, 0, 0, 2, 0, 0, 0, 0, 4, 2, 0, 0]), colorTab, 1
    )
    check outcome == saoDone
    # Only C survives.
    check h.semantic.len == 1
    check h.semantic[0].tokens.len == 1
    check h.semantic[0].tokens[0].firstColumn == 6
    check h.semantic[0].tokens[0].color == EditorColorPairIndex.variable

    # A tokenType that maps to `default` colour is also skipped. Extend the
    # legend so a real (mapped) type is co-located with an unknown-name type
    # that resolves to `default`.
    let legendWithDefault = SemanticTokensLegend(
      tokenTypes: @["variable", "somethingUnknown"], tokenModifiers: @[]
    )
    let tabWithDefault = buildSemanticTypeColorTable(legendWithDefault)
    check tabWithDefault.baseColors[1] == EditorColorPairIndex.default

    let h2 = Highlight(colorSegments: @[])
    # Two tokens: type=1(default) at col 0, type=0(variable) at col 5.
    discard applySemanticTokens(
      h2, mkResp(@[0, 0, 3, 1, 0, 0, 5, 2, 0, 0]), tabWithDefault, 1
    )
    check h2.semantic.len == 1
    check h2.semantic[0].tokens.len == 1
    check h2.semantic[0].tokens[0].firstColumn == 5

  test "Multi-line token splits into per-row entries with getLineRuneCount":
    # Row 0 has 10 runes, row 1 has 8 runes, row 2 has 20 runes.
    let widths = @[10, 8, 20]
    let getLen: LineRuneCountFn = proc(row: int): int {.gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        if row < 0 or row >= widths.len:
          -1
        else:
          widths[row]

    let h = Highlight(colorSegments: @[])
    # length = 4 (row 0 tail) + 1\n + 8 (row 1) + 1\n + 3 (row 2 head) = 17.
    let outcome = applySemanticTokens(h, mkResp(@[0, 6, 17, 1, 0]), colorTab, 1, getLen)
    check outcome == saoDone
    # Row 0: cols 6..9 (4 runes to end of row).
    check h.semantic.len == 3
    check h.semantic[0].tokens.len == 1
    check h.semantic[0].tokens[0].firstColumn == 6
    check h.semantic[0].tokens[0].length == 4
    # Row 1: full row (0..7, 8 runes).
    check h.semantic[1].tokens[0].firstColumn == 0
    check h.semantic[1].tokens[0].length == 8
    # Row 2: 15 - 4 - 8 = 3 remaining runes at col 0.
    check h.semantic[2].tokens[0].firstColumn == 0
    check h.semantic[2].tokens[0].length == 3
    # All three carry the same colour.
    check h.semantic[0].tokens[0].color == EditorColorPairIndex.function
    check h.semantic[1].tokens[0].color == EditorColorPairIndex.function
    check h.semantic[2].tokens[0].color == EditorColorPairIndex.function

  test "Single-line tokens still work when getLineRuneCount is supplied":
    let widths = @[100]
    let getLen: LineRuneCountFn = proc(row: int): int {.gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        if row < 0 or row >= widths.len:
          -1
        else:
          widths[row]
    let h = Highlight(colorSegments: @[])
    discard applySemanticTokens(h, mkResp(@[0, 2, 3, 1, 0]), colorTab, 1, getLen)
    check h.semantic.len == 1
    check h.semantic[0].tokens.len == 1
    check h.semantic[0].tokens[0].firstColumn == 2
    check h.semantic[0].tokens[0].length == 3

  test "Multi-line token clipped when buffer ends mid-token":
    let widths = @[5, 3] # only 2 rows, 8 runes total starting from (0,0)
    let getLen: LineRuneCountFn = proc(row: int): int {.gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        if row < 0 or row >= widths.len:
          -1
        else:
          widths[row]
    let h = Highlight(colorSegments: @[])
    # 20-rune token from (0,0) — buffer runs out at row 2.
    let outcome = applySemanticTokens(h, mkResp(@[0, 0, 20, 1, 0]), colorTab, 1, getLen)
    check outcome == saoDone
    check h.semantic.len == 2
    check h.semantic[0].tokens[0].length == 5
    check h.semantic[1].tokens[0].length == 3

  test "resolveTokenColor uses modifiers (readonly variable -> constParameter)":
    let modLegend = SemanticTokensLegend(
      tokenTypes: @["variable"], tokenModifiers: @["declaration", "readonly", "static"]
    )
    let tab = buildSemanticTypeColorTable(modLegend)
    # No modifiers: base variable colour.
    check tab.resolveTokenColor(0, 0).color == EditorColorPairIndex.variable
    # readonly bit set (bit 1 => value 2): switches to constParameter.
    check tab.resolveTokenColor(0, 2).color == EditorColorPairIndex.constParameter
    # static bit set (bit 2 => value 4): also constParameter.
    check tab.resolveTokenColor(0, 4).color == EditorColorPairIndex.constParameter
    # declaration only (bit 0 => value 1): still base variable.
    check tab.resolveTokenColor(0, 1).color == EditorColorPairIndex.variable
    # Cache hit: second call returns the same colour.
    check tab.resolveTokenColor(0, 2).color == EditorColorPairIndex.constParameter
    # `declaration` maps to Bold style modifier.
    check tab.resolveTokenColor(0, 1).style == {StyleModifier.Bold}

  test "applySemanticTokens threads modifiers through to the overlay":
    let modLegend = SemanticTokensLegend(
      tokenTypes: @["variable"], tokenModifiers: @["declaration", "readonly"]
    )
    let tab = buildSemanticTypeColorTable(modLegend)
    let h = Highlight(colorSegments: @[])
    # tokenModifiers = 2 (bit 1 = readonly)
    discard applySemanticTokens(h, mkResp(@[0, 0, 3, 0, 2]), tab, 1)
    check h.semantic.len == 1
    check h.semantic[0].tokens[0].color == EditorColorPairIndex.constParameter

  test "Empty full-doc reply clears the whole overlay":
    # Per LSP spec, {data: []} means "no tokens in this document" -- the
    # authoritative full-doc reply. Clear the overlay and adopt the reply's
    # contentVersion so ghost tokens don't linger after the server disables
    # semantic tokens or otherwise reports an empty file.
    let h = Highlight(colorSegments: @[])
    discard applySemanticTokens(h, mkResp(@[0, 2, 3, 1, 0]), colorTab, 3)
    check h.semantic.len == 1
    let outcome = applySemanticTokens(h, mkResp(@[]), colorTab, 4)
    check outcome == saoDone
    check h.semantic.len == 0
    check h.semanticContentVersion == 4

  test "Non-JInt entry in data is rejected without corrupting the overlay":
    let h = Highlight(colorSegments: @[])
    discard applySemanticTokens(h, mkResp(@[0, 2, 3, 1, 0]), colorTab, 1)
    let priorLen = h.semantic[0].tokens.len
    # data: [0, "bad", 3, 1, 0] — deltaStart is a JString.
    let badResp = %*{"data": [%0, %"bad", %3, %1, %0]}
    let outcome = applySemanticTokens(h, badResp, colorTab, 2)
    check outcome == saoRejectedMalformed
    check h.semantic[0].tokens.len == priorLen

  test "Multi-line token beyond 64 rows is not truncated (safety cap removed)":
    const rows = 200
    let getLen: LineRuneCountFn = proc(row: int): int {.gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        if row < 0 or row >= rows: -1 else: 10
    let h = Highlight(colorSegments: @[])
    # length: 10 runes per row + 1 UTF-16 per row boundary (newline).
    let outcome = applySemanticTokens(
      h, mkResp(@[0, 0, 10 * rows + (rows - 1), 1, 0]), colorTab, 1, getLen
    )
    check outcome == saoDone
    check h.semantic.len == rows
    check h.semantic[rows - 1].tokens[0].length == 10

  test "Full-doc pathological length is bounded by MaxSemanticTokenRowSpan":
    # Guards against a buggy server sending length=2^31 in a full-doc reply:
    # without a per-token row-span cap the splitter would walk every row of
    # the buffer (500k+) in one frame.
    let getLen: LineRuneCountFn = proc(row: int): int {.gcsafe, raises: [].} =
      # Unbounded synthetic buffer: every row has 1 rune.
      1
    let h = Highlight(colorSegments: @[])
    # length far exceeds MaxSemanticTokenRowSpan; splitter must stop.
    let outcome =
      applySemanticTokens(h, mkResp(@[0, 0, 1_000_000, 1, 0]), colorTab, 1, getLen)
    check outcome == saoDone
    # start row + up to MaxSemanticTokenRowSpan wrap rows.
    check h.semantic.len <= MaxSemanticTokenRowSpan + 1
    check h.semantic.len >= 2 # at least the wrap loop ran

  test "Stale-position multi-line token whose start is past EOL is dropped":
    let widths = @[3, 10]
    let getLen: LineRuneCountFn = proc(row: int): int {.gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        if row < 0 or row >= widths.len:
          -1
        else:
          widths[row]
    let h = Highlight(colorSegments: @[])
    let outcome = applySemanticTokens(h, mkResp(@[0, 5, 4, 1, 0]), colorTab, 1, getLen)
    check outcome == saoDone
    check h.semantic.len == 0

  test "Negative modBitmask returns default without poisoning the cache":
    # Negative bitmasks are spec violations. resolveTokenColor bails to
    # `default` (rather than folding into the zero-modifier base colour) and
    # never touches the modifier cache so a subsequent legitimate call still
    # resolves. Production callers (applySemanticTokens) reject the whole
    # response before this fallback fires; this exercises the direct API.
    let modLegend = SemanticTokensLegend(
      tokenTypes: @["variable"], tokenModifiers: @["declaration", "readonly"]
    )
    let tab = buildSemanticTypeColorTable(modLegend)
    check tab.resolveTokenColor(0, -1).color == EditorColorPairIndex.default
    check tab.resolveTokenColor(0, -1 shl 5).color == EditorColorPairIndex.default
    # Cache was not poisoned: a subsequent legitimate call still resolves.
    check tab.resolveTokenColor(0, 2).color == EditorColorPairIndex.constParameter

  test "Range-scoped apply preserves overlay entries outside the range":
    let h = Highlight(colorSegments: @[])
    # Prime rows 0 and 5 with a full-document apply.
    discard applySemanticTokens(h, mkResp(@[0, 0, 2, 0, 0, 5, 0, 3, 1, 0]), colorTab, 1)
    check h.semantic.len == 2
    check 0 in h.semantic
    check 5 in h.semantic
    # Range reply for rows 4..6 with a new token on row 5.
    let outcome =
      applySemanticTokens(h, mkResp(@[5, 0, 2, 2, 0]), colorTab, 2, nil, 4, 6)
    check outcome == saoDone
    # Row 0 (outside range) is preserved; row 5 is replaced.
    check 0 in h.semantic
    check h.semantic[0].tokens[0].color == EditorColorPairIndex.variable
    check 5 in h.semantic
    check h.semantic[5].tokens[0].color == EditorColorPairIndex.typeName

  test "Range-scoped empty reply clears the range but preserves outside rows":
    let h = Highlight(colorSegments: @[])
    discard applySemanticTokens(h, mkResp(@[0, 0, 2, 0, 0, 5, 0, 3, 1, 0]), colorTab, 1)
    discard applySemanticTokens(h, mkResp(@[]), colorTab, 2, nil, 4, 6)
    check 0 in h.semantic
    check 5 notin h.semantic

  test "Full-document empty reply clears the whole overlay":
    let h = Highlight(colorSegments: @[])
    discard applySemanticTokens(h, mkResp(@[0, 2, 3, 1, 0]), colorTab, 1)
    check h.semantic.len == 1
    discard applySemanticTokens(h, mkResp(@[]), colorTab, 2)
    check h.semantic.len == 0
    check h.semanticContentVersion == 2

  test "SemanticTypeColorTable retains its legend for invalidation checks":
    # LspIntegration.getSemanticTypeColorTable compares `cached.legend` to the
    # current server legend and rebuilds on mismatch. Guard that field.
    let legA = SemanticTokensLegend(tokenTypes: @["variable"], tokenModifiers: @[])
    let legB = SemanticTokensLegend(tokenTypes: @["function"], tokenModifiers: @[])
    let tabA = buildSemanticTypeColorTable(legA)
    check tabA.legend == legA
    check tabA.legend != legB

  test "In-flight edit race: apply with request-time version drops on next reparse":
    # Simulates the real caller race: user edits BEFORE the response arrives.
    # processSemanticTokensResponse must stamp with the REQUEST-time contentVersion
    # (captured when the request was sent) so updateHighlight's stale-drop fires
    # once buffer.contentVersion has advanced past that stamp. Passing the
    # response-time contentVersion instead would falsely mark the overlay fresh
    # and leave wrong-position colours until the next edit or response.
    var buf = newTextBuffer("let x = 1\nlet y = 2\n")
    buf.language = SourceLanguage.langNim
    buf.updateHighlight()
    let requestVersion = buf.contentVersion
    # Edit BEFORE the apply — simulates the buffer advancing while the LSP
    # request is in flight.
    check buf.insertText(BufferPosition(line: 1, column: 0), "z").isOk
    check buf.contentVersion > requestVersion
    # Apply with the OLDER (request-time) version, as the fixed caller does.
    let outcome = applySemanticTokens(
      buf.highlight, mkResp(@[0, 4, 1, 1, 0]), colorTab, requestVersion
    )
    check outcome == saoDone
    # Overlay is present but stamped with the older version.
    check buf.highlight.semantic.len == 1
    check buf.highlight.semanticContentVersion == requestVersion
    # updateHighlight's stale-drop fires because semanticContentVersion !=
    # buf.contentVersion, closing the visible-frame gap.
    buf.updateHighlight()
    check buf.highlight.semantic.len == 0

  test "Multi-line token starting exactly at EOL is dropped (F3)":
    # Guard is `>=` so a token whose start equals firstRowLen never enters the
    # split loop. The old `>` guard would push the token onto row+1 with a
    # wrong colour.
    let widths = @[5, 10]
    let getLen: LineRuneCountFn = proc(row: int): int {.gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        if row < 0 or row >= widths.len:
          -1
        else:
          widths[row]
    let h = Highlight(colorSegments: @[])
    # Token starts at (row=0, col=5) with length=4. col == firstRowLen(5).
    let outcome = applySemanticTokens(h, mkResp(@[0, 5, 4, 1, 0]), colorTab, 1, getLen)
    check outcome == saoDone
    # Neither row 0 nor row 1 should carry this token.
    check h.semantic.len == 0

  test "Multi-line splitter terminates on empty rows (F3 safety)":
    # A 10-rune buffer where every row is empty. A malformed token from a
    # buggy server (length=100 starting at row 0 col 0) must not iterate the
    # whole buffer at availOnRow=0 per row.
    const rows = 500
    let getLen: LineRuneCountFn = proc(row: int): int {.gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        if row < 0 or row >= rows: -1 else: 0
    let h = Highlight(colorSegments: @[])
    # Empty first row: EOL guard drops the token (currentChar 0 >= firstRowLen 0).
    let outcome =
      applySemanticTokens(h, mkResp(@[0, 0, 100, 1, 0]), colorTab, 1, getLen)
    check outcome == saoDone
    check h.semantic.len == 0

  test "Negative deltaLine is rejected as malformed (F8)":
    let h = Highlight(colorSegments: @[])
    let outcome = applySemanticTokens(h, mkResp(@[-1, 0, 2, 1, 0]), colorTab, 1)
    check outcome == saoRejectedMalformed

  test "Negative deltaStart is rejected as malformed (F8)":
    let h = Highlight(colorSegments: @[])
    let outcome = applySemanticTokens(h, mkResp(@[0, -1, 2, 1, 0]), colorTab, 1)
    check outcome == saoRejectedMalformed

  test "Range apply preserves older semanticContentVersion when outside rows retained (F5)":
    # Prior full-doc apply populated rows 0 and 5 at version=5. A later range
    # apply for rows 4..6 at version=7 leaves row 0 in place; its coords are
    # still for version 5, so the OVERALL overlay is only as fresh as row 0.
    # Stamping the newer 7 would defeat updateHighlight's stale-drop on the
    # next edit.
    let h = Highlight(colorSegments: @[])
    discard applySemanticTokens(h, mkResp(@[0, 0, 2, 0, 0, 5, 0, 3, 1, 0]), colorTab, 5)
    check h.semantic.len == 2
    check h.semanticContentVersion == 5
    # Range reply for rows 4..6 with a new token on row 5.
    let outcome =
      applySemanticTokens(h, mkResp(@[5, 0, 2, 2, 0]), colorTab, 7, nil, 4, 6)
    check outcome == saoDone
    check 0 in h.semantic
    check 5 in h.semantic
    # Stamp stays at 5 (the age of the surviving outside-range row).
    check h.semanticContentVersion == 5

  test "Range apply adopts new version when overlay had no outside rows (F5)":
    # No prior outside rows -> the range apply's rows are the only rows;
    # they're fresh at the new version, so the stamp advances.
    let h = Highlight(colorSegments: @[])
    let outcome =
      applySemanticTokens(h, mkResp(@[5, 0, 2, 2, 0]), colorTab, 7, nil, 4, 6)
    check outcome == saoDone
    check h.semantic.len == 1
    check h.semanticContentVersion == 7

  test "Empty range reply preserves stamp when outside rows retained (F5)":
    # Full-doc apply populates rows 0 and 5 at version=5.
    let h = Highlight(colorSegments: @[])
    discard applySemanticTokens(h, mkResp(@[0, 0, 2, 0, 0, 5, 0, 3, 1, 0]), colorTab, 5)
    check h.semanticContentVersion == 5
    # Empty range reply for rows 4..6 clears row 5 but preserves row 0.
    let outcome = applySemanticTokens(h, mkResp(@[]), colorTab, 8, nil, 4, 6)
    check outcome == saoDone
    check 0 in h.semantic
    check 5 notin h.semantic
    # Stamp stays at 5 because row 0 (older data) still lives here.
    check h.semanticContentVersion == 5

  test "Multi-line unroll + overlapping single-line token stays disjoint":
    # A spec-noncompliant server (or a moe wrap that collides with a real
    # single-line token further along the same row) can produce two tokens
    # on the same row that overlap. `addOverlayToken` must truncate the
    # earlier one so `findOverlayToken`'s binary search stays correct.
    let widths = @[20, 20, 20]
    let getLen: LineRuneCountFn = proc(row: int): int {.gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        if row < 0 or row >= widths.len:
          -1
        else:
          widths[row]

    let h = Highlight(colorSegments: @[])
    # A: length = 3*20 + 2 newlines = 62. B: single-line at (row=2, col=15).
    let outcome = applySemanticTokens(
      h, mkResp(@[0, 0, 62, 0, 0, 2, 15, 3, 1, 0]), colorTab, 1, getLen
    )
    check outcome == saoDone
    # Three disjoint segments on row 2: A_head [0..14], B [15..17], A_tail [18..19].
    check h.semantic[2].tokens.len == 3
    let t0 = h.semantic[2].tokens[0]
    let t1 = h.semantic[2].tokens[1]
    let t2 = h.semantic[2].tokens[2]
    check t0.firstColumn + t0.length <= t1.firstColumn
    check t1.firstColumn + t1.length <= t2.firstColumn
    check t0.firstColumn == 0
    check t0.length == 15
    check t0.color == EditorColorPairIndex.variable
    check t1.firstColumn == 15
    check t1.length == 3
    check t1.color == EditorColorPairIndex.function
    check t2.firstColumn == 18
    check t2.length == 2
    check t2.color == EditorColorPairIndex.variable
    # getColorPair returns the right token for every column, including the tail.
    check h.getColorPair(2, 14) == EditorColorPairIndex.variable
    check h.getColorPair(2, 15) == EditorColorPairIndex.function
    check h.getColorPair(2, 17) == EditorColorPairIndex.function
    check h.getColorPair(2, 18) == EditorColorPairIndex.variable
    check h.getColorPair(2, 19) == EditorColorPairIndex.variable

  test "UTF-16 deltaStart is converted to rune index when getLineText is supplied":
    # Line: "let <U+1F600> = 1"  ('let '=4 runes, U+1F600=1 rune (2 UTF-16
    # units), ' = 1'=4 runes) -> 9 runes total / 10 UTF-16 units.
    # Server sends token for '=' at UTF-16 col 6 length 1. Without conversion
    # this lands at rune col 6 (' '), off by one; with conversion at rune 5.
    let lineText: LineTextFn = proc(row: int): string {.gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        if row == 0: "let \u{1F600} = 1" else: ""
    let lineRunes: LineRuneCountFn = proc(row: int): int {.gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        if row == 0: 9 else: -1

    let h = Highlight(colorSegments: @[])
    let outcome = applySemanticTokens(
      h, mkResp(@[0, 6, 1, 1, 0]), colorTab, 1, lineRunes, -1, -1, lineText
    )
    check outcome == saoDone
    check h.semantic[0].tokens.len == 1
    check h.semantic[0].tokens[0].firstColumn == 5
    check h.semantic[0].tokens[0].length == 1

  test "Multi-line token with getLineText still unrolls across rows":
    # Regression: earlier code clamped applyLen to the start row's rune count
    # when getLineText was supplied, defeating the multi-line splitter for the
    # production caller (which always supplies both callbacks).
    let widths = @[5, 5, 5]
    let getLen: LineRuneCountFn = proc(row: int): int {.gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        if row < 0 or row >= widths.len:
          -1
        else:
          widths[row]
    let lineText: LineTextFn = proc(row: int): string {.gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        if row == 0:
          "hello"
        elif row == 1:
          "world"
        elif row == 2:
          "again"
        else:
          ""

    let h = Highlight(colorSegments: @[])
    # length = 4 ("ello") + 1\n + 5 ("world") + 1\n + 3 ("aga") = 14.
    let outcome = applySemanticTokens(
      h, mkResp(@[0, 1, 14, 1, 0]), colorTab, 1, getLen, -1, -1, lineText
    )
    check outcome == saoDone
    check h.semantic.len == 3
    check h.semantic[0].tokens[0].firstColumn == 1
    check h.semantic[0].tokens[0].length == 4
    check h.semantic[0].tokens[0].color == EditorColorPairIndex.function
    check h.semantic[1].tokens[0].firstColumn == 0
    check h.semantic[1].tokens[0].length == 5
    check h.semantic[1].tokens[0].color == EditorColorPairIndex.function
    check h.semantic[2].tokens[0].firstColumn == 0
    check h.semantic[2].tokens[0].length == 3
    check h.semantic[2].tokens[0].color == EditorColorPairIndex.function

  test "Multi-line token with getLineText and non-BMP start row unrolls correctly":
    # Start row contains a non-BMP character (emoji): UTF-16 length differs
    # from rune length. Later rows are ASCII. The overflow-as-runes approx
    # keeps the splitter working; the residual off-by-few on wrap rows is
    # only for non-BMP characters in those wrap rows (none here).
    let getLen: LineRuneCountFn = proc(row: int): int {.gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        if row == 0:
          5
        elif row == 1:
          5
        else:
          -1
    let lineText: LineTextFn = proc(row: int): string {.gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        if row == 0:
          "he\u{1F600}lo" # 5 runes, 6 UTF-16 units
        elif row == 1:
          "world" # 5 runes, 5 UTF-16 units
        else:
          ""

    let h = Highlight(colorSegments: @[])
    # length = 6 ("he😀lo" UTF-16) + 1\n + 5 ("world") = 12.
    let outcome = applySemanticTokens(
      h, mkResp(@[0, 0, 12, 1, 0]), colorTab, 1, getLen, -1, -1, lineText
    )
    check outcome == saoDone
    check h.semantic.len == 2
    check h.semantic[0].tokens[0].firstColumn == 0
    check h.semantic[0].tokens[0].length == 5
    check h.semantic[1].tokens[0].firstColumn == 0
    check h.semantic[1].tokens[0].length == 5

  test "Multi-line token length includes the \\n boundary per LSP spec":
    # multilineTokenSupport=true: server counts each \n as 1 UTF-16 unit.
    # A token from row 0 col 0 with length 6 covers "hello" (5) + \n (1),
    # ending exactly at row 1's start — row 1 gets no paint.
    let widths = @[5, 5]
    let getLen: LineRuneCountFn = proc(row: int): int {.gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        if row < 0 or row >= widths.len:
          -1
        else:
          widths[row]
    let lineText: LineTextFn = proc(row: int): string {.gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        if row == 0:
          "hello"
        elif row == 1:
          "world"
        else:
          ""

    block ends_on_newline:
      let h = Highlight(colorSegments: @[])
      let outcome = applySemanticTokens(
        h, mkResp(@[0, 0, 6, 1, 0]), colorTab, 1, getLen, -1, -1, lineText
      )
      check outcome == saoDone
      check h.semantic.len == 1
      check h.semantic[0].tokens[0].length == 5

    block one_past_newline:
      let h = Highlight(colorSegments: @[])
      let outcome = applySemanticTokens(
        h, mkResp(@[0, 0, 7, 1, 0]), colorTab, 1, getLen, -1, -1, lineText
      )
      check outcome == saoDone
      check h.semantic.len == 2
      check h.semantic[0].tokens[0].length == 5
      check h.semantic[1].tokens[0].firstColumn == 0
      check h.semantic[1].tokens[0].length == 1

  test "Legend swap between two non-empty legends wipes prior overlay":
    # A range-scoped apply under L2 would otherwise leave rows outside the
    # request range coloured against L1's index-to-name mapping. Verify the
    # full prior overlay is dropped when the current legend differs.
    let legendA = SemanticTokensLegend(
      tokenTypes: @["variable", "function", "type"], tokenModifiers: @[]
    )
    let tabA = buildSemanticTypeColorTable(legendA)
    let h = Highlight(colorSegments: @[])
    # Populate rows 0 and 5 under legend A.
    discard applySemanticTokens(h, mkResp(@[0, 0, 2, 0, 0, 5, 0, 3, 1, 0]), tabA, 1)
    check h.semantic.len == 2

    # Server dynamically re-registers with a permuted legend B.
    let legendB = SemanticTokensLegend(
      tokenTypes: @["function", "type", "variable"], tokenModifiers: @[]
    )
    let tabB = buildSemanticTypeColorTable(legendB)
    # Range apply under B for rows 4..6 (only touches row 5).
    let outcome = applySemanticTokens(h, mkResp(@[5, 0, 2, 0, 0]), tabB, 2, nil, 4, 6)
    check outcome == saoDone
    # Row 0 (under legend A) is wiped by the legend-swap detection. Only the
    # newly applied row 5 under B survives.
    check 0 notin h.semantic
    check 5 in h.semantic
    check h.semantic[5].tokens[0].color == EditorColorPairIndex.function

  test "Mid-parse rejection under legend swap preserves prior overlay":
    # Regression: legend-swap wipe used to fire BEFORE the parse loop, so a
    # malformed byte mid-response wiped the whole prior overlay across the
    # buffer even though the caller expects rejected replies to preserve state.
    let legendA = SemanticTokensLegend(
      tokenTypes: @["variable", "function", "type"], tokenModifiers: @[]
    )
    let legendB = SemanticTokensLegend(
      tokenTypes: @["function", "type", "variable"], tokenModifiers: @[]
    )
    let tabA = buildSemanticTypeColorTable(legendA)
    let tabB = buildSemanticTypeColorTable(legendB)
    let h = Highlight(colorSegments: @[])
    # Populate under legend A.
    discard applySemanticTokens(h, mkResp(@[0, 0, 2, 0, 0, 5, 0, 3, 1, 0]), tabA, 1)
    check h.semantic.len == 2
    let priorVersion = h.semanticContentVersion
    # Response under legend B whose data is well-formed prefix but ends
    # on a non-multiple-of-5 tail -- rejected as malformed.
    let outcome = applySemanticTokens(h, mkResp(@[0, 0, 2, 0, 0, 5, 0, 3, 1]), tabB, 5)
    check outcome == saoRejectedMalformed
    # Prior overlay must survive; semanticLegend must NOT have flipped to B.
    check h.semantic.len == 2
    check h.semanticContentVersion == priorVersion
    check h.semanticLegend == legendA
    check h.semantic[0].tokens[0].color == EditorColorPairIndex.variable
    check h.semantic[5].tokens[0].color == EditorColorPairIndex.function

  test "Mid-parse non-JInt rejection under legend swap preserves prior overlay":
    # Same class as above, but the malformed byte fires inside the token
    # loop (line/deltaStart/etc kind check), not from the up-front length
    # check. Deferred legend-swap must not have mutated highlight yet.
    let legendA = SemanticTokensLegend(
      tokenTypes: @["variable", "function", "type"], tokenModifiers: @[]
    )
    let legendB = SemanticTokensLegend(
      tokenTypes: @["function", "type", "variable"], tokenModifiers: @[]
    )
    let tabA = buildSemanticTypeColorTable(legendA)
    let tabB = buildSemanticTypeColorTable(legendB)
    let h = Highlight(colorSegments: @[])
    discard applySemanticTokens(h, mkResp(@[0, 0, 2, 0, 0]), tabA, 1)
    check h.semantic.len == 1
    # Second token in the data array has a JString deltaStart.
    let badResp = %*{"data": [%0, %0, %2, %0, %0, %0, %"bad", %2, %1, %0]}
    let outcome = applySemanticTokens(h, badResp, tabB, 2)
    check outcome == saoRejectedMalformed
    check h.semantic.len == 1
    check h.semanticLegend == legendA
    check h.semantic[0].tokens[0].color == EditorColorPairIndex.variable

  test "Empty range reply against empty legend rejects noLegend and preserves rows":
    # Regression: empty-reply branch used to run BEFORE the noLegend check,
    # so a transiently-empty legend + empty range reply would delete rows in
    # the range and advance the version. Now the noLegend check fires first.
    let h = Highlight(colorSegments: @[])
    # Prime rows 0 and 5 with a real legend.
    discard applySemanticTokens(h, mkResp(@[0, 0, 2, 0, 0, 5, 0, 3, 1, 0]), colorTab, 1)
    check h.semantic.len == 2
    let priorVersion = h.semanticContentVersion
    let emptyTab = buildSemanticTypeColorTable(
      SemanticTokensLegend(tokenTypes: @[], tokenModifiers: @[])
    )
    # Empty range reply against empty legend -> rejected, no mutation.
    check applySemanticTokens(h, mkResp(@[]), emptyTab, 5, nil, 4, 6) ==
      saoRejectedNoLegend
    check h.semantic.len == 2
    check h.semanticContentVersion == priorVersion
    # Empty full-doc reply against empty legend -> rejected, no mutation.
    check applySemanticTokens(h, mkResp(@[]), emptyTab, 5) == saoRejectedNoLegend
    check h.semantic.len == 2
    check h.semanticContentVersion == priorVersion

  test "XOR range args (one -1, one non-negative) is rejected as malformed":
    let h = Highlight(colorSegments: @[])
    # Populate first so we can check the overlay was NOT mutated.
    discard applySemanticTokens(h, mkResp(@[0, 0, 2, 0, 0]), colorTab, 1)
    check h.semantic.len == 1
    let priorVersion = h.semanticContentVersion
    # (5, -1): first is a range, last is full-doc sentinel -> malformed.
    check applySemanticTokens(h, mkResp(@[5, 0, 2, 1, 0]), colorTab, 2, nil, 5, -1) ==
      saoRejectedMalformed
    check applySemanticTokens(h, mkResp(@[5, 0, 2, 1, 0]), colorTab, 2, nil, -1, 5) ==
      saoRejectedMalformed
    # Prior overlay preserved on both.
    check h.semantic.len == 1
    check h.semanticContentVersion == priorVersion

  test "Two later tokens carve two holes in a multi-line unroll":
    # Recursive splitting: A spans row 1 fully; B and C are two disjoint
    # single-line tokens carving holes into A on row 1. Expected: A_head,
    # B, A_mid, C, A_tail.
    let widths = @[20, 20]
    let getLen: LineRuneCountFn = proc(row: int): int {.gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        if row < 0 or row >= widths.len:
          -1
        else:
          widths[row]

    let h = Highlight(colorSegments: @[])
    # A: 2*20 + 1 newline = 41. B/C: single-line on row 1.
    let outcome = applySemanticTokens(
      h, mkResp(@[0, 0, 41, 0, 0, 1, 5, 3, 1, 0, 0, 5, 3, 2, 0]), colorTab, 1, getLen
    )
    check outcome == saoDone
    check h.semantic[1].tokens.len == 5
    check h.semantic[1].tokens[0].firstColumn == 0
    check h.semantic[1].tokens[0].length == 5
    check h.semantic[1].tokens[0].color == EditorColorPairIndex.variable
    check h.semantic[1].tokens[1].firstColumn == 5
    check h.semantic[1].tokens[1].length == 3
    check h.semantic[1].tokens[1].color == EditorColorPairIndex.function
    check h.semantic[1].tokens[2].firstColumn == 8
    check h.semantic[1].tokens[2].length == 2
    check h.semantic[1].tokens[2].color == EditorColorPairIndex.variable
    check h.semantic[1].tokens[3].firstColumn == 10
    check h.semantic[1].tokens[3].length == 3
    check h.semantic[1].tokens[3].color == EditorColorPairIndex.typeName
    check h.semantic[1].tokens[4].firstColumn == 13
    check h.semantic[1].tokens[4].length == 7
    check h.semantic[1].tokens[4].color == EditorColorPairIndex.variable

  test "Multi-line unroll fully consumed by a later same-start token":
    # Degenerate case exercised via applySemanticTokens: two tokens whose
    # positions collide at the same starting column on a wrap row. Prior
    # token would truncate to length 0 -> dropped.
    let widths = @[20, 20]
    let getLen: LineRuneCountFn = proc(row: int): int {.gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        if row < 0 or row >= widths.len:
          -1
        else:
          widths[row]

    let h = Highlight(colorSegments: @[])
    # A: 2*20 + 1 newline = 41. B collides at (row=1, col=0).
    let outcome = applySemanticTokens(
      h, mkResp(@[0, 0, 41, 0, 0, 1, 0, 3, 1, 0]), colorTab, 1, getLen
    )
    check outcome == saoDone
    check h.semantic[1].tokens.len == 2
    check h.semantic[1].tokens[0].firstColumn == 0
    check h.semantic[1].tokens[0].length == 3
    check h.semantic[1].tokens[0].color == EditorColorPairIndex.function
    check h.semantic[1].tokens[1].firstColumn == 3
    check h.semantic[1].tokens[1].length == 17
    check h.semantic[1].tokens[1].color == EditorColorPairIndex.variable

  test "Multi-line splitter continues past an empty middle row":
    # Regression: an empty middle row (blank line inside a block comment or
    # heredoc) used to break out of the splitter and drop every subsequent
    # row of the same multi-line token.
    let widths = @[10, 0, 15]
    let getLen: LineRuneCountFn = proc(row: int): int {.gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        if row < 0 or row >= widths.len:
          -1
        else:
          widths[row]

    let h = Highlight(colorSegments: @[])
    # Row 0: 10, row 1: empty, row 2: 15. length = 25 content + 2 newlines = 27.
    let outcome = applySemanticTokens(h, mkResp(@[0, 0, 27, 0, 0]), colorTab, 1, getLen)
    check outcome == saoDone
    check 0 in h.semantic
    check 2 in h.semantic
    check h.semantic[0].tokens[0].length == 10
    check h.semantic[2].tokens[0].length == 15

  test "Three-way same-row overlap keeps the sorted-disjoint invariant":
    # Regression: addOverlayToken only inspected tokens[^1], so a multi-line
    # unroll interleaved with two same-row single tokens produced overlapping
    # segments that broke findOverlayToken's binary search.
    let widths = @[20, 20]
    let getLen: LineRuneCountFn = proc(row: int): int {.gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        if row < 0 or row >= widths.len:
          -1
        else:
          widths[row]

    let h = Highlight(colorSegments: @[])
    # A: 2*20 + 1 newline = 41. B, C overlap on row 1.
    let outcome = applySemanticTokens(
      h, mkResp(@[0, 0, 41, 0, 0, 1, 5, 3, 1, 0, 0, 2, 3, 2, 0]), colorTab, 1, getLen
    )
    check outcome == saoDone
    let toks = h.semantic[1].tokens
    # Verify strictly sorted, strictly disjoint.
    for i in 0 ..< toks.high:
      check toks[i].firstColumn + toks[i].length <= toks[i + 1].firstColumn

  test "Row token count is capped at MaxSemanticTokensPerRow":
    # Bounds addOverlayToken slow-path cost: without the cap, a non-compliant
    # server sending many overlapping tokens on one row incurs O(k^2) work.
    let h = Highlight(colorSegments: @[])
    let n = MaxSemanticTokensPerRow + 128
    var data = newSeqOfCap[int](n * 5)
    # First token at (row=0, col=0, len=1); each subsequent one is disjoint at
    # the next column (deltaStart=1). Fast-path adds hit the cap; excess drops.
    data.add(@[0, 0, 1, 0, 0])
    for i in 1 ..< n:
      data.add(@[0, 1, 1, 0, 0])
    let outcome = applySemanticTokens(h, mkResp(data), colorTab, 1)
    check outcome == saoDone
    check h.semantic[0].tokens.len == MaxSemanticTokensPerRow

  test "Modifier `declaration` unions StyleModifier.Bold into overlay":
    let modLegend =
      SemanticTokensLegend(tokenTypes: @["variable"], tokenModifiers: @["declaration"])
    let tab = buildSemanticTypeColorTable(modLegend)
    let h = Highlight(colorSegments: @[])
    # deltaLine=0, deltaStart=0, length=3, tokenType=0 (variable),
    # tokenModifiers=1 (declaration bit).
    let outcome = applySemanticTokens(h, mkResp(@[0, 0, 3, 0, 1]), tab, 1)
    check outcome == saoDone
    check h.getSegmentModifiers(0, 0) == {StyleModifier.Bold}

  test "Inverted range (first > last) is rejected as malformed":
    let h = Highlight(colorSegments: @[])
    let outcome =
      applySemanticTokens(h, mkResp(@[0, 0, 2, 0, 0]), colorTab, 1, nil, 50, 10)
    check outcome == saoRejectedMalformed

  test "Negative tokenModifiers is rejected as malformed":
    let h = Highlight(colorSegments: @[])
    # tokenModifiers = -1 (spec violation).
    let outcome = applySemanticTokens(h, mkResp(@[0, 0, 2, 0, -1]), colorTab, 1)
    check outcome == saoRejectedMalformed
    # Overlay unchanged, sentinel preserved.
    check h.semantic.len == 0
    check h.semanticContentVersion == -1

  test "tokenModifiers past uint32 range is rejected as malformed":
    # (type<<32)|mods cache key would silently truncate; reject up front.
    let h = Highlight(colorSegments: @[])
    let bigMod = int(high(uint32)) + 1
    let outcome = applySemanticTokens(h, mkResp(@[0, 0, 2, 0, bigMod]), colorTab, 1)
    check outcome == saoRejectedMalformed

  test "No-legend response is reported before mod-5 check":
    # A transiently-empty legend must surface as saoRejectedNoLegend even when
    # the response is simultaneously malformed (length not a multiple of 5).
    let emptyLegend = SemanticTokensLegend(tokenTypes: @[], tokenModifiers: @[])
    let emptyTab = buildSemanticTypeColorTable(emptyLegend)
    let h = Highlight(colorSegments: @[])
    let outcome = applySemanticTokens(h, mkResp(@[0, 0, 2, 0]), emptyTab, 1)
    check outcome == saoRejectedNoLegend

  test "Fresh Highlight starts with semanticContentVersion == -1 sentinel":
    let h = Highlight(colorSegments: @[])
    check h.semanticContentVersion == -1
    # A contentVersion of 0 (fresh newTextBuffer) can still successfully apply.
    discard applySemanticTokens(h, mkResp(@[0, 0, 3, 0, 0]), colorTab, 0)
    check h.semanticContentVersion == 0

  test "Multi-line UTF-16 wrap distributes overflow per row not as runes":
    # Regression: applyLen fallback added UTF-16 overflow to a rune count and
    # split by runes, over-counting when wrap rows had non-BMP characters. The
    # new per-row conversion consumes exact UTF-16 units per wrap row.
    let widths = @[3, 3]
    let getLen: LineRuneCountFn = proc(row: int): int {.gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        if row < 0 or row >= widths.len:
          -1
        else:
          widths[row]
    # Row 0: 3 ASCII runes (3 UTF-16 units).
    # Row 1: emoji + ASCII = 3 runes but 4 UTF-16 units (surrogate pair).
    let lineText: LineTextFn = proc(row: int): string {.gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        if row == 0:
          "abc"
        elif row == 1:
          "\u{1F600}xy"
        else:
          ""

    let h = Highlight(colorSegments: @[])
    # length = 3 (row 0) + 1\n + 4 (row 1 UTF-16 = 3 runes) = 8.
    let outcome = applySemanticTokens(
      h, mkResp(@[0, 0, 8, 1, 0]), colorTab, 1, getLen, -1, -1, lineText
    )
    check outcome == saoDone
    check h.semantic[0].tokens[0].length == 3
    check h.semantic[1].tokens[0].length == 3

  test "getLineText without getLineRuneCount caps at start-row runes":
    # No splitter callback: paint the start-row portion only rather than
    # stamping a phantom oversized overlay entry pinned to `currentLine`.
    let lineText: LineTextFn = proc(row: int): string {.gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        if row == 0:
          "abc" # 3 runes, 3 UTF-16 units
        else:
          ""

    let h = Highlight(colorSegments: @[])
    # Length = 10 UTF-16 units spilling past start row; nil splitter callback.
    let outcome = applySemanticTokens(
      h, mkResp(@[0, 0, 10, 1, 0]), colorTab, 1, nil, -1, -1, lineText
    )
    check outcome == saoDone
    # Only row 0 gets an overlay; length is clipped to the row's rune count.
    check h.semantic.len == 1
    check 0 in h.semantic
    check h.semantic[0].tokens[0].length <= 3

  test "Small token inside a carved multi-line unroll keeps middle token's color":
    # Regression: addOverlayToken's back-walk assumed only the outermost prior
    # could extend past `newEnd`, so the tail was coloured from whichever prior
    # was walked first. When state was [A_head, B, A_tail] (a multi-line wrap
    # A carved by an inner single-line token B) and a smaller C landed inside
    # B, cols between C.end and B.end were painted A.color instead of B.color.
    let widths = @[10, 20]
    let getLen: LineRuneCountFn = proc(row: int): int {.gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        if row < 0 or row >= widths.len:
          -1
        else:
          widths[row]

    let h = Highlight(colorSegments: @[])
    # A: 10 + 20 + 1 newline = 31. B carves A on row 1; C lands inside B.
    let outcome = applySemanticTokens(
      h, mkResp(@[0, 0, 31, 0, 0, 1, 5, 10, 1, 0, 0, 2, 2, 2, 0]), colorTab, 1, getLen
    )
    check outcome == saoDone
    let toks = h.semantic[1].tokens
    # Sorted-disjoint invariant.
    for i in 0 ..< toks.high:
      check toks[i].firstColumn + toks[i].length <= toks[i + 1].firstColumn
    check toks.len == 5
    check toks[0].firstColumn == 0
    check toks[0].length == 5
    check toks[0].color == EditorColorPairIndex.variable
    check toks[1].firstColumn == 5
    check toks[1].length == 2
    check toks[1].color == EditorColorPairIndex.function
    check toks[2].firstColumn == 7
    check toks[2].length == 2
    check toks[2].color == EditorColorPairIndex.typeName
    # The regression: this segment must be B (function), not A (variable).
    check toks[3].firstColumn == 9
    check toks[3].length == 6
    check toks[3].color == EditorColorPairIndex.function
    check toks[4].firstColumn == 15
    check toks[4].length == 5
    check toks[4].color == EditorColorPairIndex.variable
    # getColorPair spot-checks around the previously-miscoloured span.
    check h.getColorPair(1, 9) == EditorColorPairIndex.function
    check h.getColorPair(1, 14) == EditorColorPairIndex.function
    check h.getColorPair(1, 15) == EditorColorPairIndex.variable

suite "Highlight - Semantic overlay edit shift":
  # Helpers to build a Highlight with a known overlay so shift semantics can
  # be exercised without going through the full applySemanticTokens path.
  proc mkTok(
      col, len: int, color = EditorColorPairIndex.function
  ): SemanticOverlayToken =
    SemanticOverlayToken(
      firstColumn: col, length: len, color: color, style: defaultStyle
    )

  proc mkH(rows: openArray[(int, seq[SemanticOverlayToken])], version = 42): Highlight =
    result = Highlight(colorSegments: @[])
    for (row, toks) in rows:
      result.semantic[row] = SemanticOverlayLine(tokens: toks)
    result.semanticContentVersion = version

  proc edit(
      start, oldEnd, newEnd: (int, int), rowsAt = raBelow, guessed = false
  ): SpanEdit =
    SpanEdit(
      start: BufferPosition(line: start[0], column: start[1]),
      oldEnd: BufferPosition(line: oldEnd[0], column: oldEnd[1]),
      newEnd: BufferPosition(line: newEnd[0], column: newEnd[1]),
      rowsAt: rowsAt,
      guessed: guessed,
    )

  test "an insert in a line shifts the tokens after it":
    let h = mkH({0: @[mkTok(2, 3), mkTok(10, 4)]})
    h.semanticMoveAcross(edit((0, 5), (0, 5), (0, 7)))
    check h.semantic[0].tokens.len == 2
    check h.semantic[0].tokens[0].firstColumn == 2 # untouched
    check h.semantic[0].tokens[0].length == 3
    check h.semantic[0].tokens[1].firstColumn == 12 # shifted by +2
    check h.semantic[0].tokens[1].length == 4

  test "a deletion in a line shifts the tokens after it and drops one it cuts":
    # Row 0: tokens at [0..2), [5..9), [12..15). Delete [6..9).
    # [5..9) is cut and drops. [12..15) shifts to [9..12).
    let h = mkH({0: @[mkTok(0, 2), mkTok(5, 4), mkTok(12, 3)]})
    h.semanticMoveAcross(edit((0, 6), (0, 9), (0, 6)))
    check h.semantic[0].tokens.len == 2
    check h.semantic[0].tokens[0].firstColumn == 0
    check h.semantic[0].tokens[1].firstColumn == 9
    check h.semantic[0].tokens[1].length == 3

  test "a token across an insertion is dropped":
    let h = mkH({0: @[mkTok(4, 6)]})
    h.semanticMoveAcross(edit((0, 6), (0, 6), (0, 8)))
    check not h.semantic.hasKey(0)

  test "a token inside a deletion is dropped":
    let h = mkH({0: @[mkTok(6, 2), mkTok(12, 1)]})
    h.semanticMoveAcross(edit((0, 5), (0, 10), (0, 5)))
    check h.semantic[0].tokens.len == 1
    check h.semantic[0].tokens[0].firstColumn == 7

  test "an edit on a row with no tokens leaves the others alone":
    let h = mkH({0: @[mkTok(0, 5)]})
    h.semanticMoveAcross(edit((9, 0), (9, 0), (9, 2)))
    check h.semantic.len == 1
    check h.semantic[0].tokens[0].firstColumn == 0

  test "a split keeps the tokens before it and takes those after it down":
    let h = mkH({0: @[mkTok(0, 3), mkTok(5, 3)], 3: @[mkTok(1, 2)]})
    h.semanticMoveAcross(edit((0, 4), (0, 4), (1, 0)))
    check h.semantic[0].tokens.len == 1
    check h.semantic[0].tokens[0].firstColumn == 0
    check h.semantic[1].tokens.len == 1
    check h.semantic[1].tokens[0].firstColumn == 1
    check not h.semantic.hasKey(3)
    check h.semantic[4].tokens[0].firstColumn == 1

  test "a join brings the tokens after it up and shifts the rows below":
    let h =
      mkH({0: @[mkTok(0, 3)], 5: @[mkTok(0, 2)], 6: @[mkTok(1, 2)], 9: @[mkTok(2, 4)]})
    h.semanticMoveAcross(edit((5, 4), (6, 0), (5, 4)))
    check h.semantic.hasKey(0)
    check h.semantic[5].tokens.len == 2
    check h.semantic[5].tokens[0].firstColumn == 0
    check h.semantic[5].tokens[1].firstColumn == 5
    check not h.semantic.hasKey(6)
    check not h.semantic.hasKey(9)
    check h.semantic[8].tokens[0].firstColumn == 2

  test "rows deleted across drop the tokens between":
    # From (5, 1) to (7, 2): row 6 goes, and only what follows (7, 2) stays.
    let h = mkH(
      {
        5: @[mkTok(0, 1), mkTok(2, 2)],
        6: @[mkTok(0, 2)],
        7: @[mkTok(0, 1), mkTok(4, 2)],
      }
    )
    h.semanticMoveAcross(edit((5, 1), (7, 2), (5, 1)))
    check h.semantic[5].tokens.len == 2
    check h.semantic[5].tokens[0].firstColumn == 0
    check h.semantic[5].tokens[1].firstColumn == 3
    check not h.semantic.hasKey(6)
    check not h.semantic.hasKey(7)

  test "a whole row inserted shifts the rows from it down":
    let h = mkH({0: @[mkTok(0, 2)], 2: @[mkTok(1, 3)], 4: @[mkTok(5, 2)]})
    h.semanticMoveAcross(edit((2, 0), (2, 0), (3, 0), rowsAt = raStart))
    check h.semantic.hasKey(0) # unchanged
    check not h.semantic.hasKey(2)
    check h.semantic[3].tokens[0].firstColumn == 1
    check h.semantic[5].tokens[0].firstColumn == 5

  test "a whole row deleted drops its tokens and shifts the rows below up":
    let h = mkH({0: @[mkTok(0, 2)], 2: @[mkTok(1, 3)], 5: @[mkTok(5, 2)]})
    h.semanticMoveAcross(edit((2, 0), (3, 0), (2, 0), rowsAt = raStart))
    check h.semantic.hasKey(0)
    check not h.semantic.hasKey(2)
    check h.semantic[4].tokens[0].firstColumn == 5

  test "a rewritten line drops only the tokens in what changed":
    let h = mkH({0: @[mkTok(0, 2)], 3: @[mkTok(0, 1), mkTok(2, 1), mkTok(5, 2)]})
    h.semanticMoveAcross(edit((3, 1), (3, 4), (3, 2), guessed = true))
    check h.semantic.hasKey(0)
    check h.semantic[3].tokens.len == 2
    check h.semantic[3].tokens[0].firstColumn == 0
    check h.semantic[3].tokens[1].firstColumn == 3

  test "no-op on empty overlay":
    let h = Highlight(colorSegments: @[])
    h.semanticMoveAcross(edit((1, 0), (3, 0), (5, 0)))
    check h.semantic.len == 0

  # Integration: verify pushUndoChange -> followChange keeps
  # the overlay consistent so updateHighlight's fallback clear stays quiet.
  test "insertText integration keeps unaffected rows and shifts columns":
    let b = newTextBuffer("hello\nworld\nfoo bar\n")
    b.highlight.semantic[0] = SemanticOverlayLine(tokens: @[mkTok(0, 5)])
    b.highlight.semantic[1] = SemanticOverlayLine(tokens: @[mkTok(0, 5)])
    b.highlight.semantic[2] = SemanticOverlayLine(tokens: @[mkTok(4, 3)])
    b.highlight.semanticContentVersion = b.contentVersion
    let priorVersion = b.contentVersion
    # Insert "XX" at row 1, col 2. Row 1 token straddles col 2 → dropped.
    let r = b.insertText(BufferPosition(line: 1, column: 2), "XX")
    check r.isOk
    check b.contentVersion > priorVersion
    check b.highlight.semanticContentVersion == b.contentVersion
    check b.highlight.semantic.hasKey(0) # untouched
    check not b.highlight.semantic.hasKey(1) # straddler dropped
    check b.highlight.semantic.hasKey(2) # untouched
    check b.highlight.semantic[2].tokens[0].firstColumn == 4

  test "insertText with newline shifts rows below down":
    let b = newTextBuffer("hello\nworld\nfoo bar\n")
    b.highlight.semantic[0] = SemanticOverlayLine(tokens: @[mkTok(0, 5)])
    b.highlight.semantic[2] = SemanticOverlayLine(tokens: @[mkTok(4, 3)])
    b.highlight.semanticContentVersion = b.contentVersion
    # Split row 0 at col 3 by inserting \n. Row 0 -> row 0 (kept truncated),
    # rows >= 1 shift by +1.
    let r = b.insertText(BufferPosition(line: 0, column: 3), "\n")
    check r.isOk
    check b.highlight.semanticContentVersion == b.contentVersion
    check not b.highlight.semantic.hasKey(0) # the token across the split drops
    check not b.highlight.semantic.hasKey(2) # was shifted away
    check b.highlight.semantic.hasKey(3) # row 2 -> row 3
    check b.highlight.semantic[3].tokens[0].firstColumn == 4

  test "an insert that merged a character drops the tokens on its row":
    # A lead byte left waiting on the line completes over the insertion, so
    # the tokens there no longer sit at the columns they say.
    let b = newTextBuffer("\xF0ab\nfoo")
    b.highlight.semantic[0] = SemanticOverlayLine(tokens: @[mkTok(1, 1)])
    b.highlight.semantic[1] = SemanticOverlayLine(tokens: @[mkTok(0, 3)])
    b.highlight.semanticContentVersion = b.contentVersion
    check b.insertText(BufferPosition(line: 0, column: 1), "\x9F\x98\x81").isOk
    check b.highlight.semanticContentVersion == b.contentVersion
    check not b.highlight.semantic.hasKey(0)
    check b.highlight.semantic[1].tokens[0].firstColumn == 0

  test "deleteLine integration drops that row and shifts below up":
    let b = newTextBuffer("aa\nbb\ncc\ndd\n")
    b.highlight.semantic[1] = SemanticOverlayLine(tokens: @[mkTok(0, 2)])
    b.highlight.semantic[3] = SemanticOverlayLine(tokens: @[mkTok(0, 2)])
    b.highlight.semanticContentVersion = b.contentVersion
    let r = b.deleteLine(1)
    check r.isOk
    check b.highlight.semanticContentVersion == b.contentVersion
    check not b.highlight.semantic.hasKey(1)
    check not b.highlight.semantic.hasKey(3)
    check b.highlight.semantic.hasKey(2) # row 3 -> row 2

  test "replaceLine integration clears only that row":
    let b = newTextBuffer("aa\nbb\ncc\n")
    b.highlight.semantic[0] = SemanticOverlayLine(tokens: @[mkTok(0, 2)])
    b.highlight.semantic[1] = SemanticOverlayLine(tokens: @[mkTok(0, 2)])
    b.highlight.semantic[2] = SemanticOverlayLine(tokens: @[mkTok(0, 2)])
    b.highlight.semanticContentVersion = b.contentVersion
    let r = b.replaceLine(1, "zz")
    check r.isOk
    check b.highlight.semanticContentVersion == b.contentVersion
    check b.highlight.semantic.hasKey(0)
    check not b.highlight.semantic.hasKey(1)
    check b.highlight.semantic.hasKey(2)

  test "deleteRange spanning multiple lines collapses and shifts below":
    let b = newTextBuffer("aa\nbb\ncc\ndd\nee\n")
    b.highlight.semantic[0] = SemanticOverlayLine(tokens: @[mkTok(0, 2)])
    b.highlight.semantic[1] = SemanticOverlayLine(tokens: @[mkTok(0, 2)])
    b.highlight.semantic[2] = SemanticOverlayLine(tokens: @[mkTok(0, 2)])
    b.highlight.semantic[4] = SemanticOverlayLine(tokens: @[mkTok(0, 2)])
    b.highlight.semanticContentVersion = b.contentVersion
    # Delete from (1,0) to (2,1) inclusive — collapses row 1 and 2.
    let r = b.deleteRange(
      BufferPosition(line: 1, column: 0), BufferPosition(line: 2, column: 1)
    )
    check r.isOk
    check b.highlight.semanticContentVersion == b.contentVersion
    check b.highlight.semantic.hasKey(0)
    check not b.highlight.semantic.hasKey(1)
    check not b.highlight.semantic.hasKey(2)
    check not b.highlight.semantic.hasKey(4)
    check b.highlight.semantic.hasKey(3) # row 4 -> row 3

  test "many edits at once land where one at a time puts them":
    # The batch shifts the overlay in one pass; it has to agree with the
    # per-edit move for every mix of in-line edits, splits, joins and whole
    # rows, including two edits that meet on one line.
    var rng = initRand(20261110)
    for iteration in 0 ..< 2000:
      var rows: seq[(int, seq[SemanticOverlayToken])]
      for row in 0 ..< 12:
        if rng.rand(2) > 0:
          var toks: seq[SemanticOverlayToken]
          var col = rng.rand(2)
          for _ in 0 .. rng.rand(3):
            let len = 1 + rng.rand(3)
            toks.add mkTok(col, len)
            col += len + rng.rand(3)
          rows.add (row, toks)
      var
        edits: seq[SpanEdit]
        at = (0, 0)
      for _ in 0 .. rng.rand(6):
        let start =
          if rng.rand(1) == 0:
            (at[0], at[1] + rng.rand(4))
          else:
            (at[0] + 1 + rng.rand(2), rng.rand(6))
        let wholeRows = rng.rand(3) == 0
        var e: SpanEdit
        if wholeRows:
          e = edit(
            (start[0], 0),
            (start[0] + rng.rand(2), 0),
            (start[0] + rng.rand(2), 0),
            rowsAt = raStart,
          )
        else:
          let oldEnd =
            if rng.rand(1) == 0:
              (start[0], start[1] + rng.rand(4))
            else:
              (start[0] + 1 + rng.rand(1), rng.rand(6))
          let newEnd =
            if rng.rand(1) == 0:
              (start[0], start[1] + rng.rand(4))
            else:
              (start[0] + 1 + rng.rand(1), rng.rand(6))
          e = edit(start, oldEnd, newEnd)
        edits.add e
        at = (e.newEnd.line, e.newEnd.column)
      let
        batch = mkH(rows)
        each = mkH(rows)
      batch.semanticMoveAcross(edits)
      for e in edits:
        each.semanticMoveAcross(e)
      check batch.semantic == each.semantic

suite "Highlight - diagnosticOverlay read path":
  # These construct a Highlight directly with only diagnosticOverlay populated
  # (no baked syntaxCheck* segments) so the read-time overlay path is exercised
  # in isolation from the bake. When Phase 3 removes the bake, existing
  # behavioural tests keep passing only if this path is correct.

  test "overlay-only single-line hit returns color and Undercurl":
    let h = Highlight(colorSegments: @[])
    var line: DiagnosticOverlayLine
    line.cells.add(
      DiagnosticOverlayCell(
        firstColumn: 2,
        lastColumn: 4,
        color: EditorColorPairIndex.syntaxCheckErr,
        style: Style(modifiers: {StyleModifier.Undercurl}),
      )
    )
    h.diagnosticOverlay[0] = line

    check h.getColorPair(0, 1) == EditorColorPairIndex.default
    check h.getColorPair(0, 2) == EditorColorPairIndex.syntaxCheckErr
    check h.getColorPair(0, 4) == EditorColorPairIndex.syntaxCheckErr
    check h.getColorPair(0, 5) == EditorColorPairIndex.default

    check h.getSegmentModifiers(0, 2) == {StyleModifier.Undercurl}
    check h.getSegmentModifiers(0, 5) == {}

  test "overlay-only overlapping cells: last cell wins":
    let h = Highlight(colorSegments: @[])
    var line: DiagnosticOverlayLine
    line.cells.add(
      DiagnosticOverlayCell(
        firstColumn: 0,
        lastColumn: 4,
        color: EditorColorPairIndex.syntaxCheckErr,
        style: Style(modifiers: {StyleModifier.Undercurl}),
      )
    )
    line.cells.add(
      DiagnosticOverlayCell(
        firstColumn: 2,
        lastColumn: 7,
        color: EditorColorPairIndex.syntaxCheckWarn,
        style: Style(modifiers: {StyleModifier.Undercurl}),
      )
    )
    h.diagnosticOverlay[0] = line

    check h.getColorPair(0, 0) == EditorColorPairIndex.syntaxCheckErr
    check h.getColorPair(0, 3) == EditorColorPairIndex.syntaxCheckWarn
    check h.getColorPair(0, 7) == EditorColorPairIndex.syntaxCheckWarn

  test "overlay beats semantic overlay":
    let h = Highlight(colorSegments: @[])
    var sem: SemanticOverlayLine
    sem.tokens.add(
      SemanticOverlayToken(
        firstColumn: 0,
        length: 5,
        color: EditorColorPairIndex.function,
        style: Style(modifiers: {StyleModifier.Bold}),
      )
    )
    h.semantic[0] = sem

    var diag: DiagnosticOverlayLine
    diag.cells.add(
      DiagnosticOverlayCell(
        firstColumn: 1,
        lastColumn: 3,
        color: EditorColorPairIndex.syntaxCheckErr,
        style: Style(modifiers: {StyleModifier.Undercurl}),
      )
    )
    h.diagnosticOverlay[0] = diag

    # Inside diagnostic: colour is diag, modifiers union with semantic.
    check h.getColorPair(0, 2) == EditorColorPairIndex.syntaxCheckErr
    check h.getSegmentModifiers(0, 2) == {StyleModifier.Undercurl, StyleModifier.Bold}
    # Outside diagnostic but inside semantic: semantic wins.
    check h.getColorPair(0, 4) == EditorColorPairIndex.function
    check h.getSegmentModifiers(0, 4) == {StyleModifier.Bold}

  test "overlay with lastColumn=int.high covers row to end":
    let h = Highlight(colorSegments: @[])
    var line: DiagnosticOverlayLine
    line.cells.add(
      DiagnosticOverlayCell(
        firstColumn: 3,
        lastColumn: int.high,
        color: EditorColorPairIndex.syntaxCheckErr,
        style: Style(modifiers: {StyleModifier.Undercurl}),
      )
    )
    h.diagnosticOverlay[1] = line

    check h.getColorPair(1, 2) == EditorColorPairIndex.default
    check h.getColorPair(1, 3) == EditorColorPairIndex.syntaxCheckErr
    check h.getColorPair(1, 10_000) == EditorColorPairIndex.syntaxCheckErr

  test "applyDiagnosticHighlights populates diagnosticOverlay":
    # Sanity: the write path in buffer/markers.nim projects buffer.diagnostics
    # onto the per-row overlay in addition to the bake.
    let buf = newTextBuffer("line0\nline1\nline2\nline3")
    buf.language = SourceLanguage.langNone
    buf.setDiagnostics(
      dsrcLsp,
      @[
        BufferDiagnostic(
          startLine: 0,
          startCol: 2,
          endLine: 2,
          endCol: 3,
          severity: bdsError,
          message: "multi-line",
        )
      ],
    )
    buf.diagnosticsDirty = true
    buf.highlightNeedsUpdate = true
    buf.updateHighlight()

    check 0 in buf.highlight.diagnosticOverlay
    check 1 in buf.highlight.diagnosticOverlay
    check 2 in buf.highlight.diagnosticOverlay
    check 3 notin buf.highlight.diagnosticOverlay

    check buf.highlight.diagnosticOverlay[0].cells[0].firstColumn == 2
    check buf.highlight.diagnosticOverlay[0].cells[0].lastColumn == int.high
    check buf.highlight.diagnosticOverlay[1].cells[0].firstColumn == 0
    check buf.highlight.diagnosticOverlay[1].cells[0].lastColumn == int.high
    check buf.highlight.diagnosticOverlay[2].cells[0].firstColumn == 0
    check buf.highlight.diagnosticOverlay[2].cells[0].lastColumn == 2

suite "Highlight - Nim lexer wiring":
  test "Nim keywords highlighted correctly":
    let buffer = @["proc main() = discard"]
    let h = initHighlight(buffer, @[], SourceLanguage.langNim)

    var foundKeyword = false
    for seg in h.colorSegments:
      if seg.color == EditorColorPairIndex.keyword:
        foundKeyword = true
        break
    check foundKeyword

  test "a nim code block does not truncate the rest of a markdown buffer":
    let buffer =
      @["# Title", "", "```nim", "proc main() = discard", "```", "", "## After"]
    let h = initHighlight(buffer, @[], SourceLanguage.langMarkdown)

    var lastRow = -1
    for seg in h.colorSegments:
      if seg.lastRow > lastRow:
        lastRow = seg.lastRow
    check lastRow == buffer.high

suite "Highlight: literal colors":
  let segment = ColorSegment(
    firstRow: 0,
    firstColumn: 0,
    lastRow: 0,
    lastColumn: 2,
    color: EditorColorPairIndex.default,
    style: Style(fg: ColorValue(kind: Indexed256, indexed256: 1'u8)),
  )

  test "the style is the segment's, and blank outside the segments":
    let hl = Highlight(colorSegments: @[segment], literalColors: true)

    check hl.literalStyleAt(0, 0) == segment.style
    check hl.literalStyleAt(5, 0) == Style()

suite "Highlight - a NUL in a line":
  # The tokenizers take a NUL for the end of their input.
  proc keywordRows(h: Highlight): seq[int] =
    for seg in h.colorSegments:
      if seg.color == EditorColorPairIndex.keyword:
        result.add seg.firstRow

  test "the lines after it are still highlighted":
    let h = initHighlight(@["let a\0b = 1", "fn main"], @[], SourceLanguage.langRust)
    check 1 in h.keywordRows

  test "incremental highlighting reads past it too":
    let (str, _) = buildBufferStrCapped(@["a\0b", "c\0"], 0, 1, 0)
    check str == "a b\nc \n"
    let (capped, _) = buildBufferStrCapped(@["a\0bcdef"], 0, 0, 3)
    check capped == "a b\n"

suite "Highlight - a missing highlight takes the parse cache with it":
  proc loadRust(buf: TextBuffer, name: string, n: int): string =
    result = getTempDir() / name
    var content = ""
    for i in 0 ..< n:
      content.add("let v" & $i & " = " & $i & ";\n")
    writeFile(result, content)
    discard buf.loadFile(result)

  proc checkRebuilds(buf: TextBuffer) =
    check buf.highlight != nil
    check buf.incrementalHighlight == nil
    check buf.highlightNeedsUpdate
    buf.updateHighlight()
    var lines = newSeq[string](buf.len)
    for i in 0 ..< buf.len:
      lines[i] = buf.getLine(i)
    checkMatchesFullParse(lines, buf.drawnSegments, SourceLanguage.langRust)

  test "continueHighlight drops a re-parse in flight":
    var buf = newTextBuffer()
    let path = buf.loadRust("moe_test_nil_highlight_flight.rs", 2500)
    defer:
      removeFile(path)
    while buf.continueHighlight(1000):
      discard
    discard buf.beginTransaction()
    discard buf.insert(0, "/* inserted")
    discard buf.commitTransaction()
    check buf.updateHighlight(100)

    buf.highlight = nil
    check not buf.continueHighlight(100)
    buf.checkRebuilds()

  test "continueHighlight drops a progressive load":
    var buf = newTextBuffer()
    let path = buf.loadRust("moe_test_nil_highlight_load.rs", 2500)
    defer:
      removeFile(path)
    check buf.highlightLeft

    buf.highlight = nil
    check not buf.continueHighlight(1000)
    buf.checkRebuilds()

  test "a utility buffer is left alone":
    var buf = newTextBuffer()
    buf.isUtilityBuffer = true
    buf.highlight = nil
    buf.highlightNeedsUpdate = false
    check not buf.continueHighlight()
    check not buf.continueHighlight(1000)
    check buf.highlight == nil
    check not buf.highlightNeedsUpdate

suite "Highlight - replaceSegments":
  proc rowSeg(row: int): ColorSegment =
    ColorSegment(
      firstRow: row,
      lastRow: row,
      color: EditorColorPairIndex.default,
      style: defaultStyle,
    )

  proc rows(segs: openArray[ColorSegment]): seq[int] =
    for s in segs:
      result.add(s.firstRow)

  test "replaceSegments matches slicing and joining":
    var rng = initRand(3)
    for _ in 0 ..< 300:
      var segs: seq[ColorSegment]
      for i in 0 ..< rng.rand(0 .. 12):
        segs.add(rowSeg(i))
      let
        first = rng.rand(0 .. segs.len)
        last = rng.rand(first .. segs.len)
      var repl: seq[ColorSegment]
      for i in 0 ..< rng.rand(0 .. 6):
        repl.add(rowSeg(100 + i))
      let expected = segs[0 ..< first].rows & repl.rows & segs[last .. ^1].rows
      segs.replaceSegments(first, last, repl)
      check segs.rows == expected

suite "Highlight - shell heredoc at a chunk boundary":
  # A chunk that ends right after a `<<EOF` line never reads the line break
  # that starts the body, so the next chunk must not resume from its state.
  proc sameAsFullParse(
      lines: seq[string], segs: seq[ColorSegment], lang: SourceLanguage
  ): bool =
    let
      incr = Highlight(colorSegments: segs)
      full = initHighlight(lines, @[], lang)
    for row in 0 ..< lines.len:
      for col in 0 ..< lines[row].len:
        if incr.getColorPair(row, col) != full.getColorPair(row, col):
          return false
    true

  proc placedAt(
      row: int, tail: openArray[string], head: openArray[string] = []
  ): seq[string] =
    ## `tail` placed so that its first line lands on row `row`.
    result.add head
    while result.len < row:
      result.add "echo line" & $result.len
    result.add tail

  const
    Heredoc = ["cat <<EOF", "  if (x) {", "EOF", "echo after", "if true; then"]
    ContinuedHeredoc = ["cat <<EOF \\", "  | grep x", "  if (x) {", "EOF", "echo after"]

  proc reparsedFromTop(lines: seq[string], lang: SourceLanguage): bool =
    ## Insert a line at the top and parse every chunk below it again.
    var buffer = lines
    let (seg0, ls0) =
      initHighlightIncremental(buffer, 0, buffer.high, TokenizerState(), @[], lang)
    var
      segs = seg0
      ih = parsedCache(ls0)
    ih.reuseNothingFrom(0)
    buffer.insert("echo inserted", 0)
    reparseAndDraw(
      buffer.len,
      proc(i: int): string =
        buffer[i],
      ih,
      segs,
      0,
      @[],
      lang,
    )
    sameAsFullParse(buffer, segs, lang)

  test "a re-parse chunk ending on the heredoc's first line":
    for row in ChunkSize - 4 .. ChunkSize:
      check reparsedFromTop(placedAt(row, Heredoc), langBash)
      check reparsedFromTop(placedAt(row, ContinuedHeredoc), langBash)
      check reparsedFromTop(placedAt(row, Heredoc), langZsh)

  test "a heredoc in a Markdown code block at a re-parse chunk's end":
    for row in ChunkSize - 4 .. ChunkSize:
      check reparsedFromTop(
        placedAt(row, @Heredoc & "```", head = ["# title", "```sh"]), langMarkdown
      )

  proc loaded(lines: seq[string], ext: string): TextBuffer =
    ## `lines` loaded from a file named with `ext`, before any progressive tick.
    let path = getTempDir() / ("moe_test_heredoc_chunk" & ext)
    defer:
      removeFile(path)
    writeFile(path, lines.join("\n") & "\n")
    result = newTextBuffer()
    discard result.loadFile(path)

  proc frontier(buf: TextBuffer): int =
    buf.incrementalHighlight.settled - 1

  proc finishedAsFullParse(buf: TextBuffer, budget: int, lang: SourceLanguage): bool =
    ## Runs the progressive load to the end, then compares with a full parse.
    while buf.continueHighlight(budget):
      discard
    var lines = newSeq[string](buf.len)
    for i in 0 ..< buf.len:
      lines[i] = buf.getLine(i)
    buf.syntaxLanguage == lang and sameAsFullParse(lines, buf.drawnSegments, lang)

  let initialFrontier = loaded(placedAt(5000, []), ".sh").frontier

  test "the initial load's chunk ending on the heredoc's first line":
    for row in initialFrontier - 1 .. initialFrontier + 1:
      for (lang, ext) in [(langBash, ".sh"), (langZsh, ".zsh")]:
        let buf = loaded(placedAt(row, Heredoc), ext)
        check buf.frontier == initialFrontier
        check buf.finishedAsFullParse(0, lang)

      let buf =
        loaded(placedAt(row, @Heredoc & "```", head = ["# title", "```sh"]), ".md")
      check buf.frontier == initialFrontier
      check buf.finishedAsFullParse(0, langMarkdown)

  test "a budgeted load resuming at a heredoc's pending marker":
    # The rewind before a tick and the window cap after it; a `\` chain longer
    # than the budget rewinds deeper than one tick's lines.
    const Budget = 8
    var chain = @["cat <<EOF \\"]
    for _ in 1 .. 3 * Budget:
      chain.add "  | grep x \\"
    chain.add ["  | sort", "  if (x) {", "EOF", "echo after", "if true; then"]

    var buf = loaded(placedAt(5000, []), ".sh")
    discard buf.continueHighlight(Budget)
    let firstTickEnd = buf.frontier

    for row in initialFrontier - 1 .. firstTickEnd + 1:
      buf = loaded(placedAt(row, Heredoc), ".sh")
      check buf.frontier == initialFrontier
      check buf.finishedAsFullParse(Budget, langBash)

    # Every header row that puts a line of the chain on the initial chunk's
    # last row, `| sort` (whose line break starts the body) included, plus one
    # row on either side.
    for row in initialFrontier - chain.len + 4 .. initialFrontier + 1:
      buf = loaded(placedAt(row, chain), ".sh")
      check buf.frontier == initialFrontier
      check buf.finishedAsFullParse(Budget, langBash)

suite "initHighlight: Java word colors":
  test "literals, primitive types and keywords take their own colors":
    let h =
      initHighlight(@["return true null int String"], @[], SourceLanguage.langJava)

    proc colorAt(column: int): EditorColorPairIndex =
      for s in h.colorSegments:
        if s.firstRow == 0 and column in s.firstColumn .. s.lastColumn:
          return s.color

    check colorAt(0) == EditorColorPairIndex.keyword
    check colorAt(7) == EditorColorPairIndex.boolean
    check colorAt(12) == EditorColorPairIndex.boolean
    check colorAt(17) == EditorColorPairIndex.builtinType
    check colorAt(21) == EditorColorPairIndex.identifier

suite "Highlight - CSS state at a line break Markdown takes":
  test "The state entering a line holds no code of the line before":
    # In a css code block Markdown lexes the line break, not the CSS lexer.
    let
      (_, withCode) = initHighlightIncrementalFromStr(
        "```css\n.a {\n  b: c;\n  d: e;\n}\n```",
        0,
        5,
        TokenizerState(),
        @[],
        SourceLanguage.langMarkdown,
      )
      (_, blankLine) = initHighlightIncrementalFromStr(
        "```css\n.a {\n  b: c;\n\n  d: e;\n}\n```",
        0,
        6,
        TokenizerState(),
        @[],
        SourceLanguage.langMarkdown,
      )
    check not withCode[2].lang.css.codeOnLine
    check withCode[2] == blankLine[3]

suite "Highlight - CSS state inside a comment over lines":
  test "The state inside a comment does not hang on the code after it":
    # The state entering line 2, inside the comment, must not depend on `: c`.
    let
      (_, withCode) = initHighlightIncrementalFromStr(
        ".a {\n  b /* x\n  */ : c\n}",
        0,
        3,
        TokenizerState(),
        @[],
        SourceLanguage.langCss,
      )
      (_, withoutCode) = initHighlightIncrementalFromStr(
        ".a {\n  b /* x\n  */\n}", 0, 3, TokenizerState(), @[], SourceLanguage.langCss
      )
    check withCode[1].state == gtLongComment
    check not withCode[1].lang.css.codeOnLine
    check withCode[1] == withoutCode[1]

suite "initHighlightIncrementalFromStr - line states with and without colors":
  test "A reserved word that starts a comment's line changes no state":
    let words = toReservedWords(@["TODO"])
    for (text, language) in [
      ("/*\nTODO: x\n*/\nint a;\n", langC),
      ("\"\"\"\nTODO x\n\"\"\"\nx = 1\n", langPython),
      ("#[\nTODO x\n]#\nlet a = 1\n", langNim),
      ("a:\n  b: |\n    x\n# TODO\nc: 1\n", langYaml),
    ]:
      let last = text.count('\n')
      let colored = initHighlightIncrementalFromStr(
        text, 0, last, TokenizerState(), words, language
      )
      let plain = initHighlightIncrementalFromStr(
        text, 0, last, TokenizerState(), words, language, colors = false
      )
      check plain.segments.len == 0
      check plain.lineStates == colored.lineStates
