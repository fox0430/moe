when defined(moe.matter) or defined(features.moe.matter):
  import std/[importutils, sequtils, strutils, unicode, unittest]
  import pkg/results
  import ../src/moepkg/[config, highlight_config, syntax/tokenizer]
  import ../src/moepkg/highlight {.all.}
  import ../src/moepkg/buffer {.all.}
  import ../src/moepkg/types/highlight_types
  import ../src/moepkg/syntax/matter_backend
  import pkg/celina
  import matter_test_grammars
  import highlight_test_helper

  suite "Matter incremental highlight":
    test "changing only scope rules invalidates buffer highlighting":
      let original = newTestMatterGrammarSet()
      var buffer = newTextBuffer("proc answer = 42")
      buffer.language = langNim
      buffer.setHighlightBackend(hbMatter)
      buffer.setMatterGrammarSet(original)
      discard buffer.updateHighlight()
      check buffer.getColorPair(0, 0) == keyword
      let changed = original.withMatterScopeRules(
        [MatterScopeRule(scope: "keyword", category: mccType)]
      )
      buffer.setMatterGrammarSet(changed)
      check buffer.incrementalHighlight.isNil
      check buffer.highlightNeedsUpdate
      discard buffer.updateHighlight()
      check buffer.getColorPair(0, 0) == typeName
      buffer.setMatterGrammarSet(original)
      discard buffer.updateHighlight()
      check buffer.getColorPair(0, 0) == keyword

    test "HTML categories reach distinct editor theme slots across Unicode columns":
      let lines = @[
        "<nk-window id=\"main\">", "λ <span class='muted'>Plain text</span>",
        "</nk-window>",
      ]
      let (segments, states) = initHighlightIncremental(
        lines,
        0,
        lines.high,
        newTokenizerState(hbMatter, langHtml, newTestMatterGrammarSet()),
        @[],
        langHtml,
      )
      check states.len == lines.len
      let h = Highlight(colorSegments: segments)
      for (row, fragment, expected) in [
        (0, "nk-window", builtin),
        (0, "id", property),
        (0, "main", stringLit),
        (1, "span", builtin),
        (1, "class", property),
        (1, "muted", stringLit),
        (1, "Plain text", EditorColorPairIndex.default),
        (2, "nk-window", builtin),
      ]:
        checkpoint(fragment)
        let byteIndex = lines[row].find(fragment)
        require byteIndex >= 0
        let column = lines[row][0 ..< byteIndex].runeLen
        check h.getColorPair(row, column) == expected

    test "Matter seed produces one state per line":
      let grammars = newTestMatterGrammarSet()
      let lines = @["proc hello() =", "  discard", "# note"]
      let (segments, states) = initHighlightIncremental(
        lines,
        0,
        lines.high,
        newTokenizerState(hbMatter, SourceLanguage.langNim, grammars),
        @[],
        SourceLanguage.langNim,
      )
      check states.len == lines.len
      check states.allIt(it.backend == hbMatter)
      check segments.len > 0

    test "trailing empty line keeps a state":
      let grammars = newTestMatterGrammarSet()
      let (segments, states) = initHighlightIncrementalFromStr(
        "# one\n",
        0,
        1,
        newTokenizerState(hbMatter, SourceLanguage.langNim, grammars),
        @[],
        SourceLanguage.langNim,
      )
      discard segments
      check states.len == 2

    test "Diff and Log fall back to builtin":
      let grammars = newTestMatterGrammarSet()
      check newTokenizerState(hbMatter, langDiff, grammars).backend == hbBuiltin
      check newTokenizerState(hbMatter, langLog, grammars).backend == hbBuiltin

    test "Markdown fences use Matter state":
      var buffer = newTextBuffer("```nim\nproc x() = discard\n```\n")
      buffer.language = SourceLanguage.langMarkdown
      buffer.setMatterGrammar(
        langMarkdown, MarkdownMatterGrammar, "markdown.tmLanguage.json"
      )
      buffer.highlightNeedsUpdate = true
      discard buffer.updateHighlight()
      check buffer.isCodeBlockLine(0)
      check buffer.isCodeBlockLine(1)
      check buffer.isCodeBlockLine(2)

    test "switching backends invalidates incremental state":
      var buffer = newTextBuffer("proc x() = discard")
      buffer.language = SourceLanguage.langNim
      buffer.setMatterGrammar(langNim, NimMatterGrammar, "nim.tmLanguage.json")
      buffer.highlightNeedsUpdate = true
      discard buffer.updateHighlight()
      check buffer.incrementalHighlight.backend == hbMatter
      buffer.setHighlightBackend(hbBuiltin)
      check buffer.incrementalHighlight.isNil

    test "budgeted multiline edit converges to a fresh Matter parse":
      var lines = @["#["]
      for i in 0 ..< 350:
        lines.add("comment line " & $i)
      lines.add("]#")
      lines.add("proc tail() = discard")
      let seed = newTokenizerState(hbMatter, langNim, newTestMatterGrammarSet())
      let (_, oldStates) = initHighlightIncremental(
        lines, 0, lines.high, seed, @[], SourceLanguage.langNim
      )
      var incremental = initIncrementalHighlight(hbMatter, seed, oldStates, lines.len)
      lines[0] = "# ordinary comment"
      let getLine = proc(i: int): string =
        lines[i]
      var parsed: int
      incremental.noteWrite(0 .. 0, lines.len)
      var ongoing = incremental.advanceParse(lines.len, getLine, langNim, 0, 25, parsed)
      check ongoing
      check parsed <= 100
      while ongoing:
        ongoing = incremental.advanceParse(lines.len, getLine, langNim, 0, 25, parsed)
      let (freshSegments, freshStates) = initHighlightIncremental(
        lines, 0, lines.high, seed, @[], SourceLanguage.langNim
      )
      check incremental.drawnSegments(lines.len, getLine, @[], langNim) ==
        freshSegments.filled
      check toSeq(incremental.lineStates) == freshStates

    test "progressive Matter load survives an edit before completion":
      var content = ""
      for i in 0 ..< 1600:
        content.add("let value" & $i & " = " & $i & "\n")
      var buffer = newTextBuffer()
      var config = newEditorConfig()
      config.highlight.backend = hbMatter
      config.highlight.matterGrammarSet = newTestMatterGrammarSet()
      buffer.applyHighlightCap(config)
      check buffer.loadFileWithContent("matter-progressive.nim", content).isOk
      check buffer.incrementalHighlight.backend == hbMatter
      check buffer.incrementalHighlight.settled == 1000
      let initialCache = buffer.incrementalHighlight
      buffer.applyHighlightConfig(config)
      check buffer.incrementalHighlight == initialCache
      check buffer.incrementalHighlight.settled == 1000
      discard buffer.beginTransaction()
      discard buffer.insert(500, "let edited = 42")
      discard buffer.commitTransaction()
      var parsed: int
      discard buffer.updateHighlight(100, parsed)
      while buffer.continueHighlight(100, parsed):
        discard
      check not buffer.highlightLeft
      var lines = newSeq[string](buffer.len)
      for i in 0 ..< buffer.len:
        lines[i] = buffer.getLine(i)
      let (freshSegments, freshStates) = initHighlightIncremental(
        lines,
        0,
        lines.high,
        newTokenizerState(hbMatter, langNim, config.highlight.matterGrammarSet),
        @[],
        SourceLanguage.langNim,
      )
      check buffer.drawnSegments == freshSegments.filled
      check toSeq(buffer.incrementalHighlight.lineStates) == freshStates

    test "default config preserves a progressive builtin load cache":
      var content = ""
      for i in 0 ..< 1600:
        content.add("let value" & $i & " = " & $i & "\n")
      let buffer = newTextBuffer()
      check buffer.loadFileWithContent("builtin-progressive.nim", content).isOk
      check buffer.incrementalHighlight.settled == 1000
      let initialCache = buffer.incrementalHighlight
      buffer.applyHighlightConfig(newEditorConfig())
      check buffer.incrementalHighlight == initialCache
      check buffer.incrementalHighlight.settled == 1000

    test "Matter reparse rejects a default state from a cache gap":
      var lines = newSeq[string](220)
      for i in 0 ..< lines.len:
        lines[i] = "let value" & $i & " = " & $i
      let seed = newTokenizerState(hbMatter, langNim, newTestMatterGrammarSet())
      let (_, states) = initHighlightIncremental(
        lines, 0, lines.high, seed, @[], SourceLanguage.langNim
      )
      var incremental = initIncrementalHighlight(hbMatter, seed, states, lines.len)
      incremental.lineStates[147] = TokenizerState()
      lines[150] = "# edited"
      let getLine = proc(i: int): string =
        lines[i]
      incremental.noteWrite(150 .. 150, lines.len)
      while incremental.parseOn(lines.len, getLine, langNim, budgetLines = 25):
        discard
      check toSeq(incremental.lineStates)[148 .. ^1].allIt(it.backend == hbMatter)

    test "line states equal in structure share one entry":
      privateAccess(LineStateCache)
      var lines: seq[string]
      for i in 0 ..< 50:
        lines.add("let value" & $i & " = " & $i)
        lines.add("#[ a block")
        lines.add("   comment ]#")
      let seed = newTokenizerState(hbMatter, langNim, newTestMatterGrammarSet())
      let (_, states) = initHighlightIncremental(
        lines, 0, lines.high, seed, @[], SourceLanguage.langNim
      )
      let cache = initLineStateCache(states)
      check cache.len == lines.len
      check cache.entries.len - cache.free.len == 2

    test "a fresh Matter reparse retries a cached failed state":
      var lines = newSeq[string](20)
      for i in 0 ..< lines.len:
        lines[i] = "let value" & $i & " = " & $i
      let seed = newTokenizerState(hbMatter, langNim, newTestMatterGrammarSet())
      let (_, states) = initHighlightIncremental(
        lines, 0, lines.high, seed, @[], SourceLanguage.langNim
      )
      var incremental = initIncrementalHighlight(hbMatter, seed, states, lines.len)
      for i in 2 ..< incremental.lineStates.len:
        var state = incremental.lineStates[i]
        state.matterState.failed = true
        incremental.lineStates[i] = state
      lines[5] = "# edited"
      let getLine = proc(i: int): string =
        lines[i]
      incremental.noteWrite(5 .. 5, lines.len)
      while incremental.parseOn(lines.len, getLine, langNim, budgetLines = 5):
        discard
      check toSeq(incremental.lineStates)[3 .. ^1].allIt(not it.matterState.failed)
      # The re-parse began at row 3, below a state that still says failed.
      let run = incremental.colorRun(
        3,
        lines.len,
        lines.len,
        proc(text: var CappedText, row: int) =
          text.addLine(lines[row], 0),
        @[],
        langNim,
      )
      check run.colors.getColorPair(3, 0) == EditorColorPairIndex.keyword

    test "rows below a failed one that parsed again keep their colors":
      var lines = newSeq[string](40)
      for i in 0 ..< lines.len:
        lines[i] = "let value" & $i & " = " & $i
      let
        seed = newTokenizerState(hbMatter, langNim, newTestMatterGrammarSet())
        (_, states) = initHighlightIncremental(
          lines, 0, lines.high, seed, @[], SourceLanguage.langNim
        )
        incremental = initIncrementalHighlight(hbMatter, seed, states, lines.len)
      for i in 5 ..< 20:
        var state = incremental.lineStates[i]
        state.matterState.failed = true
        incremental.lineStates[i] = state
      proc run(line, settled: int): ColorRun =
        incremental.colorRun(
          line,
          lines.len,
          settled,
          proc(text: var CappedText, row: int) =
            text.addLine(lines[row], 0),
          @[],
          langNim,
        )

      let failed = run(10, lines.len)
      check failed.lastRow == 19
      check failed.colors.getColorPair(10, 0) == EditorColorPairIndex.default
      let recovered = run(20, lines.len)
      check recovered.lastRow == lines.high
      check recovered.colors.getColorPair(20, 0) == EditorColorPairIndex.keyword
      # Rows a re-parse has yet to reach may recover as well.
      check run(10, 15).lastRow == 14
else:
  static:
    doAssert true
