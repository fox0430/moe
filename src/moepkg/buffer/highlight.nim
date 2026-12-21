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

## Buffer-side syntax highlighting management:
## - The colors of the rows a frame draws, made from the line states
## - Progressive (chunked) initial parse of the line states
## - Incremental re-highlight on edit
## - Reserved-word configuration (TODO/NOTE/FIXME etc.)

import std/[options, tables]

import ../[color, highlight]
import ../types/highlight_types
import ../syntax/tokenizer
when defined(moe.matter) or defined(features.moe.matter):
  import ../syntax/matter_backend
import core, markers

export highlight_types

proc effectiveHighlightBackend*(b: TextBuffer): HighlightBackend =
  ## Return the engine selected for this buffer's language and build. Matter
  ## requests fall back to builtin when unavailable or for Diff/Log. This
  ## query does not report per-line tokenizer failures or change buffer state.
  when defined(moe.matter) or defined(features.moe.matter):
    effectiveHighlightBackend(b.highlightBackend, b.syntaxLanguage, b.matterGrammarSet)
  else:
    effectiveHighlightBackend(b.highlightBackend, b.syntaxLanguage)

proc newBufferTokenizerState*(b: TextBuffer): TokenizerState =
  when defined(moe.matter) or defined(features.moe.matter):
    newTokenizerState(b.highlightBackend, b.syntaxLanguage, b.matterGrammarSet)
  else:
    newTokenizerState(b.highlightBackend, b.syntaxLanguage)

proc setHighlightBackend*(b: TextBuffer, backend: HighlightBackend) =
  ## Change the requested syntax engine and invalidate every syntax-derived
  ## cache. Semantic and diagnostic overlays retain their identity and content
  ## version because the buffer text has not changed.
  ## The next updateHighlight/normal editor frame reparses with the selected
  ## engine. Use effectiveHighlightBackend to inspect compile/language fallback.
  if b.highlightBackend != backend:
    b.highlightBackend = backend
    b.incrementalHighlight = nil
    b.highlightNeedsUpdate = true

template settingSyntax(b: TextBuffer, body: untyped) =
  ## Run `body`, dropping the syntax-derived caches if it changed what `b` is
  ## highlighted as.
  let before = b.syntaxLanguage
  body
  if b.syntaxLanguage != before:
    b.incrementalHighlight = nil
    b.highlightNeedsUpdate = true

proc setSyntaxLanguage*(b: TextBuffer, language: SourceLanguage) =
  ## Highlight `b` as `language` from now on, reloads included, as Vim's
  ## `:set syntax=` does; `langNone` highlights nothing. The file's `language`
  ## stays, and picking it drops the override. `langNone` is always kept, so
  ## that a language found later does not turn highlighting on.
  b.settingSyntax:
    b.syntaxOverride =
      if language == b.language and language != SourceLanguage.langNone:
        none(SourceLanguage)
      else:
        some(language)

proc setFileLanguage*(b: TextBuffer, language: SourceLanguage) =
  ## Make `language` the file's, as Vim's `:set filetype=` does. A `:set syntax=`
  ## override stays, unless it names the same language.
  b.settingSyntax:
    b.language = language
    if b.syntaxOverride.isSome:
      b.setSyntaxLanguage(b.syntaxOverride.get)

proc followFileLanguage*(b: TextBuffer) =
  ## Drop what `:set syntax=` picked and highlight `b` as its file's language.
  b.settingSyntax:
    b.syntaxOverride = none(SourceLanguage)

when defined(moe.matter) or defined(features.moe.matter):
  proc setMatterGrammarSet*(b: TextBuffer, grammars: MatterGrammarSet) =
    ## Replace the explicit grammar collection and invalidate syntax caches.
    if b.matterGrammarSet != grammars:
      b.matterGrammarSet = grammars
      b.incrementalHighlight = nil
      b.highlightNeedsUpdate = true

proc setMatterGrammar*(
    b: TextBuffer,
    language: SourceLanguage,
    grammar: string,
    path = "grammar.tmLanguage.json",
) =
  ## Opt this buffer into Matter by supplying its TextMate grammar text.
  ## Invalid grammar input raises a catchable error and leaves the buffer
  ## unchanged. Matter support must be enabled by its direct define or Nimble feature.
  when defined(moe.matter) or defined(features.moe.matter):
    let grammars = b.matterGrammarSet.withMatterGrammar(language, grammar, path)
    b.setMatterGrammarSet(grammars)
    b.setHighlightBackend(hbMatter)
  else:
    discard b
    discard language
    discard grammar
    discard path
    raise newException(
      TextMateGrammarError, "Matter support is not enabled at compile time"
    )

proc settledRows(b: TextBuffer): int =
  ## How many leading lines have the state of their text.
  if b.incrementalHighlight == nil: 0 else: b.incrementalHighlight.settled

proc isCodeBlockLine*(b: TextBuffer, line: int): bool =
  ## True if `line` sits inside a Markdown fenced code block or is one of its
  ## ``` fence lines. Consults the incremental highlight's per-line tokenizer
  ## state: a line is a code block line when either the state entering it or
  ## the state exiting it has `markdown.inCodeBlock` set. The exiting state
  ## covers the opening fence; the entering state covers the closing fence
  ## and every interior line. False while the parse has not reached the line,
  ## which has no colors then either.
  if b.syntaxLanguage != SourceLanguage.langMarkdown or line notin 0 ..< b.settledRows:
    return false
  template states(): untyped =
    b.incrementalHighlight.lineStates

  when defined(moe.matter) or defined(features.moe.matter):
    if states[line].backend == hbMatter:
      let enterInBlock = line >= 1 and isMatterCodeBlock(states[line - 1].matterState)
      return enterInBlock or isMatterCodeBlock(states[line].matterState)
  let enterInBlock = line >= 1 and states[line - 1].lang.markdown.inCodeBlock
  let exitInBlock = states[line].lang.markdown.inCodeBlock
  enterInBlock or exitInBlock

proc resumePoint*(
    b: TextBuffer, line, reach: int
): Option[tuple[line: int, state: TokenizerState]] =
  ## `resumePoint` of the parse cache, from the states that match the text.
  ## None also with another backend's cache or edits the highlight has not
  ## caught up with far from the top.
  b.incrementalHighlight.resumePoint(line, reach, b.settledRows)

proc stateAfterLine*(b: TextBuffer, line: int): Option[TokenizerState] =
  ## The builtin tokenizer's state entering the line after `line`, when the
  ## highlight has it up to date.
  if line < b.settledRows:
    let s = b.incrementalHighlight.lineStates[line]
    if s.backend == hbBuiltin:
      return some(s)

proc enteringState*(b: TextBuffer, line, reach: int): Option[TokenizerState] =
  ## The builtin tokenizer state entering `line` for the current text.
  ## If the highlight is behind, reads from its last settled line at most
  ## `reach` lines ahead without updating the cache. Unlike `resumePoint`,
  ## may return a state inside a multi-line token. None at line 0, without
  ## a builtin highlight, or when further behind than `reach`.
  let incr = b.incrementalHighlight
  if line <= 0 or incr == nil or incr.backend != hbBuiltin:
    return
  let upToDate = b.settledRows
  if line - 1 < upToDate:
    let s = incr.lineStates[line - 1]
    if s.backend == hbBuiltin:
      return some(s)
    return
  if line - upToDate > reach:
    return
  let start =
    if upToDate > 0:
      incr.lineStates[upToDate - 1]
    else:
      b.newBufferTokenizerState()
  if start.backend != hbBuiltin:
    return
  let (states, _) = parseLineStates(
    proc(i: int): string =
      b.getLine(i),
    upToDate,
    line - 1,
    start,
    b.syntaxLanguage,
    b.maxHighlightLineLength,
    budget = reach,
  )
  if states.len == line - upToDate:
    return some(states[^1])

proc ensureHighlight(b: TextBuffer) =
  ## Give `b` an empty highlight if it has none and schedule a rebuild.
  if b.highlight == nil:
    b.highlight = Highlight()
    b.incrementalHighlight = nil
    b.highlightNeedsUpdate = true

proc hasOwnerColors*(b: TextBuffer): bool =
  ## Whether the owner of `b` colors its rows, so that its language does not.
  b.highlight != nil and b.highlight.len > 0

type KeptColors = object ## A `colorRun` and what it was made from.
  buffer: BufferId
  contentVersion: int
  parse: IncrementalHighlight
    ## Another one once the language, the engine or the line-length cap
    ## changed.
  reservedWords: seq[ReservedWord]
  theme: tuple[generation: int, colorMode: ColorModeKind]
    ## A code block's background is the theme's, in the colors of the terminal.
  run: ColorRun
  read: bool ## Read since `beginColorFrame`.

var keptColors {.threadvar.}: seq[KeptColors]
  ## The colors `rowColors` made, for the frames that go on showing their
  ## rows. Nothing has to drop them: what no longer fits is not read, and goes
  ## as the frame ends.

proc beginColorFrame*() =
  ## Start a frame: the colors `rowColors` keeps outlive `endColorFrame` only
  ## if the frame reads them.
  for kept in keptColors.mitems:
    kept.read = false

proc endColorFrame*() =
  ## End a frame begun by `beginColorFrame`: colors it did not read go.
  for i in countdown(keptColors.high, 0):
    if not keptColors[i].read:
      keptColors.delete i

proc madeFrom(kept: KeptColors, b: TextBuffer): bool =
  ## Whether `kept` holds colors of `b` as it is now.
  kept.contentVersion == b.contentVersion and kept.parse == b.incrementalHighlight and
    kept.theme == (drawnColorsGeneration(), globalColorMode) and
    kept.reservedWords == b.reservedWords

proc rowColors*(b: TextBuffer, line: int): RowColors =
  ## The syntax colors of `line`, without the overlays: those the buffer's
  ## owner made, or else made here and kept for the frames to come. None while
  ## the parse has not reached the line.
  result = noColors(line)
  if b.hasOwnerColors:
    return b.highlight.rowColors(line)
  # The newest first: scrolling up leaves runs that overlap, and the older ones
  # go once the newest covers their rows.
  for i in countdown(keptColors.high, 0):
    template kept(): untyped =
      keptColors[i]

    if kept.buffer == b.id and line in kept.run.firstRow .. kept.run.lastRow and
        kept.madeFrom(b):
      kept.read = true
      return kept.run.colors.rowColors(line)
  if line >= b.settledRows:
    return
  let
    buf = b
    run = b.incrementalHighlight.colorRun(
      line,
      b.len,
      b.settledRows,
      proc(text: var CappedText, row: int) =
        text.addLine(buf.passingSharedLine(row).text, buf.maxHighlightLineLength),
      b.reservedWords,
      b.syntaxLanguage,
    )
  # Outside a frame nothing else drops the stale ones.
  for i in countdown(keptColors.high, 0):
    if keptColors[i].buffer == b.id and not keptColors[i].madeFrom(b):
      keptColors.delete i
  keptColors.add KeptColors(
    buffer: b.id,
    contentVersion: b.contentVersion,
    parse: b.incrementalHighlight,
    reservedWords: b.reservedWords,
    theme: (drawnColorsGeneration(), globalColorMode),
    run: run,
    read: true,
  )
  result = run.colors.rowColors(line)

proc advance(b: TextBuffer, budgetLines: int, parsedLines: var int): bool =
  ## `advanceParse` over the text of `b`.
  b.incrementalHighlight.advanceParse(
    b.len,
    proc(i: int): string =
      b.getLine(i),
    b.syntaxLanguage,
    b.maxHighlightLineLength,
    budgetLines,
    parsedLines,
  )

proc newParse(b: TextBuffer, states: openArray[TokenizerState]): IncrementalHighlight =
  ## The parse cache of `b`, whose first lines have `states`.
  initIncrementalHighlight(
    b.effectiveHighlightBackend, b.newBufferTokenizerState(), states, b.len
  )

proc startHighlight*(b: TextBuffer, budget: int) =
  ## Begin the parse of text just loaded with `budget` of it, in lines, of which
  ## a long one can cost more (see `parseLines`); the rest is left to
  ## `continueHighlight`.
  b.highlight = Highlight()
  b.incrementalHighlight = nil
  if b.syntaxLanguage != SourceLanguage.langNone and b.len > 0:
    b.incrementalHighlight = b.newParse([])
    var parsed: int
    discard b.advance(budget, parsed)

proc highlightLeft*(b: TextBuffer): bool =
  ## Whether lines are left to parse, by the load or since a write.
  not b.isUtilityBuffer and b.incrementalHighlight != nil and b.settledRows < b.len

proc continueHighlight*(b: TextBuffer, budgetLines: int, parsedLines: var int): bool =
  ## Parse about `budgetLines` more lines (0 = all) of what the load or a write
  ## left to do; true while lines are left. `parsedLines` receives what the
  ## lines parsed cost, more than one for some long ones (see `parseLines`).
  parsedLines = 0
  if b.isUtilityBuffer:
    return false
  b.ensureHighlight()
  b.highlightLeft and b.advance(budgetLines, parsedLines)

proc updateHighlight*(b: TextBuffer, budgetLines: int, parsedLines: var int): bool =
  ## Catch the highlight up with the writes since the last call, if there were
  ## any; call before rendering. `budgetLines` bounds the parse (0 = none):
  ## true while lines are left, for `continueHighlight` on later frames.
  ## `parsedLines` receives what the lines parsed cost (see `parseLines`).
  parsedLines = 0
  if not b.highlightNeedsUpdate or b.isUtilityBuffer:
    return false
  # Keep the Highlight ref alive across the parse so the LSP semantic overlay
  # (living in the same object) does not need saving.
  b.ensureHighlight()

  # Fallback: drop a stale overlay the forward-edit path missed (undo/redo,
  # reload, ckSnapshot).
  if b.highlight.semantic.len > 0 and
      b.highlight.semanticContentVersion != b.contentVersion:
    b.highlight.semantic.clear()
    b.highlight.semanticContentVersion = -1

  if b.syntaxLanguage != SourceLanguage.langNone:
    if b.incrementalHighlight != nil:
      result = b.advance(budgetLines, parsedLines)
    elif b.len > 0 and budgetLines > 0:
      b.incrementalHighlight = b.newParse([])
      result = b.advance(budgetLines, parsedLines)
    elif b.len > 0:
      # Single backend traversal instead of b.len getLine calls, which are
      # O(n log n) total for tree-based backends.
      var lines = newSeqOfCap[string](b.len)
      for line in b.lines:
        lines.add(line)
      let (states, cost) = parseLineStates(
        proc(i: int): string =
          lines[i],
        0,
        lines.high,
        b.newBufferTokenizerState(),
        b.syntaxLanguage,
        b.maxHighlightLineLength,
      )
      b.incrementalHighlight = b.newParse(states)
      parsedLines = cost
  # Only LSP diagnostics are underlined; skip the rebuild when an edit moved
  # none.
  if b.diagnosticsDirty:
    b.highlight.diagnosticOverlay.clear()
    applyDiagnosticHighlights(b.highlight, b.diagnostics[dsrcLsp])
    b.diagnosticsDirty = false

  b.highlightNeedsUpdate = false

proc updateHighlight*(b: TextBuffer, budgetLines: int = 0): bool {.discardable.} =
  ## Overload without the parsed-line reporting.
  var parsedLines: int
  result = updateHighlight(b, budgetLines, parsedLines)

proc continueHighlight*(b: TextBuffer, budgetLines: int = 0): bool =
  ## Overload without the parsed-line reporting.
  var parsedLines: int
  result = continueHighlight(b, budgetLines, parsedLines)

proc advanceHighlight*(b: TextBuffer, budget: int): int =
  ## Bring the highlight on by one slice, of `budget` lines but at most 1000:
  ## what a write asked for, or what is left to parse. Returns what the lines
  ## parsed cost (the end of the buffer cuts one short).
  if b.highlightNeedsUpdate:
    discard b.updateHighlight(min(1000, budget), result)
  else:
    discard b.continueHighlight(min(1000, budget), result)

proc setReservedWords*(b: TextBuffer, words: seq[ReservedWord]) =
  ## Set reserved words for syntax highlighting (e.g., TODO, NOTE, FIXME).
  ## The next draw shows them: the line states do not depend on them.
  b.reservedWords = words

proc setMaxHighlightLineLength*(b: TextBuffer, maxLineLen: int) =
  ## Set the per-line tokenization cap in runes (synmaxcol). 0 = unlimited.
  if b.maxHighlightLineLength != maxLineLen:
    b.maxHighlightLineLength = maxLineLen
    # Drop the incremental cache and force a full rebuild: an incremental update
    # reparses only from the last edit and stops at state convergence, so the
    # lines below a far-away long one would keep the states of the old cap.
    b.incrementalHighlight = nil
    b.highlightNeedsUpdate = true

proc toReservedWords*(words: seq[string]): seq[ReservedWord] =
  ## Convert a sequence of strings to ReservedWord objects
  ## Uses the default reservedWord color from the theme
  for word in words:
    result.add(ReservedWord(word: word, color: EditorColorPairIndex.reservedWord))
