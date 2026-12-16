import std/unittest

import ../src/moepkg/[buffer, config, highlight, highlight_config]
import ../src/moepkg/syntax/tokenizer
import pkg/celina

when defined(moe.matter) or defined(features.moe.matter):
  import std/[sequtils, tables]
  import ../src/moepkg/unicode_utils
  import ../src/moepkg/syntax/matter_backend
  import matter_test_grammars
  import highlight_test_helper

  suite "Matter highlight edge cases":
    test "capped Unicode tails remain plain and reserved words use editor columns":
      let lines = @["# λTODO界abcdef", "let x = 1"]
      let (segments, states) = initHighlightIncremental(
        lines,
        0,
        lines.high,
        newTokenizerState(hbMatter, langNim, newTestMatterGrammarSet()),
        @[ReservedWord(word: "TODO", color: reservedWord)],
        langNim,
        8,
      )
      let h = Highlight(colorSegments: segments)
      check states.len == lines.len
      check h.getColorPair(0, 2) == comment
      check h.getColorPair(0, 3) == reservedWord
      check h.getColorPair(0, 6) == reservedWord
      check h.getColorPair(0, 7) == comment
      check h.getColorPair(0, 8) == EditorColorPairIndex.default
      for i in 1 ..< segments.len:
        check (segments[i - 1].firstRow, segments[i - 1].firstColumn) <=
          (segments[i].firstRow, segments[i].firstColumn)

    test "bare CR and malformed bytes do not shift rows or columns":
      let lines = @["# \xffλTODO\rtext", "", "let x = 1"]
      let (segments, states) = initHighlightIncremental(
        lines,
        0,
        lines.high,
        newTokenizerState(hbMatter, langNim, newTestMatterGrammarSet()),
        @[ReservedWord(word: "TODO", color: reservedWord)],
        langNim,
      )
      check states.len == 3
      let h = Highlight(colorSegments: segments)
      check h.getColorPair(0, 4) == reservedWord
      check h.getColorPair(0, 7) == reservedWord
      for segment in segments:
        check segment.firstRow in 0 .. 2
        check segment.lastColumn < lines[segment.firstRow].charLen

    test "empty reserved words do not stall comment parsing":
      let (_, states) = initHighlightIncremental(
        @["# TODO"],
        0,
        0,
        newTokenizerState(hbMatter, langNim, newTestMatterGrammarSet()),
        @[ReservedWord(word: "", color: reservedWord)],
        langNim,
      )
      check states.len == 1

    test "failed line states remain plain and keep capped tails":
      var seed = newTokenizerState(hbMatter, langNim, newTestMatterGrammarSet())
      seed.matterState.failed = true
      let (segments, states) = initHighlightIncremental(
        @["let x = 1", "# comment"], 0, 1, seed, @[], langNim, 3
      )
      check states.len == 2
      check states.allIt(it.matterState.failed)
      check segments.allIt(it.color == EditorColorPairIndex.default)
      check segments.len == 4

    test "a row the parse read keeps its colors past the time limit of a draw":
      # Too many steps for a line with a time limit, few enough for one without.
      const grammar = """
{
  "scopeName": "source.nim",
  "patterns": [
    {"match": "(a|aa)+\\1c", "name": "string.nim"},
    {"match": "\\bproc\\b", "name": "keyword.nim"}
  ]
}
"""
      const line = "proc aaaaaaaaaaaaaaaaaaaaa"
      let
        seed = newTokenizerState(
          hbMatter, langNim, MatterGrammarSet(nil).withMatterGrammar(langNim, grammar)
        )
        limited = tokenizeMatterLine(line, langNim, seed.matterState)
        read = tokenizeMatterLine(line, langNim, seed.matterState, timeLimitMs = 0)
      check limited.nextState.failed == (MatterTimeLimitMs > 0)
      require not read.nextState.failed

      proc colorOf(state: MatterLineState): EditorColorPairIndex =
        let parse = initIncrementalHighlight(
          hbMatter, seed, [TokenizerState(backend: hbMatter, matterState: state)], 1
        )
        let run = parse.colorRun(
          0,
          1,
          1,
          proc(text: var CappedText, row: int) =
            text.addLine(line, 0),
          @[],
          langNim,
        )
        run.colors.getColorPair(0, 0)

      check colorOf(read.nextState) == keyword
      var failed = read.nextState
      failed.failed = true
      check colorOf(failed) == EditorColorPairIndex.default

    test "backend reload preserves semantic and diagnostic overlays":
      let text = "let x = 1 # https://example.com\nlet y = 2"
      let buffer = newTextBuffer(text)
      buffer.language = langNim
      buffer.setMatterGrammar(langNim, NimMatterGrammar, "nim.tmLanguage.json")
      buffer.setDiagnostics(
        dsrcLsp,
        @[
          BufferDiagnostic(
            startLine: 1,
            startCol: 0,
            endLine: 1,
            endCol: 3,
            severity: bdsError,
            message: "diagnostic",
          )
        ],
      )
      buffer.diagnosticsDirty = true
      discard buffer.updateHighlight()
      let original = buffer.highlight
      original.semantic[0] = SemanticOverlayLine(
        tokens: @[SemanticOverlayToken(firstColumn: 4, length: 1, color: functionName)]
      )
      original.semanticContentVersion = buffer.contentVersion
      for backend in [hbBuiltin, hbMatter]:
        var config = newEditorConfig()
        config.highlight.backend = backend
        config.highlight.matterGrammarSet = newTestMatterGrammarSet()
        buffer.applyHighlightConfig(config)
        discard buffer.updateHighlight()
        check buffer.highlight == original
        check buffer.highlight.semanticContentVersion == buffer.contentVersion
        check buffer.getColorPair(0, 4) == functionName
        check buffer.getColorPair(1, 0) == syntaxCheckErr
        check Undercurl in buffer.highlight.getSegmentModifiers(1, 0)
else:
  suite "Matter-disabled configuration":
    test "portable Matter config safely selects builtin":
      let buffer = newTextBuffer("let x = 1")
      buffer.language = langNim
      var config = newEditorConfig()
      config.highlight.backend = hbMatter
      buffer.applyHighlightConfig(config)
      discard buffer.updateHighlight()
      check buffer.highlightBackend == hbMatter
      check buffer.effectiveHighlightBackend == hbBuiltin
      check buffer.incrementalHighlight.backend == hbBuiltin
