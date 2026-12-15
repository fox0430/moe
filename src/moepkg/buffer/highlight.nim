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
## - Progressive (chunked) initial highlight
## - Incremental re-highlight on edit
## - Reserved-word configuration (TODO/NOTE/FIXME etc.)

import std/[options, tables]

import ../highlight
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

proc matches*(pr: PendingReparse, b: TextBuffer): bool =
  ## TextBuffer-scoped overload of `PendingReparse.matches`.
  pr.matches(b.lastChangedLines, b.len, b.contentVersion, b.reservedWords)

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

proc setSyntaxLanguage*(b: TextBuffer, language: SourceLanguage) =
  ## Highlight `b` as `language` from now on, reloads included, as Vim's
  ## `:set syntax=` does; `langNone` highlights nothing. The file's `language`
  ## stays, and picking it drops the override. Syntax-derived caches are
  ## dropped as in `setHighlightBackend`.
  let before = b.syntaxLanguage
  b.syntaxOverride =
    if language == b.language:
      none(SourceLanguage)
    else:
      some(language)
  if language != before:
    b.incrementalHighlight = nil
    b.highlightNeedsUpdate = true

proc buildsColors*(b: TextBuffer): bool =
  ## The parse makes colors as well as line states: not while `syntax` is
  ## off, as nothing shows them. Smart indent reads the line states either way.
  not b.colorsOff

proc followSyntax*(b: TextBuffer, syntax: bool): bool {.discardable.} =
  ## Build colors or not as the `syntax` option says; whatever drives the
  ## parse passes the option, so a buffer outside the editor's list follows it
  ## too. Off drops the colors the parse made and keeps its line states; on
  ## builds the colors again from the top while the kept states still serve.
  ## Colors the buffer's owner made stay. Returns true when the colors changed.
  if b.colorsOff == not syntax:
    return false
  b.colorsOff = not syntax
  if b.isUtilityBuffer or b.highlight.isNil or b.highlight.ownColors:
    return false
  result = true
  b.highlight.colorSegments = @[]
  let incr = b.incrementalHighlight
  if not syntax:
    b.highlight.semantic.clear()
    b.highlight.semanticContentVersion = -1
    if incr != nil and incr.pendingReparse != nil:
      incr.pendingReparse.staleTail = @[]
  elif incr == nil:
    b.highlightNeedsUpdate = true
  else:
    # A flight goes on, with colors from its first row; the load waits for
    # its end.
    incr.restartFromStart(b.syntaxLanguage)
    incr.keptStateRows =
      min(max(incr.keptStateRows, incr.parsedUpTo + 1), incr.lineStates.len)
    incr.parsedUpTo = -1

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

proc isCodeBlockLine*(b: TextBuffer, line: int): bool =
  ## True if `line` sits inside a Markdown fenced code block or is one of its
  ## ``` fence lines. Consults the incremental highlight's per-line tokenizer
  ## state: a line is a code block line when either the state entering it or
  ## the state exiting it has `markdown.inCodeBlock` set. The exiting state
  ## covers the opening fence; the entering state covers the closing fence
  ## and every interior line.
  if b.syntaxLanguage != SourceLanguage.langMarkdown or b.incrementalHighlight == nil:
    return false
  template states(): untyped =
    b.incrementalHighlight.lineStates

  if line < 0 or line >= states.len:
    return false
  when defined(moe.matter) or defined(features.moe.matter):
    if states[line].backend == hbMatter:
      let enterInBlock = line >= 1 and isMatterCodeBlock(states[line - 1].matterState)
      return enterInBlock or isMatterCodeBlock(states[line].matterState)
  let enterInBlock = line >= 1 and states[line - 1].lang.markdown.inCodeBlock
  let exitInBlock = states[line].lang.markdown.inCodeBlock
  enterInBlock or exitInBlock

proc upToDateStateRows(b: TextBuffer): int =
  ## How many leading lines have a cached exit state that matches the text:
  ## edits since the last update and an unfinished re-parse leave the rest
  ## stale or shifted, and lines the initial load has not reached hold default
  ## states.
  let incr = b.incrementalHighlight
  if incr == nil:
    return 0
  result = min(incr.lineStates.len, max(incr.parsedUpTo + 1, incr.keptStateRows))
  if b.highlightNeedsUpdate:
    result = min(result, b.lastChangedLines)
  if incr.pendingReparse != nil:
    result = min(result, incr.pendingReparse.reparseEnd + 1)

proc resumePoint*(
    b: TextBuffer, line, reach: int
): Option[tuple[line: int, state: TokenizerState]] =
  ## Where the builtin tokenizer can start and read `line` as a full parse
  ## does, with the state to start from: the nearest line at most `reach` above
  ## `line` whose cached entering state is up to date and outside any token
  ## running over lines, or line 0 (start fresh there). None when there is no
  ## such line, as with another backend's cache or edits the highlight has not
  ## caught up with far from the top.
  let upToDate = b.upToDateStateRows
  for start in countdown(line, max(0, line - reach)):
    if start == 0:
      return some((0, TokenizerState()))
    if start - 1 < upToDate:
      let s = b.incrementalHighlight.lineStates[start - 1]
      if s.backend == hbBuiltin and s.state notin MultiLineKinds:
        return some((start, s))

proc ensureHighlight(b: TextBuffer) =
  ## Give `b` an empty highlight if it has none and schedule a rebuild. The
  ## parse cache describes the highlight's segments, so it goes too; code
  ## that swaps in another highlight must drop the cache the same way.
  if b.highlight == nil:
    b.highlight = Highlight(colorSegments: @[])
    b.incrementalHighlight = nil
    b.highlightNeedsUpdate = true

proc rowColors*(b: TextBuffer, line: int): RowColors =
  ## The syntax colors of `line`, without the overlays.
  if not b.highlight.isNil:
    result = b.highlight.rowColors(line)

proc continueIncrementalHighlight*(
    b: TextBuffer, budgetLines: int, parsedLines: var int
): bool =
  ## Resume a budgeted re-parse started by `updateHighlight`; returns true
  ## while work remains. `parsedLines` receives the actual lines consumed.
  parsedLines = 0
  if b.isUtilityBuffer:
    return false
  b.ensureHighlight()
  let incr = b.incrementalHighlight
  if incr == nil or incr.pendingReparse == nil:
    return false
  let buf = b
  updateHighlightIncremental(
    b.len,
    proc(i: int): string =
      buf.getLine(i),
    b.incrementalHighlight,
    b.highlight.colorSegments,
    b.lastChangedLines,
    b.reservedWords,
    b.syntaxLanguage,
    b.maxHighlightLineLength,
    budgetLines,
    b.contentVersion,
    parsedLines,
    b.buildsColors,
  )

proc continueInitialHighlight*(
    b: TextBuffer, budgetLines: int, parsedLines: var int
): bool =
  ## Continue progressive initial highlighting if incomplete; returns true if
  ## work was done. `parsedLines` receives the lines parsed; `budgetLines`
  ## bounds the chunk (0 = default size).
  ##
  ## Advances a live re-parse flight instead of the initial load (a fresh
  ## chunk would drop the flight's accumulation).
  const ChunkSize = 1000

  parsedLines = 0
  if b.isUtilityBuffer:
    return false
  b.ensureHighlight()
  if b.incrementalHighlight == nil:
    return false
  if b.incrementalHighlight.pendingReparse != nil:
    return b.continueIncrementalHighlight(budgetLines, parsedLines)

  let parsedUpTo = b.incrementalHighlight.parsedUpTo
  if parsedUpTo >= b.len - 1:
    return false

  let startLine = parsedUpTo + 1
  let endLine =
    min(startLine + (if budgetLines > 0: budgetLines else: ChunkSize) - 1, b.len - 1)

  var lastState = b.newBufferTokenizerState()
  if startLine > 0:
    lastState = b.incrementalHighlight.lineStates[startLine - 1]

  # Rows past the frontier: an edit during the load runs
  # `updateHighlightIncremental`, which fills the caches to EOF without
  # advancing `parsedUpTo`. Their segments go, or this chunk's segments would
  # follow them unsorted, breaking `segmentCutIndex` and the splice's binary
  # search; so do their states, unless `followSyntax` kept them from a parse
  # without colors: those are right, and this chunk rewrites them in place.
  if b.incrementalHighlight.keptStateRows <= startLine and
      b.incrementalHighlight.lineStates.len > startLine:
    b.incrementalHighlight.lineStates.setLen(startLine)
  b.highlight.colorSegments.setLen(b.highlight.colorSegments.segmentCutIndex(startLine))

  var chunkLines = newSeq[string](endLine - startLine + 1)
  for i in startLine .. endLine:
    chunkLines[i - startLine] = b.getLine(i)

  let (bufferStr, tails) =
    buildBufferStrCapped(chunkLines, 0, chunkLines.high, b.maxHighlightLineLength)
  let (newSegments, newLineStates) = initHighlightIncrementalFromStr(
    bufferStr, startLine, endLine, lastState, b.reservedWords, b.syntaxLanguage, tails,
    b.buildsColors,
  )

  template states(): untyped =
    b.incrementalHighlight.lineStates

  for i, state in newLineStates:
    if startLine + i < states.len:
      states[startLine + i] = state
    else:
      states.add(state)
  b.incrementalHighlight.parsedUpTo = endLine

  b.highlight.colorSegments.reserveSegments(
    b.highlight.colorSegments.len + newSegments.len, endLine + 1, b.len
  )
  b.highlight.colorSegments.add(newSegments)

  parsedLines = endLine - startLine + 1

  return true

proc continueInitialHighlight*(b: TextBuffer, budgetLines: int = 0): bool =
  ## Overload without the parsed-line reporting.
  var parsedLines: int
  result = continueInitialHighlight(b, budgetLines, parsedLines)

proc updateHighlight*(b: TextBuffer, reparseBudget: int, parsedLines: var int): bool =
  ## Update syntax highlighting if needed; call before rendering.
  ##
  ## `reparseBudget` bounds the re-parse per call (0 = unlimited). Returns
  ## true while a budgeted re-parse is in progress: resume it on later frames
  ## via `continueIncrementalHighlight`. `parsedLines` receives the actual
  ## lines consumed.
  parsedLines = 0
  if b.highlightNeedsUpdate and not b.isUtilityBuffer:
    # Keep the Highlight ref alive across reparse so the LSP semantic overlay
    # (living in the same object) does not need saving. Only colorSegments
    # is rewritten below.
    b.ensureHighlight()

    # Fallback: drop a stale overlay the forward-edit path missed (undo/redo,
    # reload, ckSnapshot).
    if b.highlight.semantic.len > 0 and
        b.highlight.semanticContentVersion != b.contentVersion:
      b.highlight.semantic.clear()
      b.highlight.semanticContentVersion = -1

    var reparseOngoing = false

    if b.syntaxLanguage != SourceLanguage.langNone:
      # An empty state cache is a valid transient flight state (a top
      # line-count change trims it), so gate on the live flight too, or the
      # next edit would fall back to a one-call full rebuild.
      let cacheValid =
        b.incrementalHighlight != nil and (
          b.incrementalHighlight.lineStates.len > 0 or
          b.incrementalHighlight.pendingReparse != nil
        )

      if cacheValid:
        # Use incremental highlighting for better performance.
        # Only fetches lines for the chunks that need re-parsing.
        let buf = b
        reparseOngoing = updateHighlightIncremental(
          b.len,
          proc(i: int): string =
            buf.getLine(i),
          b.incrementalHighlight,
          b.highlight.colorSegments,
          b.lastChangedLines,
          b.reservedWords,
          b.syntaxLanguage,
          b.maxHighlightLineLength,
          reparseBudget,
          b.contentVersion,
          parsedLines,
          b.buildsColors,
        )
      else:
        # Cache invalid or first time: with a budget, let
        # `continueInitialHighlight` chunk the parse; unlimited stays
        # synchronous for callers needing the whole file in one call.
        if b.len == 0:
          b.highlight.colorSegments = @[]
          b.incrementalHighlight = nil
        elif reparseBudget > 0:
          # Keep the capacity for the rebuild.
          b.highlight.colorSegments.setLen(0)
          b.incrementalHighlight = IncrementalHighlight(
            backend: b.effectiveHighlightBackend,
            initialState: b.newBufferTokenizerState(),
            lineStates: LineStateCache(),
            parsedUpTo: -1,
          )
          discard continueInitialHighlight(b, reparseBudget, parsedLines)
        else:
          # Single backend traversal instead of b.len getLine calls, which
          # are O(n log n) total for tree-based backends.
          var lines = newSeqOfCap[string](b.len)
          for line in b.lines:
            lines.add(line)

          let (segments, lineStates) = initHighlightIncremental(
            lines,
            0,
            lines.high,
            b.newBufferTokenizerState(),
            b.reservedWords,
            b.syntaxLanguage,
            b.maxHighlightLineLength,
            b.buildsColors,
          )

          b.highlight.colorSegments = segments
          b.incrementalHighlight = IncrementalHighlight(
            backend: b.effectiveHighlightBackend,
            initialState: b.newBufferTokenizerState(),
            lineStates: initLineStateCache(lineStates),
            parsedUpTo: b.len - 1,
          )
          # Charge the shared frame budget by the actual rebuild work.
          parsedLines = b.len
    else:
      # Plain text - single default segment covering all lines
      if b.len > 0:
        b.highlight.colorSegments = @[
          ColorSegment(
            firstRow: 0,
            firstColumn: 0,
            lastRow: b.len - 1,
            lastColumn: max(0, b.lineByteLen(b.len - 1) - 1),
            color: EditorColorPairIndex.default,
            style: defaultStyle,
          )
        ]
      else:
        b.highlight.colorSegments = @[]

    # Only LSP diagnostics are underlined; skip the rebuild when an edit moved
    # none.
    if b.diagnosticsDirty:
      b.highlight.diagnosticOverlay.clear()
      applyDiagnosticHighlights(b.highlight, b.diagnostics[dsrcLsp])
      b.diagnosticsDirty = false

    b.highlightNeedsUpdate = false
    return reparseOngoing

  false

proc updateHighlight*(b: TextBuffer, reparseBudget: int = 0): bool {.discardable.} =
  ## Overload without the parsed-line reporting.
  var parsedLines: int
  result = updateHighlight(b, reparseBudget, parsedLines)

proc continueIncrementalHighlight*(b: TextBuffer, budgetLines: int = 0): bool =
  ## Overload without the parsed-line reporting.
  var parsedLines: int
  result = continueIncrementalHighlight(b, budgetLines, parsedLines)

proc highlightAwaited*(b: TextBuffer): bool =
  ## Whether an update was asked for or a re-parse is in flight: a call may
  ## change the colors while charging no line.
  b.highlightNeedsUpdate or
    (b.incrementalHighlight != nil and b.incrementalHighlight.pendingReparse != nil)

proc advanceUndrawnHighlight*(b: TextBuffer, budget: int): int =
  ## Advance the highlight of a buffer that has no frame of its own by about
  ## `budget` lines: a re-parse in flight or asked for (an edit, LSP
  ## diagnostics, `setReservedWords`), then the initial load. Returns the
  ## lines charged, those each call actually consumed (the clamp at the end of
  ## the buffer makes nominal chunks differ).
  var
    left = budget
    consumed = 0
  # Gating on `pendingReparse` alone would leave flag-only edits unprocessed.
  let hasFlight =
    b.incrementalHighlight != nil and b.incrementalHighlight.pendingReparse != nil
  if hasFlight or b.highlightNeedsUpdate:
    let reparseOngoing = b.updateHighlight(min(1000, left), consumed)
    # Only continue when the trigger left work behind; else the continuation
    # resets `consumed` to 0 and under-charges the budget.
    if not reparseOngoing and b.incrementalHighlight != nil and
        b.incrementalHighlight.pendingReparse != nil:
      discard b.continueIncrementalHighlight(min(1000, left), consumed)
  left -= consumed
  if left <= 0:
    return budget - left
  # Not while a flight is pending: the delegation inside would advance it
  # twice.
  if b.incrementalHighlight == nil or b.incrementalHighlight.pendingReparse == nil:
    var loadLines = 0
    discard b.continueInitialHighlight(min(1000, left), loadLines)
    left -= loadLines
  budget - left

proc setReservedWords*(b: TextBuffer, words: seq[ReservedWord]) =
  ## Set reserved words for syntax highlighting (e.g., TODO, NOTE, FIXME)
  ## This will trigger a re-highlight on the next update
  b.reservedWords = words
  b.highlightNeedsUpdate = true

proc setMaxHighlightLineLength*(b: TextBuffer, maxLineLen: int) =
  ## Set the per-line tokenization cap in runes (synmaxcol). 0 = unlimited.
  if b.maxHighlightLineLength != maxLineLen:
    b.maxHighlightLineLength = maxLineLen
    # Drop the incremental cache and force a full rebuild: an incremental update
    # reparses only from the last edit and stops at state convergence, so a
    # far-away long line would keep its stale old-cap segments.
    b.incrementalHighlight = nil
    b.highlightNeedsUpdate = true

proc toReservedWords*(words: seq[string]): seq[ReservedWord] =
  ## Convert a sequence of strings to ReservedWord objects
  ## Uses the default reservedWord color from the theme
  for word in words:
    result.add(ReservedWord(word: word, color: EditorColorPairIndex.reservedWord))
