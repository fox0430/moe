#[###################### GNU General Public License 3.0 ######################]#
#                                                                              #
#  Copyright (C) 2017─2024 Shuhei Nogawa                                       #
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
    sequtils, os, strutils, strformat, unicode, algorithm, options, tables, json,
    hashes, typetraits,
  ]

import celina_backend as celina

import color, unicode_utils
import types/highlight_types
import buffer/span_edit
import syntax/[tokenizer, dispatch]

import lsp/protocol/types
when defined(moe.matter) or defined(features.moe.matter):
  import syntax/matter_backend

export SourceLanguage, EditorColorPairIndex, HighlightBackend

type
  # Runes type alias for sequence of Unicode characters
  Runes* = seq[Rune]

  ColorSegment* = object
    firstRow*, firstColumn*, lastRow*, lastColumn*: int
    color*: EditorColorPairIndex
    style*: Style # Changed from attribute to style

  SemanticOverlayToken* = object
    ## LSP semantic token resolved to a colour, sorted by `firstColumn` per row.
    firstColumn*: int
    length*: int
    color*: EditorColorPairIndex
    style*: Style

  SemanticOverlayLine* = object
    ## Overlay tokens for one row. Invariant: `tokens` is sorted by
    ## `firstColumn` ascending, and every pair of tokens is disjoint
    ## (`t[i].firstColumn + t[i].length <= t[i+1].firstColumn`).
    ## `findOverlayToken`'s binary search relies on both properties.
    ## Maintained by `addOverlayToken`, which truncates or drops any prior
    ## token whose range would overlap a newly-appended one.
    tokens*: seq[SemanticOverlayToken]

  DiagnosticOverlayCell* = object
    ## `lastColumn` is inclusive; `int.high` = "extends past this row" for
    ## multi-line diagnostics' start/mid rows.
    firstColumn*: int
    lastColumn*: int
    color*: EditorColorPairIndex
    style*: Style

  DiagnosticOverlayLine* = object
    ## Cells kept in insertion order so a last-wins scan matches the bake
    ## path's original-order overlap semantics.
    cells*: seq[DiagnosticOverlayCell]

  Highlight* = ref object
    colorSegments*: seq[ColorSegment]
      ## Empty for a buffer the parse highlights: the colors of its rows are
      ## made as they are drawn (`rowColors` of the buffer).
    literalColors*: bool
      ## The segments' styles are what to draw, for colors no theme index
      ## names, except that their default colors take the theme's `default`
      ## entry. Elsewhere `style.fg` is a copy of `color` from when the segment
      ## was built, stale after a theme change.
    ownColors*: bool ## The segments show with `syntax` off too.
    cursorLineColor*: Option[EditorColorPairIndex]
      ## What the cursor's line is drawn with, text included, instead of the
      ## current line highlight and whether or not that is on.
    semantic*: Table[int, SemanticOverlayLine]
      ## Residual LSP semantic overlay, composed with `colorSegments` at render.
    semanticContentVersion*: int = -1
      ## `buffer.contentVersion` of the last successful `applySemanticTokens`.
      ## `-1` is the sentinel for "no overlay applied yet"; a legitimate
      ## `contentVersion=0` (fresh newTextBuffer) would otherwise alias with
      ## the post-drop reset state and mask a real version mismatch. The
      ## Nim 2 field default keeps every `Highlight(colorSegments: ...)`
      ## construction site correct without repetition.
    semanticLegend*: SemanticTokensLegend
      ## Legend under which the current overlay entries were decoded. When a
      ## later apply arrives with a different legend (dynamic re-registration),
      ## the overlay is wiped BEFORE the new tokens are added so range-scoped
      ## applies do not leave stale-legend colours on the rows they don't touch.
    diagnosticOverlay*: Table[int, DiagnosticOverlayLine]
      ## Read-time source for diagnostic colour/undercurl.

  ReservedWord* = object
    word*: string
    color*: EditorColorPairIndex

  # Incremental highlighting support
  TokenizerState* = object
    ## Tokenizer state captured at a line boundary for incremental re-parsing.
    state*: TokenClass
    lang*: LangState
    inexact*: bool
      ## Taken inside a token running over lines, so it holds what the lexer
      ## knew where the token ended (the depth of nested comments), not here: a
      ## parse may not start from it.
    cut*: bool
      ## Past a line the line cap cut, which is read on its own: nothing below
      ## bears on the state (see `parseLines`).
    backend*: HighlightBackend
    when defined(moe.matter) or defined(features.moe.matter):
      matterState*: MatterLineState

  StateEntry = object
    state: TokenizerState
    hash: Hash
    lines: int32 ## Lines using this entry; 0 = free.

  LineStateCache* = object
    ## For each line, the tokenizer state at its end (entering the next line).
    ## Lines hold ids of distinct states: a file has few of them, and each one
    ## carries every language's fields. A state no line uses is freed at once.
    ids: seq[int32]
    entries: seq[StateEntry]
    free: seq[int32] ## Ids of free entries.
    slots: seq[int32]
      ## Open-addressing index over `entries`: id + 1, `EmptySlot` or `Tombstone`.
    tombstones: int

  IncrementalHighlight* = ref object
    ## Parse cache for incremental highlighting: the state at the end of each
    ## line, from which the colors of any row can be made (`colorRun`).
    backend*: HighlightBackend
    initialState*: TokenizerState
      ## Fresh state for this cache's backend, including its opted-in grammar.
    lineStates*: LineStateCache
      ## Right for the first `settled` lines. Those below are left from texts
      ## before, and of use only within `reuse`.
    settled*: int
      ## How many leading lines have the state of the text as it is. A write
      ## lowers it to the row written, and the parse goes on from there.
    reuse*: Slice[int]
      ## Rows past `settled` that kept their text since their states were made,
      ## one from another: when the parse makes the same state at one of them,
      ## the rest are right too. Empty when there are none.
    moved: int
      ## How far the writes since the last parse moved the rows in `reuse`:
      ## `lineStates` still has the state of row `r` of them at `r - moved`.
    lastWritten: int
      ## The last row of the last write, as `noteWrite` was told; -1 when what
      ## changes the number of lines next is not known.
    lineCount*: int ## Of the text `settled` and `reuse` are about.
    retryFailed: bool
      ## A write came since the last parse, which gives a Matter parse that
      ## timed out above it another try. One below stays failed when the parse
      ## meets an old state before it.

  Position = tuple[row, column: int]
    ## Module-private alias for the position helpers nested in `overwrite`.
    ## Disambiguates from celina's geometry Position and lsp/protocol/types
    ## Position.

  SemanticTypeColorTable* = ref object
    ## Precomputed `(tokenType, modifiers) -> (colour, style)` cache for one
    ## legend. The zero-modifier row is a dense seq (fast path — the common
    ## case); modifier-bearing tokens fall through to a lazy Table keyed by
    ## `(tokenType shl 32) or modifiers`, resolved on first use via the
    ## stored legend. Cached per language server on `LspIntegration`.
    baseColors*: seq[EditorColorPairIndex]
    legend*: SemanticTokensLegend
    resolved*:
      Table[uint64, tuple[color: EditorColorPairIndex, style: set[StyleModifier]]]

  SemanticApplyOutcome* = enum
    saoDone
    saoRejectedCap # response exceeded `MaxSemanticTokens`
    saoRejectedMalformed # missing/invalid `data` array, length not %5, etc.
    saoRejectedNoLegend # legend transiently missing; prior overlay preserved

const
  DefaultMaxHighlightLineLength* = 3000
    ## Default per-line tokenization cap (in runes). A single huge line (e.g.
    ## minified JS collapsed onto one line) would otherwise stall a frame with
    ## its colors. Beyond this column the line is rendered as plain text. `<= 0`
    ## disables the cap. Mirrors vim's `synmaxcol` (default 3000).
    ##
    ## Unlike in vim, a construct that opens before the cap and closes past it
    ## does not bleed onto the lines below: the rest of the line is read for the
    ## state it ends in (see `stateAfterCutLine`), which `parseLines` charges for.

  MaxSemanticTokens* = 200_000
    ## Hard cap on tokens per response. Above this, `applySemanticTokens` rejects
    ## the response before parsing.

  MaxSemanticTokensPerRow* = 1024
    ## Per-row overlay-token cap. Bounds the O(k) slow-path rebuild in
    ## `addOverlayToken`: without it, a non-compliant server (moe advertises
    ## `overlappingTokenSupport: false`) sending k overlapping tokens on one row
    ## incurs O(k^2) work under the global `MaxSemanticTokens` cap. Tokens
    ## beyond the cap on a single row are silently dropped.

  MaxSemanticTokenRowSpan* = 4096
    ## Hard cap on rows a single semantic token may unroll across in the
    ## multi-line splitter. The token-count cap does not bound per-token
    ## `length`, so a pathological value (e.g. 2^31 from a buggy server) would
    ## otherwise walk every row of the buffer in a full-doc reply.

  ChunkSize* = 100
    ## Lines per chunk of a re-parse or the initial load, fewer when some cost
    ## more (see `parseLines`). Exported so tests can place fixtures on a
    ## boundary without hardcoding row alignment.

let defaultStyle* =
  Style(fg: ColorValue(kind: Default), bg: ColorValue(kind: Default), modifiers: {})
  ## Default style for highlighting

proc effectiveHighlightBackend*(
    backend: HighlightBackend, language: SourceLanguage
): HighlightBackend =
  ## Resolve compile-time availability and specialised lexer fallbacks.
  discard backend
  discard language
  hbBuiltin

when defined(moe.matter) or defined(features.moe.matter):
  proc effectiveHighlightBackend*(
      backend: HighlightBackend, language: SourceLanguage, grammars: MatterGrammarSet
  ): HighlightBackend =
    ## Resolve backend availability after an explicit grammar opt-in.
    if backend == hbMatter and grammars.matterSupports(language):
      return hbMatter
    hbBuiltin

proc newTokenizerState*(
    backend: HighlightBackend, language: SourceLanguage
): TokenizerState =
  ## Fresh state without an explicit grammar. Matter therefore falls back.
  TokenizerState(backend: effectiveHighlightBackend(backend, language))

when defined(moe.matter) or defined(features.moe.matter):
  proc newTokenizerState*(
      backend: HighlightBackend, language: SourceLanguage, grammars: MatterGrammarSet
  ): TokenizerState =
    ## Fresh state for the selected engine and explicit grammar collection.
    let effective = effectiveHighlightBackend(backend, language, grammars)
    result.backend = effective
    if effective == hbMatter:
      result.matterState = initialMatterState(grammars, language)

proc `==`*(a, b: TokenizerState): bool =
  ## Keep engine-specific equality at this boundary so clients comparing
  ## cached states do not need to import Matter's structural stack operator.
  if a.backend != b.backend:
    return false
  when defined(moe.matter) or defined(features.moe.matter):
    if a.backend == hbMatter:
      return a.matterState == b.matterState
  a.state == b.state and a.inexact == b.inexact and a.cut == b.cut and a.lang == b.lang

proc hash*(s: TokenizerState): Hash =
  ## Agrees with `==`.
  let h = hash(s.backend)
  when defined(moe.matter) or defined(features.moe.matter):
    if s.backend == hbMatter:
      return !$(h !& hash(s.matterState))
  !$(h !& hash(s.state) !& hash(s.inexact) !& hash(s.cut) !& hash(s.lang))

const
  EmptySlot = 0'i32
  Tombstone = -1'i32

proc find(c: LineStateCache, value: TokenizerState, h: Hash): int32 =
  ## Id of the live entry equal to `value`, or -1.
  if c.slots.len == 0:
    return -1
  let mask = c.slots.high
  var i = h and mask
  while c.slots[i] != EmptySlot:
    let id = c.slots[i] - 1
    if id >= 0 and c.entries[id].hash == h and c.entries[id].state == value:
      return id
    i = (i + 1) and mask
  -1

proc rebuildSlots(c: var LineStateCache, live: int) =
  ## Size the index to a quarter full and drop its tombstones.
  var size = 8
  while size < 4 * live:
    size *= 2
  c.slots = newSeq[int32](size)
  c.tombstones = 0
  let mask = size - 1
  for id, entry in c.entries:
    if entry.lines > 0:
      var i = entry.hash and mask
      while c.slots[i] != EmptySlot:
        i = (i + 1) and mask
      c.slots[i] = int32(id + 1)

proc acquire(c: var LineStateCache, value: sink TokenizerState): int32 =
  ## Id of an entry holding `value`, with one more line counted on it.
  let h = hash(value)
  result = c.find(value, h)
  if result >= 0:
    inc c.entries[result].lines
    return
  var entry = StateEntry(state: value, hash: h, lines: 1)
  if c.free.len > 0:
    result = c.free.pop
    c.entries[result] = move entry
  else:
    result = int32(c.entries.len)
    c.entries.add(move entry)

  let live = c.entries.len - c.free.len
  if (live + c.tombstones) * 2 > c.slots.len:
    c.rebuildSlots(live)
  else:
    let mask = c.slots.high
    var i = h and mask
    while c.slots[i] > 0:
      i = (i + 1) and mask
    if c.slots[i] == Tombstone:
      dec c.tombstones
    c.slots[i] = result + 1

proc share(c: var LineStateCache, id: int32): int32 =
  ## `id`, with one more line counted on it.
  inc c.entries[id].lines
  id

proc release(c: var LineStateCache, id: int32) =
  ## Count one line fewer on entry `id`, and free it once no line uses it.
  dec c.entries[id].lines
  if c.entries[id].lines > 0:
    return
  let mask = c.slots.high
  var i = c.entries[id].hash and mask
  while c.slots[i] != id + 1:
    i = (i + 1) and mask
  c.slots[i] = Tombstone
  inc c.tombstones
  c.entries[id] = StateEntry()
  c.free.add(id)

proc len*(c: LineStateCache): int =
  c.ids.len

proc `[]`*(c: LineStateCache, line: int): lent TokenizerState =
  c.entries[c.ids[line]].state

proc `[]=`*(c: var LineStateCache, line: int, value: sink TokenizerState) =
  let old = c.ids[line]
  if c.entries[old].state == value:
    return
  let id =
    if line > 0 and c.entries[c.ids[line - 1]].state == value:
      c.share(c.ids[line - 1])
    else:
      c.acquire(value)
  c.release(old)
  c.ids[line] = id

proc add*(c: var LineStateCache, value: sink TokenizerState) =
  if c.ids.len > 0 and c.entries[c.ids[^1]].state == value:
    c.ids.add(c.share(c.ids[^1]))
  else:
    c.ids.add(c.acquire(value))

proc add*(c: var LineStateCache, values: openArray[TokenizerState]) =
  for value in values:
    c.add(value)

proc setLen*(c: var LineStateCache, newLen: int) =
  ## Lines added at the end take a default `TokenizerState()`.
  if newLen == 0:
    c = LineStateCache()
  elif newLen < c.ids.len:
    for line in newLen ..< c.ids.len:
      c.release(c.ids[line])
    c.ids.setLen(newLen)
  elif newLen > c.ids.len:
    let
      oldLen = c.ids.len
      id = c.acquire(TokenizerState())
    c.entries[id].lines += int32(newLen - oldLen - 1)
    c.ids.setLen(newLen)
    for line in oldLen ..< newLen:
      c.ids[line] = id

proc moveLines(c: var LineStateCache, line, by: int) =
  ## Move the lines from `line` on by `by`. Lines added above them take the
  ## state of `line`; those moved over are gone.
  if by > 0:
    let
      oldLen = c.ids.len
      id = c.ids[line]
    c.entries[id].lines += int32(by)
    c.ids.setLen(oldLen + by)
    for i in countdown(oldLen - 1, line):
      c.ids[i + by] = c.ids[i]
    for i in line ..< line + by:
      c.ids[i] = id
  elif by < 0:
    for i in line + by ..< line:
      c.release(c.ids[i])
    for i in line ..< c.ids.len:
      c.ids[i + by] = c.ids[i]
    c.ids.setLen(c.ids.len + by)

iterator items*(c: LineStateCache): lent TokenizerState =
  for id in c.ids:
    yield c.entries[id].state

proc initLineStateCache*(states: openArray[TokenizerState]): LineStateCache =
  result.add(states)

proc freshTokenizerState(
    incrHighlight: IncrementalHighlight, language: SourceLanguage
): TokenizerState =
  ## Recover the immutable engine seed retained by this cache. Older/manual
  ## cache constructors without a seed continue to get the builtin default.
  if incrHighlight.initialState.backend == incrHighlight.backend:
    return incrHighlight.initialState
  newTokenizerState(incrHighlight.backend, language)

proc cachedTokenizerState(
    incrHighlight: IncrementalHighlight, startLine: int, language: SourceLanguage
): TokenizerState =
  ## Return the cached state entering `startLine`, or a fresh state when that
  ## row is outside the cache or belongs to another syntax backend.
  if startLine > 0 and startLine - 1 < incrHighlight.lineStates.len:
    let cached = incrHighlight.lineStates[startLine - 1]
    if cached.backend == incrHighlight.backend:
      return cached
  incrHighlight.freshTokenizerState(language)

proc initIncrementalHighlight*(
    backend: HighlightBackend,
    initialState: TokenizerState,
    states: openArray[TokenizerState],
    lineCount: int,
): IncrementalHighlight =
  ## The cache of a text of `lineCount` lines whose first ones have `states`.
  IncrementalHighlight(
    backend: backend,
    initialState: initialState,
    lineStates: initLineStateCache(states),
    settled: states.len,
    reuse: 0 .. -1,
    lastWritten: -1,
    lineCount: lineCount,
  )

proc followLineCount(incrHighlight: IncrementalHighlight, lineCount: int) =
  ## Take `lineCount` lines as what the last write left. Another number than
  ## before moved the rows below it.
  let
    by = lineCount - incrHighlight.lineCount
    written = incrHighlight.lastWritten
  incrHighlight.lastWritten = -1
  if by == 0:
    return
  template reuse(): untyped =
    incrHighlight.reuse

  if written < 0:
    reuse = 0 .. -1
  elif reuse.b >= written:
    # Not above the write.
    reuse = max(0, reuse.a + by) .. reuse.b + by
    incrHighlight.moved += by
  incrHighlight.lineCount = lineCount
  incrHighlight.settled = min(incrHighlight.settled, lineCount)

proc noteWrite*(incrHighlight: IncrementalHighlight, rows: Slice[int], lineCount: int) =
  ## `rows` of the text are written, which has `lineCount` lines before that:
  ## `followLineCount` sees afterwards whether it changed them. The rows are
  ## those of the text before the write.
  if incrHighlight == nil or rows.a > rows.b:
    return
  incrHighlight.followLineCount(lineCount)
  template reuse(): untyped =
    incrHighlight.reuse

  # A small margin covers tokens spanning the boundary. None does past a line
  # the cap cut, and reading that one again may cost much.
  proc endsCut(row: int): bool =
    let at =
      if row < incrHighlight.settled:
        row
      elif row in reuse:
        row - incrHighlight.moved
      else:
        return false
    at < incrHighlight.lineStates.len and incrHighlight.lineStates[at].cut

  var kept = rows.a
  while kept > max(0, rows.a - 2) and not endsCut(kept - 1):
    dec kept
  let above = reuse.a .. min(reuse.b, kept - 1)
  # Only one run is kept. The one further down saves the most.
  # The state the last of `rows` had still tells what the next was parsed from.
  reuse.a = max(reuse.a, rows.b)
  if reuse.a > reuse.b and rows.b < incrHighlight.settled:
    reuse = rows.b .. incrHighlight.settled - 1
    incrHighlight.moved = 0
  if reuse.a > reuse.b:
    reuse = above
  incrHighlight.settled = min(incrHighlight.settled, kept)
  incrHighlight.lastWritten = rows.b
  incrHighlight.retryFailed = true

proc captureTokenizerState*(g: GeneralTokenizer): TokenizerState =
  ## Capture tokenizer state at a line boundary. CSS's `codeOnLine` is about
  ## the line before it, even when a host such as Markdown took the break.
  result = TokenizerState(state: g.state, lang: g.lang)
  result.lang.css.codeOnLine = false

proc restoreTokenizerState*(g: var GeneralTokenizer, state: TokenizerState) =
  ## Restore tokenizer state captured by `captureTokenizerState`.
  g.state = state.state
  g.lang = state.lang

proc `$`*(highlight: Highlight): string =
  result = "Highlight: ["
  for i, s in highlight.colorSegments:
    result &=
      fmt"ColorSegment(firstRow: {$s.firstRow}, firstColumn: {$s.firstColumn}, lastRow: {$s.lastRow}, lastColumn: {$s.lastColumn}, color: {s.color})"
    if i < highlight.colorSegments.high:
      result.add ", "
  result.add "]"
  if highlight.semantic.len > 0:
    result.add fmt" semantic(v={$highlight.semanticContentVersion}): {{"
    # Table iteration order is unspecified; sort rows for reproducible output.
    var rows: seq[int]
    for row in highlight.semantic.keys:
      rows.add(row)
    rows.sort()
    for i, row in rows:
      if i > 0:
        result.add ", "
      result.add fmt"{$row}: ["
      for j, t in highlight.semantic[row].tokens:
        if j > 0:
          result.add ", "
        result.add fmt"({$t.firstColumn}+{$t.length}={t.color})"
      result.add "]"
    result.add "}"

proc len*(highlight: Highlight): int {.inline.} =
  highlight.colorSegments.len

proc high*(highlight: Highlight): int {.inline.} =
  highlight.colorSegments.high

proc `[]`*(highlight: Highlight, i: int): ColorSegment {.inline.} =
  highlight.colorSegments[i]

proc `[]`*(highlight: Highlight, i: BackwardsIndex): ColorSegment {.inline.} =
  highlight.colorSegments[highlight.colorSegments.len - int(i)]

proc findOverlayToken(tokens: openArray[SemanticOverlayToken], col: int): int =
  ## Index of the token containing `col`, or -1. Tokens are sorted and disjoint.
  ## Takes `openArray` so callers can pass a seq borrowed from a Table entry
  ## without a per-cell value copy on the hot render path.
  if tokens.len == 0:
    return -1
  var lo = 0
  var hi = tokens.len - 1
  var idx = -1
  while lo <= hi:
    let mid = (lo + hi) div 2
    if tokens[mid].firstColumn <= col:
      idx = mid
      lo = mid + 1
    else:
      hi = mid - 1
  if idx < 0:
    return -1
  let t = tokens[idx]
  if col < t.firstColumn + t.length:
    return idx
  return -1

proc rowWindow(segs: openArray[ColorSegment], firstRow, lastRow: int): (int, int) =
  ## Index range of the segments that touch rows `firstRow .. lastRow`.
  ## Segments are sorted and disjoint, so both `firstRow` and `lastRow` grow
  ## along the seq.
  let first = segs.lowerBound(firstRow) do(seg: ColorSegment, row: int) -> int:
    if seg.lastRow < row: -1 else: 1
  let last = segs.lowerBound(lastRow) do(seg: ColorSegment, row: int) -> int:
    if seg.firstRow <= row: -1 else: 1
  (first, last)

type
  RowColors* = object
    ## The color segments that touch one row, read in place: look a row up
    ## again once the segments change. Without `source` there are none, and the
    ## overlays still go by `row`.
    row: int
    source: Highlight ## Holds the segments
    first, last: int ## `source.colorSegments[first ..< last]`

  SegmentWalk* = object
    ## Where the last segment lookup on a row landed. Lookups that move forward
    ## (the row's cells, left to right) step from there instead of searching
    ## again.
    index: int = -1

const MaxWalkSteps = 8 ## Segments a lookup steps over before it searches instead.

proc rowColors*(highlight: Highlight, row: int): RowColors =
  ## The colors of `row`.
  let (first, last) = highlight.colorSegments.rowWindow(row, row)
  RowColors(row: row, source: highlight, first: first, last: last)

proc noColors*(row: int): RowColors =
  ## `row` without colors of its own.
  RowColors(row: row)

proc segmentIndex*(colors: RowColors, walk: var SegmentWalk, col: int): int =
  ## The segment holding column `col` of the row, or -1 for none. The procs
  ## that take this as `seg` use it unchecked: pass it only with the same
  ## `colors`.
  if colors.first >= colors.last:
    return -1
  let row = colors.row
  template segs(): untyped =
    colors.source.colorSegments

  template startsBy(i: int): bool =
    (segs[i].firstRow, segs[i].firstColumn) <= (row, col)

  # The last segment starting at or before `col`.
  var i = walk.index
  if i notin colors.first ..< colors.last or not startsBy(i):
    i = colors.first
    if not startsBy(i):
      return -1
  var steps = 0
  while i + 1 < colors.last and startsBy(i + 1):
    inc i
    inc steps
    if steps == MaxWalkSteps:
      # The answer is at or after `i`: search only that part.
      var ub = colors.last
      while ub - i > 1:
        let mid = (i + ub) div 2
        if startsBy(mid):
          i = mid
        else:
          ub = mid
      break
  walk.index = i
  if (row, col) > (segs[i].lastRow, segs[i].lastColumn): -1 else: i

proc segmentIndex(colors: RowColors, col: int): int =
  var walk = SegmentWalk()
  colors.segmentIndex(walk, col)

proc getColorPair*(
    highlight: Highlight, colors: RowColors, col, seg: int
): EditorColorPairIndex =
  ## The color at column `col` of the row of `colors`, where segment `seg`
  ## (`segmentIndex`) is.
  ## Priority: diagnostic overlay > semantic overlay > base segment.
  let line = colors.row
  highlight.diagnosticOverlay.withValue(line, lineOv):
    for i in countdown(lineOv[].cells.high, 0):
      let cell = lineOv[].cells[i]
      if cell.firstColumn <= col and col <= cell.lastColumn:
        return cell.color

  if highlight.semantic.len > 0:
    # `withValue` aliases the stored entry via a pointer, avoiding the seq
    # ref-count bump that `getOrDefault` would incur on this per-cell path.
    var hitColor = EditorColorPairIndex.default
    var hit = false
    highlight.semantic.withValue(line, lineOv):
      let ovIdx = findOverlayToken(lineOv.tokens, col)
      if ovIdx >= 0:
        hitColor = lineOv.tokens[ovIdx].color
        hit = true
    if hit:
      return hitColor

  if seg < 0:
    EditorColorPairIndex.default
  else:
    colors.source.colorSegments[seg].color

proc getColorPair*(highlight: Highlight, line, col: int): EditorColorPairIndex =
  let colors = highlight.rowColors(line)
  highlight.getColorPair(colors, col, colors.segmentIndex(col))

proc getSegmentModifiers*(
    highlight: Highlight,
    colors: RowColors,
    col, seg: int,
    syntaxExtra: set[StyleModifier] = {},
): set[StyleModifier] =
  ## The modifiers at column `col` of the row of `colors`, where segment `seg`
  ## (`segmentIndex`) is. Syntax and semantic-overlay modifiers are unioned (so
  ## e.g. URI underline survives a semantic hit). A diagnostic overlay hit
  ## replaces the syntax layer (matching the bake) but still unions with
  ## semantic.
  ## `syntaxExtra` joins the syntax layer (the URI underline found while
  ## drawing).
  let line = colors.row
  var mods: set[StyleModifier] = {}
  var diagHit = false

  highlight.diagnosticOverlay.withValue(line, lineOv):
    for i in countdown(lineOv[].cells.high, 0):
      let cell = lineOv[].cells[i]
      if cell.firstColumn <= col and col <= cell.lastColumn:
        mods = cell.style.modifiers
        diagHit = true
        break

  if not diagHit:
    if seg >= 0:
      mods = colors.source.colorSegments[seg].style.modifiers
    mods = mods + syntaxExtra

  if highlight.semantic.len > 0:
    highlight.semantic.withValue(line, lineOv):
      let ovIdx = findOverlayToken(lineOv.tokens, col)
      if ovIdx >= 0:
        mods = mods + lineOv.tokens[ovIdx].style.modifiers

  return mods

proc getSegmentModifiers*(
    highlight: Highlight, line, col: int, syntaxExtra: set[StyleModifier] = {}
): set[StyleModifier] =
  let colors = highlight.rowColors(line)
  highlight.getSegmentModifiers(colors, col, colors.segmentIndex(col), syntaxExtra)

proc getSegmentBg*(colors: RowColors, seg: int): Option[ColorValue] =
  ## The background segment `seg` (`segmentIndex`) sets, if any.
  if seg >= 0 and colors.source.colorSegments[seg].style.bg.kind != Default:
    return some(colors.source.colorSegments[seg].style.bg)
  none(ColorValue)

proc getSegmentBg*(highlight: Highlight, line, col: int): Option[ColorValue] =
  let colors = highlight.rowColors(line)
  colors.getSegmentBg(colors.segmentIndex(col))

proc literalStyleAt*(colors: RowColors, seg: int): Style =
  ## With `literalColors`: the style to draw where segment `seg`
  ## (`segmentIndex`) is.
  if seg >= 0:
    colors.source.colorSegments[seg].style
  else:
    Style()

proc literalStyleAt*(highlight: Highlight, line, col: int): Style =
  ## With `literalColors`: the style to draw at (`line`, `col`).
  let colors = highlight.rowColors(line)
  colors.literalStyleAt(colors.segmentIndex(col))

template isIntersect(s, t: ColorSegment): bool =
  not (
    (t.lastRow, t.lastColumn) < (s.firstRow, s.firstColumn) or
    (s.lastRow, s.lastColumn) < (t.firstRow, t.firstColumn)
  )

template contains(s, t: ColorSegment): bool =
  (
    (s.firstRow, s.firstColumn) <= (t.firstRow, t.firstColumn) and
    (t.lastRow, t.lastColumn) <= (s.lastRow, s.lastColumn)
  )

proc overwrite(s, t: ColorSegment): seq[ColorSegment] =
  ## Overwrite `s` with t

  proc prev(pos: Position): Position =
    if pos.column > 0:
      (pos.row, pos.column - 1)
    else:
      (pos.row - 1, high(int))

  proc next(pos: Position): Position =
    (pos.row, pos.column + 1)

  if not s.isIntersect(t):
    return @[s]

  if t.contains(s):
    return @[
      ColorSegment(
        firstRow: s.firstRow,
        firstColumn: s.firstColumn,
        lastRow: s.lastRow,
        lastColumn: s.lastColumn,
        color: t.color,
        style: t.style,
      )
    ]

  if s.contains(t):
    if (s.firstRow, s.firstColumn) < (t.firstRow, t.firstColumn):
      let last = prev((t.firstRow, t.firstColumn))
      result.add(
        ColorSegment(
          firstRow: s.firstRow,
          firstColumn: s.firstColumn,
          lastRow: last.row,
          lastColumn: last.column,
          color: s.color,
          style: s.style,
        )
      )

    result.add(t)

    if (t.lastRow, t.lastColumn) < (s.lastRow, s.lastColumn):
      let first = next((t.lastRow, t.lastColumn))
      result.add(
        ColorSegment(
          firstRow: first.row,
          firstColumn: first.column,
          lastRow: s.lastRow,
          lastColumn: s.lastColumn,
          color: s.color,
          style: s.style,
        )
      )

    return result

  if (t.firstRow, t.firstColumn) < (s.firstRow, s.firstColumn):
    let first = next((t.lastRow, t.lastColumn))
    result.add(
      ColorSegment(
        firstRow: s.firstRow,
        firstColumn: s.firstColumn,
        lastRow: t.lastRow,
        lastColumn: t.lastColumn,
        color: t.color,
        style: t.style,
      )
    )

    result.add(
      ColorSegment(
        firstRow: first.row,
        firstColumn: first.column,
        lastRow: s.lastRow,
        lastColumn: s.lastColumn,
        color: s.color,
        style: s.style,
      )
    )
  else:
    let last = prev((t.firstRow, t.firstColumn))
    result.add(
      ColorSegment(
        firstRow: s.firstRow,
        firstColumn: s.firstColumn,
        lastRow: last.row,
        lastColumn: last.column,
        color: s.color,
        style: s.style,
      )
    )

    result.add(
      ColorSegment(
        firstRow: t.firstRow,
        firstColumn: t.firstColumn,
        lastRow: s.lastRow,
        lastColumn: s.lastColumn,
        color: t.color,
        style: t.style,
      )
    )

proc replaceSegments*(
    segs: var seq[ColorSegment], first, last: int, repl: openArray[ColorSegment]
) =
  ## Replace `segs[first ..< last]` with `repl`, shifting the segments after
  ## it in place. A buffer's segments are one large seq: building a new one
  ## per change costs a copy of all of them, and the allocator keeps the old
  ## block.
  static:
    doAssert supportsCopyMem(ColorSegment)
  let
    oldLen = segs.len
    delta = repl.len - (last - first)
  if delta > 0:
    segs.setLen(oldLen + delta)
  if delta != 0 and last < oldLen:
    moveMem(
      addr segs[last + delta], addr segs[last], (oldLen - last) * sizeof(ColorSegment)
    )
  if delta < 0:
    segs.setLen(oldLen + delta)
  if repl.len > 0:
    copyMem(addr segs[first], unsafeAddr repl[0], repl.len * sizeof(ColorSegment))

proc overwrite*(highlight: var Highlight, colorSegment: ColorSegment) =
  ## Overwrite `highlight` with colorSegment.
  ##
  ## Segments are sorted by (firstRow, firstColumn), so the affected window
  ## is found via binary search on `firstRow`/`lastRow` and replaced in
  ## place; the segments around it are not touched.
  let (startIdx, endIdx) =
    highlight.colorSegments.rowWindow(colorSegment.firstRow, colorSegment.lastRow)
  if startIdx >= endIdx:
    # No segment overlaps the row range — nothing to do.
    return

  # Worst case: each affected segment splits into 3 (s contains t).
  var repl = newSeqOfCap[ColorSegment]((endIdx - startIdx) * 3)
  for i in startIdx ..< endIdx:
    repl.add(highlight.colorSegments[i].overwrite(colorSegment))
  highlight.colorSegments.replaceSegments(startIdx, endIdx, repl)

proc findWithin(s, sub: string, start, last: int): int =
  ## Where `sub` first lies wholly in `s[start .. last]`, or -1. Unlike std
  ## `find` of a string with `last`, builds no skip table per call; `find` of
  ## a char runs `memchr`.
  let
    n = sub.len
    stop = last - n + 1
  var i = start
  while i <= stop:
    i = s.find(sub[0], i, stop)
    if i < 0:
      return -1
    if equalMem(unsafeAddr s[i], unsafeAddr sub[0], n):
      return i
    inc i
  -1

iterator reservedWordRanges(
    s: string,
    first, last: int,
    reservedWords: seq[ReservedWord],
    color: EditorColorPairIndex,
): (int, int, EditorColorPairIndex) =
  ## `s[first .. last]` cut at each reserved word, nearest first, as byte
  ## ranges with their colors. An empty piece ends before it starts.
  var start = first
  while true:
    if start > last:
      yield (start, last, color)
      break
    var
      found: bool
      pos = int.high
      reservedWord: ReservedWord

    # search minimum pos
    for r in reservedWords:
      # An empty word always matches at 0 and would never advance.
      if r.word.len == 0:
        continue
      let p = s.findWithin(r.word, start, last)
      if p < 0:
        continue
      if p <= pos:
        pos = p
        reservedWord = r
      found = true
    if not found:
      yield (start, last, color)
      break

    let wordEnd = pos + reservedWord.word.len
    yield (start, pos - 1, color)
    yield (pos, wordEnd - 1, reservedWord.color)
    start = wordEnd

proc charSizeWithin(s: string, i, last: int): int {.inline.} =
  ## The size of the character at `i` in `s[i .. last]`, as `chars` steps over
  ## that text cut out: a character running past `last` is a byte alone.
  if s[i].uint8 < 0x80'u8:
    return 1
  result = s.runeSizeAt(i)
  if i + result > last + 1:
    result = 1

proc getEditorColorPair(
    kind: TokenClass, language: SourceLanguage
): EditorColorPairIndex =
  # Markdown language uses dedicated color pair for code blocks
  if language == langMarkdown:
    case kind
    of gtLongStringLit:
      return EditorColorPairIndex.markdownCodeBlock
    else:
      discard # Fall through to default mapping

  # Diff language uses dedicated color pairs
  if language == langDiff:
    return
      case kind
      of gtStringLit: EditorColorPairIndex.diffViewerAddedLine
      of gtComment: EditorColorPairIndex.diffViewerDeletedLine
      of gtPreprocessor: EditorColorPairIndex.diffViewerHeader
      of gtKeyword: EditorColorPairIndex.diffViewerMeta
      else: EditorColorPairIndex.default

  case kind
  of gtOperator:
    EditorColorPairIndex.operator
  of gtBuiltin:
    EditorColorPairIndex.builtin
  of gtKeyword:
    EditorColorPairIndex.keyword
  of gtBoolean:
    EditorColorPairIndex.boolean
  of gtSpecialVar:
    EditorColorPairIndex.specialVar
  of gtCharLit:
    EditorColorPairIndex.charLit
  of gtStringLit:
    EditorColorPairIndex.stringLit
  of gtLongStringLit:
    EditorColorPairIndex.stringLit
  # XML CDATA is raw character data — color the whole section (delimiters
  # included) like a long string so it stands out from parsed markup.
  of gtCData:
    EditorColorPairIndex.stringLit
  of gtBinNumber:
    EditorColorPairIndex.binNumber
  of gtDecNumber:
    EditorColorPairIndex.decNumber
  of gtFloatNumber:
    EditorColorPairIndex.floatNumber
  of gtHexNumber:
    EditorColorPairIndex.hexNumber
  of gtOctNumber:
    EditorColorPairIndex.octNumber
  of gtComment:
    EditorColorPairIndex.comment
  of gtLongComment:
    EditorColorPairIndex.longComment
  of gtDocComment:
    EditorColorPairIndex.docComment
  of gtDocLongComment:
    EditorColorPairIndex.docLongComment
  of gtPreprocessor:
    EditorColorPairIndex.preprocessor
  of gtFunctionName:
    EditorColorPairIndex.functionName
  of gtTypeName:
    EditorColorPairIndex.typeName
  of gtBuiltinType:
    EditorColorPairIndex.builtinType
  of gtWhitespace:
    EditorColorPairIndex.whitespace
  of gtPragma:
    EditorColorPairIndex.pragma
  of gtIdentifier:
    EditorColorPairIndex.identifier
  of gtTable:
    EditorColorPairIndex.table
  of gtDate:
    EditorColorPairIndex.date
  of gtLogError:
    EditorColorPairIndex.logError
  of gtLogWarning:
    EditorColorPairIndex.logWarning
  of gtLogInfo:
    EditorColorPairIndex.logInfo
  of gtLogUuid:
    EditorColorPairIndex.logUuid
  of gtKey:
    EditorColorPairIndex.property
  of gtHeading:
    EditorColorPairIndex.markdownHeading
  of gtInlineCode, gtCodeFence:
    EditorColorPairIndex.markdownCode
  of gtHyperlink:
    EditorColorPairIndex.markdownLinkUrl
  of gtListMarker:
    EditorColorPairIndex.markdownListMarker
  of gtFrontmatter:
    EditorColorPairIndex.markdownFrontmatter
  else:
    EditorColorPairIndex.default

func tokenizerLeftBuffer(first, last: int): bool =
  ## True when the tokenizer left the buffer (start past the end, or a
  ## negative length) — slicing would raise RangeDefect. The class was fixed
  ## point-wise in the YAML tokenizer, but most language tokenizers are
  ## unaudited; callers truncate to end-of-input instead of crashing. A
  ## zero-length in-bounds token is `first == last + 1` and harmlessly
  ## continues. Shared by the full and incremental consumer loops so the two
  ## cannot drift on truncation behavior; loud under `debugHighlight` so the
  ## next tokenizer bounds bug fails a fuzz run with a trace instead of
  ## silently un-highlighting the rest of the chunk.
  result = first > last + 1
  when defined(debugHighlight):
    doAssert not result, "tokenizer left the buffer: first=" & $first & " last=" & $last

proc spaceNuls*(text: var string) =
  ## Make each NUL in `text` a space: tokenizers take NUL for end of input,
  ## and a line may hold one (`\n` in a :s replacement does).
  var i = text.find('\0')
  while i >= 0:
    text[i] = ' '
    i = text.find('\0', i + 1)

proc initHighlight*(
    lines: seq[string] = @[], color = EditorColorPairIndex.default
): Highlight =
  ## Return highlighting for the plain text.
  ##
  ## Lines are taken as strings, not runes: a `seq[Rune]` would have to be
  ## re-encoded to reach the tokenizer, and the carrier rune standing for an
  ## undecodable byte does not survive that round trip.

  var colorSegments: seq[ColorSegment]
  for i in 0 .. lines.high:
    let lastColumn = lines[i].charLen - 1
    colorSegments.add ColorSegment(
      firstRow: i,
      firstColumn: 0,
      lastRow: i,
      lastColumn: lastColumn,
      color: color,
      style: defaultStyle,
    )

  return Highlight(colorSegments: colorSegments)

proc initHighlight*(
    lines: seq[string], reservedWords: seq[ReservedWord], language: SourceLanguage
): Highlight =
  if language == SourceLanguage.langNone:
    return initHighlight(lines)

  # Every line ends with its `\n`, the last too: a lexer reads the end of a
  # line the same way wherever the buffer ends (see `buildBufferStrCapped`).
  var totalLen = 0
  for i in 0 .. lines.high:
    totalLen += lines[i].len + 1
  var bufferStr = newStringOfCap(totalLen)
  for i in 0 .. lines.high:
    bufferStr.add lines[i]
    bufferStr.add '\n'
  bufferStr.spaceNuls()

  var
    currentRow, currentColumn: int
    colorSegments: seq[ColorSegment]

  template splitByNewline(str, c: typed) =
    const Newline = Rune('\n')
    var
      cs = ColorSegment(
        firstRow: currentRow,
        firstColumn: currentColumn,
        lastRow: currentRow,
        lastColumn: currentColumn,
        color: c,
        style: defaultStyle,
      )
      empty = true
    for (r, _) in str.chars:
      if r == Newline:
        # push an empty segment
        if empty:
          let color = EditorColorPairIndex.default
          colorSegments.add(
            ColorSegment(
              firstRow: currentRow,
              firstColumn: currentColumn,
              lastRow: currentRow,
              lastColumn: currentColumn - 1,
              color: color,
              style: defaultStyle,
            )
          )
        else:
          colorSegments.add(cs)
        inc(currentRow)
        currentColumn = 0
        cs.firstRow = currentRow
        cs.firstColumn = currentColumn
        cs.lastRow = currentRow
        cs.lastColumn = currentColumn
        empty = true
      else:
        cs.lastColumn = currentColumn
        inc(currentColumn)
        empty = false
    if not empty:
      colorSegments.add(cs)

  var token = GeneralTokenizer()
  token.initGeneralTokenizer(bufferStr)

  while true:
    token.getNextToken(language)

    if token.kind == gtEof:
      break

    let
      first = token.start

      # Make it complete even if it's incomplete.
      last =
        if first + token.length - 1 > bufferStr.high:
          bufferStr.high
        else:
          first + token.length - 1

    if tokenizerLeftBuffer(first, last):
      break

    block:
      # Increment `currentRow` if newlines only.
      let str = bufferStr[first .. last]
      if str != "" and
          all(
            str,
            proc(x: char): bool =
              x == '\n',
          ):
        currentRow += last - first + 1
        currentColumn = 0
        continue

    let color = getEditorColorPair(token.kind, language)

    if token.kind == gtComment:
      for (lo, hi, c) in bufferStr.reservedWordRanges(first, last, reservedWords, color):
        if hi < lo:
          continue
        splitByNewline(bufferStr[lo .. hi], c)
      continue

    splitByNewline(bufferStr[first .. last], color)

  return Highlight(colorSegments: colorSegments)

func capturedBoundaryState(
    token: GeneralTokenizer, language: SourceLanguage
): TokenClass =
  ## The state stored at a line boundary INSIDE `token`. Multi-line token
  ## kinds force the kind itself so an incremental reparse entering one of
  ## the spanned lines resumes the construct (the tokenizer's post-state is
  ## the value after the token completes, not the per-line value). `gtCData`
  ## (XML CDATA, emitted by no other tokenizer) resumes mid-section directly
  ## through the tokenizer's `g.state == gtCData` branch — forced here, but
  ## deliberately NOT in `MultiLineKinds` (no rewind needed; see the comment
  ## there). Lisp strings span lines and resume via `state == gtStringLit`
  ## (unlike Rust, which parks `gtLongStringLit` at the boundary and uses
  ## `gtStringLit` only for a mid-line pending escape). Everything else
  ## resumes from the tokenizer's own state. Shared by the boundary capture
  ## and the `debugHighlight` resumability assertion so the two cannot drift.
  if token.kind in {gtLongStringLit, gtLongComment, gtDocLongComment, gtCData} or
      (token.kind == gtStringLit and language == SourceLanguage.langLisp):
    token.kind
  else:
    token.state

proc capturedInteriorState(
    token: GeneralTokenizer, language: SourceLanguage
): TokenizerState =
  ## The state stored at a line boundary inside `token`.
  result = captureTokenizerState(token)
  result.state = capturedBoundaryState(token, language)

when defined(moe.matter) or defined(features.moe.matter):
  proc matterColor(category: MatterColorCategory): EditorColorPairIndex =
    case category
    of mccComment: comment
    of mccString: stringLit
    of mccNumber: decNumber
    of mccKeyword: keyword
    of mccFunction: functionName
    of mccType: typeName
    of mccBuiltin: builtin
    of mccIdentifier: identifier
    of mccBoolean: boolean
    of mccOperator: operator
    of mccPreprocessor: preprocessor
    of mccProperty: property
    of mccDefault: default

  proc initMatterHighlight(
      bufferStr: string,
      startLine, endLine: int,
      initialState: TokenizerState,
      reservedWords: seq[ReservedWord],
      language: SourceLanguage,
      tailSegments: seq[ColorSegment],
      colors, timed: bool,
  ): tuple[segments: seq[ColorSegment], lineStates: seq[TokenizerState]] =
    let
      # Bare CR is a character in a buffer line, not an extra cached row.
      lines = bufferStr.split('\n')
      words = reservedWords.filterIt(it.word.len > 0)
      timeLimitMs = if timed: MatterTimeLimitMs else: 0
    var
      state = initialState.matterState
      tailIndex = 0
    for offset in 0 ..< max(0, endLine - startLine + 1):
      let
        line =
          if offset < lines.len:
            lines[offset]
          else:
            ""
        row = startLine + offset
        parsed = tokenizeMatterLine(line, language, state, timeLimitMs)
      if not colors:
        state = parsed.nextState
        result.lineStates.add(TokenizerState(backend: hbMatter, matterState: state))
        continue
      let style =
        if language == langMarkdown and
            (state.isMatterCodeBlock or parsed.nextState.isMatterCodeBlock):
          Style(bg: getThemeStyle(EditorColorPairIndex.markdownCodeBlock).bg)
        else:
          defaultStyle
      state = parsed.nextState

      # One linear pass per line, rather than rescanning every token's prefix.
      # All bytes within a character map to its editor column; malformed bytes
      # each occupy one column, just as they do in the buffer and renderer.
      var columns = newSeq[int](line.len + 1)
      var bytePos, column: int
      while bytePos < line.len:
        let size = line.runeSizeAt(bytePos)
        for i in bytePos ..< bytePos + size:
          columns[i] = column
        bytePos += size
        inc column
      columns[line.len] = column

      template addSpan(first, last: int, spanColor: EditorColorPairIndex) =
        if columns[last] > columns[first]:
          result.segments.add(
            ColorSegment(
              firstRow: row,
              lastRow: row,
              firstColumn: columns[first],
              lastColumn: columns[last] - 1,
              color: spanColor,
              style: style,
            )
          )

      if parsed.spans.len == 0:
        # No spans, also when tokenization is interrupted: the row is plain.
        result.segments.add(
          ColorSegment(
            firstRow: row,
            lastRow: row,
            firstColumn: 0,
            lastColumn: column - 1,
            color: EditorColorPairIndex.default,
            style: style,
          )
        )
      else:
        for span in parsed.spans:
          let
            first = clamp(span.firstByte, 0, line.len)
            last = clamp(span.lastByte, first, line.len)
            color = matterColor(span.category)
          if span.category == mccComment and words.len > 0:
            for (lo, hi, partColor) in line.reservedWordRanges(
              first, last - 1, words, color
            ):
              addSpan(lo, hi + 1, partColor)
          else:
            addSpan(first, last, color)

      # Capped tails are already sorted by relative row and follow every token
      # on their line. Keep the same absolute-row contract as the builtin path.
      while tailIndex < tailSegments.len and tailSegments[tailIndex].firstRow == offset:
        var tail = tailSegments[tailIndex]
        tail.firstRow += startLine
        tail.lastRow += startLine
        result.segments.add(tail)
        inc tailIndex
      result.lineStates.add(TokenizerState(backend: hbMatter, matterState: state))

const MultiLineKinds* =
  {gtLongComment, gtDocLongComment, gtLongStringLit, gtStringLit, gtKey, gtCharLit}
  ## States of a token running over a line boundary: one captured there is
  ## `inexact`, unless the parse ended with the line. `gtStringLit`/`gtKey`/
  ## `gtCharLit` cover strings that span lines; `gtCData` has no auxiliary
  ## state.

proc carryLineContext(
    language: SourceLanguage,
    lineStates: var seq[TokenizerState],
    bufferStr: string,
    entering: LangState,
    firstRow = 0,
) =
  ## Fill in the context of the lines above each boundary, for a language that
  ## resolves a construct against them. Done from the text, not in the lexer: a
  ## token can cross many lines, but every boundary it crosses needs its own
  ## value. `entering` holds the context entering the buffer, and `lineStates`
  ## starts with the state past line `firstRow` of it.
  case language
  of SourceLanguage.langYaml:
    var
      above = entering.yaml
      row = -firstRow
      lineStart = 0
    for i in 0 .. bufferStr.len:
      let atEnd = i == bufferStr.len
      if atEnd or bufferStr[i] in {'\n', '\r'}:
        above.noteYamlLine(bufferStr, lineStart, i)
        lineStart = i + 1
        if (atEnd or bufferStr[i] == '\n') and row < lineStates.len:
          if row >= 0:
            lineStates[row].lang.yaml.headerIndentAbove = above.headerIndentAbove
          inc row
  else:
    discard

proc stateAfterLines*(
    g: GeneralTokenizer, text: string, language: SourceLanguage
): TokenizerState =
  ## The state entering the line after `text`, whole lines of which `g` has read
  ## the last token, as the highlight keeps it.
  var states = @[captureTokenizerState(g)]
  carryLineContext(language, states, text, g.lang, text.count('\n') - 1)
  states[0]

func resumable(state: sink TokenizerState, language: SourceLanguage): TokenizerState =
  ## `state`, where the tokenizer stopped, as one a line can start from.
  ##
  ## Markdown may stop with a state that holds only within a line (`gtCodeFence`
  ## before a fence's language name); normalize it away. Fenced-code
  ## continuation states must NOT be normalized: the sub-tokenizer consumed the
  ## newline and resumes on exactly the states below.
  const MarkdownResumableStates = {
    gtDocLongComment, gtLongStringLit, gtLongComment, gtStringLit, gtCData, gtCharLit,
    gtKey,
  }
  result = state
  if language == SourceLanguage.langMarkdown and
      result.state notin MarkdownResumableStates:
    result.state = gtWhitespace

proc initHighlightIncrementalFromStr*(
    bufferStr: string,
    startLine: int,
    endLine: int,
    initialState: TokenizerState,
    reservedWords: seq[ReservedWord],
    language: SourceLanguage,
    tailSegments: seq[ColorSegment] = @[],
    colors = true,
    timed = true,
): tuple[segments: seq[ColorSegment], lineStates: seq[TokenizerState]] =
  ## Core implementation that works directly with a pre-built buffer string.
  ## Without `colors`, only the line states are made. Without `timed`, Matter
  ## has no time limit: for lines known to parse within it.
  ##
  ## Guarantees `lineStates.len == endLine - startLine + 1` — one entry per
  ## line in the range, where `lineStates[i]` is the state entering line
  ## `startLine + i + 1` — even when the tokenizer stops before the end of
  ## the buffer (interior NUL, defensive break). Consumers index into it
  ## positionally and must be able to rely on this.
  when defined(moe.matter) or defined(features.moe.matter):
    if initialState.backend == hbMatter:
      return initMatterHighlight(
        bufferStr, startLine, endLine, initialState, reservedWords, language,
        tailSegments, colors, timed,
      )

  var
    currentRow = startLine
    # The row of the segments being made: `currentRow` is past the token.
    colorRow = startLine
    currentColumn: int
    colorSegments: seq[ColorSegment]
    lineStates: seq[TokenizerState]
    codeBlockSegStyle = defaultStyle

  # Split `bufferStr[lo .. hi]` by newlines into the segments of its lines,
  # read in place: copying each token cost more than lexing it. The line
  # states are captured per token, colors or not (`captureLineStates`).
  template splitByNewline(lo, hi: int, c: typed) =
    var
      cs = ColorSegment(
        firstRow: colorRow,
        firstColumn: currentColumn,
        lastRow: colorRow,
        lastColumn: currentColumn,
        color: c,
        style: codeBlockSegStyle,
      )
      empty = true
      i = lo
    while i <= hi:
      if bufferStr[i] == '\n':
        # push an empty segment
        if empty:
          let color = EditorColorPairIndex.default
          colorSegments.add(
            ColorSegment(
              firstRow: colorRow,
              firstColumn: currentColumn,
              lastRow: colorRow,
              lastColumn: currentColumn - 1,
              color: color,
              style: codeBlockSegStyle,
            )
          )
        else:
          colorSegments.add(cs)

        inc(colorRow)
        currentColumn = 0
        cs.firstRow = colorRow
        cs.firstColumn = currentColumn
        cs.lastRow = colorRow
        cs.lastColumn = currentColumn
        empty = true
        inc i
      else:
        cs.lastColumn = currentColumn
        inc(currentColumn)
        empty = false
        i += bufferStr.charSizeWithin(i, hi)
    if not empty:
      colorSegments.add(cs)

  template captureLineStates(first, last: int) =
    # One state per line end the token takes in, forcing a resumable state
    # for multi-line tokens (see `capturedBoundaryState`). When the token ends
    # on a newline, the next line is OUTSIDE it, so its entering state is the
    # token's real post-state, not the continuation kind forced above. Matters
    # for tokens that eat their trailing newline (a YAML block scalar `|`/`>`
    # ending at the dedent, back in `gtOther`); a no-op otherwise.
    # `find` is memchr, so this second pass over the token stays cheap.
    var nl =
      if last >= first:
        bufferStr.find('\n', first, last)
      else:
        -1
    while nl >= 0:
      lineStates.add(capturedInteriorState(token, language))
      inc currentRow
      nl =
        if nl < last:
          bufferStr.find('\n', nl + 1, last)
        else:
          -1
    if last >= first and bufferStr[last] == '\n':
      lineStates[^1] = captureTokenizerState(token)

  var token = GeneralTokenizer()
  token.initGeneralTokenizer(bufferStr)

  # At line 0 keep `defaultLangState()` from `initGeneralTokenizer`; a
  # zero-seed `initialState` would clobber astro/markdown firstLine and miss
  # the frontmatter fence.
  if startLine > 0:
    token.restoreTokenizerState(initialState)

  while true:
    token.getNextToken(language)

    if token.kind == gtEof:
      break

    let
      first = token.start
      # Make it complete even if it's incomplete
      last =
        if first + token.length - 1 > bufferStr.high:
          bufferStr.high
        else:
          first + token.length - 1

    if tokenizerLeftBuffer(first, last):
      break

    captureLineStates(first, last)

    block:
      # A run of newlines: its lines get no segments.
      var newlinesOnly = last >= first
      for i in first .. last:
        if bufferStr[i] != '\n':
          newlinesOnly = false
          break
      if newlinesOnly:
        colorRow = currentRow
        currentColumn = 0
        continue

    when defined(debugHighlight):
      block:
        # Invariant: a token carrying an interior newline must be resumable at
        # every line boundary it spans — `captureLineStates` above stores
        # either the token kind (forced multi-line set, incl. the Lisp string
        # case) or the tokenizer's post-state, and if that value is a plain
        # gtOther/gtNone an incremental reparse entering one of those lines
        # loses the construct and diverges from a full parse (the bug class
        # behind the YAML chunk-boundary fixes). Newlines-only tokens are
        # handled by the dedicated branch above.
        # gtWhitespace runs legitimately span blank lines in a neutral state:
        # resuming a fresh parse at a blank line reproduces them, so they are
        # exempt.
        let txt = bufferStr[first .. last]
        let nl = txt.find('\n')
        if token.kind != gtWhitespace and nl >= 0 and nl < txt.high:
          let captured = capturedBoundaryState(token, language)
          doAssert captured notin {gtOther, gtNone},
            "non-resumable multi-line token: kind=" & $token.kind & " state=" &
              $token.state & " lang=" & $language

    if not colors:
      continue

    let color = getEditorColorPair(token.kind, language)

    codeBlockSegStyle =
      if language == langMarkdown and token.lang.markdown.inCodeBlock and
          token.kind notin {gtCodeFence, gtWhitespace} and
          not (token.kind == gtKeyword and token.state == gtCodeFence):
        Style(bg: getThemeStyle(EditorColorPairIndex.markdownCodeBlock).bg)
      else:
        defaultStyle

    if token.kind == gtComment:
      for (lo, hi, c) in bufferStr.reservedWordRanges(first, last, reservedWords, color):
        if hi < lo:
          continue
        splitByNewline(lo, hi, c)
      continue

    splitByNewline(first, last, color)

  # Capture final state for the last line. When the tokenizer stopped early
  # (gtEof at an interior NUL byte, or the defensive out-of-bounds break
  # above), this also pads the remaining line boundaries with the stop state:
  # consumers rely on one state per line in [startLine, endLine] — a short
  # array would index out of bounds in the chunked drivers and desynchronize
  # the settled lines from the cache (see `advanceParse`).
  # The padded lines carry no segments (un-highlighted) and resume from the
  # stop state — degraded but stable, matching the break's intent. Every pad
  # row must be resumable, not just the last.
  while currentRow <= endLine:
    lineStates.add(captureTokenizerState(token).resumable(language))
    inc currentRow

  # No lexer writes this context, so `token.lang` still holds the entering value.
  carryLineContext(language, lineStates, bufferStr, token.lang)

  # The last one is where the lexer stopped, so it is exact inside a token too.
  for i in 0 ..< lineStates.high:
    lineStates[i].inexact = lineStates[i].state in MultiLineKinds

  when defined(debugHighlight):
    # The padding above only fixes the short direction; over-length would mean
    # a tokenizer emitted overlapping tokens re-covering a newline, silently
    # desynchronizing the consumers' positional indexing. Pin the documented
    # guarantee in both directions.
    doAssert lineStates.len == endLine - startLine + 1,
      "lineStates length contract violated: " & $lineStates.len & " states for " &
        $(endLine - startLine + 1) & " lines"

  if tailSegments.len == 0 or not colors:
    return (segments: colorSegments, lineStates: lineStates)

  # Merge default-colored tail segments (for cap-truncated lines) into the
  # produced segments, preserving the sorted-by-(row, column) invariant consumers
  # rely on. `tailSegments` rows are 0-based relative to `startLine`; absolutize
  # them to match `colorSegments`. A tail's column is the cap, past every token
  # on its row, so a stable merge places it correctly.
  var tails = tailSegments
  for k in 0 ..< tails.len:
    tails[k].firstRow += startLine
    tails[k].lastRow += startLine

  var merged = newSeqOfCap[ColorSegment](colorSegments.len + tails.len)
  var
    i = 0
    j = 0
  while i < colorSegments.len and j < tails.len:
    if (colorSegments[i].firstRow, colorSegments[i].firstColumn) <=
        (tails[j].firstRow, tails[j].firstColumn):
      merged.add colorSegments[i]
      inc i
    else:
      merged.add tails[j]
      inc j
  while i < colorSegments.len:
    merged.add colorSegments[i]
    inc i
  while j < tails.len:
    merged.add tails[j]
    inc j

  return (segments: merged, lineStates: lineStates)

const
  MaxStateLineLen* = 256 * 1024
    ## Bytes of the longest line read past the line cap for the state it ends in.

  StateBytesPerLine = 256
    ## Bytes read for the state a cut line ends in that cost as much of a parse
    ## budget as one line.

  LookaheadPerByte = 64
    ## Bytes a lexer looks ahead that cost about as much as one it lexes.

  MaxStateLookahead* = 16 * 1024 * 1024
    ## Bytes looked ahead in a cut line before it counts as too long to read.

  StateSight* = 4096
    ## Bytes a lexer sees at least past a token when it reads a cut line for its
    ## state. It sees more when it looks ahead for something further on.

  StateStep = 2048 ## Bytes it reads of the line at least before it sees further.

  LineBoundLanguages = {SourceLanguage.langJson, SourceLanguage.langLog}
    ## Those whose lexers carry nothing from one line to the next.

  PlainChars = Letters + Digits + {' ', ',', '.', '+', '-', '/', '=', '_', ':'}
    ## Characters of data embedded in a line (base64, the path of an SVG), none
    ## of which opens or closes anything alone (see `withoutPlainRuns`).

  PlainEdge = 64 ## Bytes read at each end of a run of `PlainChars`.

  MinKnownLineLen = 8 * 1024
    ## Bytes of the shortest cut line worth remembering the state of.

type KnownCutLine = object ## A cut line read, and what `stateAfterCutLine` gave.
  line: string
  headLen: int
  first: bool ## It is the first line of the text.
  entering: TokenizerState
  language: SourceLanguage
  ended: TokenizerState
  read: int

var
  knownCutLines {.threadvar.}: array[2, KnownCutLine]
    ## The last ones read, as smart indent and the highlight read the same line
    ## several times for one key.
  nextKnownCutLine {.threadvar.}: int

proc stateAfterLine(
    text: string,
    row: int,
    entering: TokenizerState,
    language: SourceLanguage,
    read: var int,
    maxLookahead = int.high,
): Option[TokenizerState] =
  ## The state entering the line after `text`, one line with its `\n` and no
  ## NULs, entered in `entering`; none when its lexer looks ahead more than
  ## `maxLookahead` bytes in all. Adds what it cost to `read`, in bytes lexed.
  ##
  ## Read through a window that moves along it, as lexers look ahead as far as
  ## the line goes, some of them at every token. Only the end of the line is read
  ## with all of it in sight, as YAML looks back from there for the header and
  ## the indent of a block scalar.
  let lineEnd = text.len - 2 # With a `\r`.
  var
    window: string
    base = 0 # Where the window starts in `text`.
    looked = 0
    g = GeneralTokenizer()
  g.initGeneralTokenizer(text)
  if row > 0:
    g.restoreTokenizerState(entering)
  defer:
    read += text.len + looked div LookaheadPerByte
  while true:
    let
      atStart = g
      start = base + g.pos
    var first =
      if start >= lineEnd:
        0
      else:
        max(0, start - StateStep)
    # Not inside blanks: a lexer looks back over them for the start of the line.
    while first > 0 and text[first] in {' ', '\t'}:
      dec first
    var
      size = 2 * StateStep + StateSight
      moved = false
    while not moved:
      let stop = min(text.len, start + size)
      window = text[first ..< stop]
      g = atStart
      g.moveWindow(window, first - base)
      while true:
        lookahead = Lookahead()
        g.getNextToken(language)
        looked += lookahead.scanned
        if looked > maxLookahead:
          return none(TokenizerState)
        let last = min(g.start + g.length - 1, window.high)
        if g.kind == gtEof or tokenizerLeftBuffer(g.start, last):
          if stop == text.len:
            return some(g.stateAfterLines(text, language).resumable(language))
          break
        let past = first + last + 1
        if past == text.len:
          return some(g.stateAfterLines(text, language))
        if stop < text.len and (past > stop - StateSight or lookahead.cutShort):
          # The end of the window may have cut it short, or what tells its kind.
          break
        if past >= start + StateStep or (first > 0 and past >= lineEnd):
          base = first
          moved = true
          break
      size *= 2

func withoutPlainRuns(line: string, maxLen: int): string =
  ## `line` less the middle of its long runs of `PlainChars`, which changes
  ## nothing of the state it ends in. A `/` that may open a comment or a regex
  ## ends a run, and so does a `--`, as either may hide what follows. Longer
  ## than `maxLen`, and not all of it, when that does not make it short enough.
  var
    copied = 0 # What of `line` is in the result or left out.
    runStart = 0
  for i in 0 .. line.len:
    if i < line.len and line[i] in PlainChars and
        not (line[i] == '/' and i > 0 and line[i - 1] notin Letters + Digits + {'_'}) and
        not (line[i] == '-' and i > 0 and line[i - 1] == '-'):
      continue
    if i - runStart > 2 * PlainEdge:
      result.add line[copied ..< runStart + PlainEdge]
      copied = i - PlainEdge
    if result.len + i - copied > maxLen:
      break
    runStart = i + 1
  result.add line[copied ..< min(line.len, copied + max(0, maxLen - result.len) + 1)]

proc readCutLine(
    line, head: string,
    row: int,
    entering: TokenizerState,
    language: SourceLanguage,
    maxRead: int,
): tuple[state: TokenizerState, read: int] =
  ## `stateAfterCutLine`, read anew.
  var text =
    if line.len <= maxRead:
      line
    elif maxRead > 0:
      line.withoutPlainRuns(maxRead)
    else:
      ""
  if text.len in 1 .. maxRead:
    result.read = (line.len - text.len) div LookaheadPerByte
    text.spaceNuls()
    text.add '\n'
    let ended =
      stateAfterLine(text, row, entering, language, result.read, MaxStateLookahead)
    if ended.isSome:
      result.state = ended.get
      return
  result.state = stateAfterLine(head, row, entering, language, result.read).get

proc stateAfterCutLine*(
    line, head: string,
    row: int,
    entering: TokenizerState,
    language: SourceLanguage,
    maxRead = MaxStateLineLen,
): tuple[state: TokenizerState, read: int] =
  ## The state entering the line after `line`, of which the line cap left `head`
  ## (with its `\n` and no NULs), entered in `entering`. At most `maxRead` bytes
  ## of `line` are read, not counting data embedded in it; it is as if a longer
  ## one ended with `head`. `read` is what that costs in bytes lexed, also for a
  ## line it still knows.
  if language in LineBoundLanguages:
    var read: int
    return (stateAfterLine(head, row, entering, language, read).get, 0)
  let maxRead = min(maxRead, MaxStateLineLen)
  if line.len notin MinKnownLineLen .. MaxStateLineLen:
    return readCutLine(line, head, row, entering, language, maxRead)

  for known in knownCutLines:
    if known.language == language and known.headLen == head.len and
        known.first == (row == 0) and known.line == line and
        (row == 0 or known.entering == entering):
      return (known.ended, known.read)
  result = readCutLine(line, head, row, entering, language, maxRead)
  if line.len > maxRead:
    return
  knownCutLines[nextKnownCutLine] = KnownCutLine(
    line: line,
    headLen: head.len,
    first: row == 0,
    entering: entering,
    language: language,
    ended: result.state,
    read: result.read,
  )
  nextKnownCutLine = (nextKnownCutLine + 1) mod knownCutLines.len

type CappedText* = object ## Lines joined for a tokenizer by `addLine`.
  str: string
  tails: seq[ColorSegment]
  rows: int

proc addLine*(text: var CappedText, line: string, maxLineLen: int) =
  ## Add `line` and its `\n`, cut after `maxLineLen` characters: past them no
  ## colors are made (the excess is read only for the state it ends in). A cut
  ## line gets a default-colored "tail" segment over the dropped remainder, on
  ## its row counted from the first line added. `maxLineLen <= 0` disables
  ## capping.
  # Quick reject: byteLen <= cap implies charLen <= cap, so no capping. Only
  # genuinely long lines pay for the character scan.
  var whole = true
  if maxLineLen > 0 and line.len > maxLineLen:
    # charSubStr scans at most `maxLineLen` characters and returns the whole
    # string when the line has <= maxLineLen of them, so `head.len < line.len`
    # exactly means it was truncated.
    let head = line.charSubStr(0, maxLineLen)
    if head.len < line.len:
      whole = false
      text.str.add head
      # lastColumn over-estimates the real column (byte length is an upper
      # bound); safe because the renderer queries getColorPair per real
      # character, so columns past the line end are never looked up.
      text.tails.add ColorSegment(
        firstRow: text.rows,
        firstColumn: maxLineLen,
        lastRow: text.rows,
        lastColumn: line.len - 1,
        color: EditorColorPairIndex.default,
        style: defaultStyle,
      )
  if whole:
    text.str.add line
  text.str.add '\n'
  inc text.rows

proc endsCut(text: CappedText): bool =
  ## Whether `addLine` cut the last line.
  text.tails.len > 0 and text.tails[^1].firstRow == text.rows - 1

proc buildBufferStrCapped*(
    lines: seq[string], startLine, endLine, maxLineLen: int
): tuple[str: string, tails: seq[ColorSegment]] =
  ## Join `lines[startLine..endLine]`, each ending with its `\n` (the last
  ## too, so a lexer reads a chunk's last line as it does in a full parse, not
  ## at the end of input) and cut at `maxLineLen` (see `addLine`). Tail
  ## rows are 0-based relative to `startLine`, matching how
  ## `initHighlightIncrementalFromStr` maps every other row.
  let rangeEnd = min(endLine, lines.high)
  # Upper bound on a capped line's byte contribution (maxLineLen runes <=
  # maxLineLen*4 UTF-8 bytes); summing full lengths would reserve O(full line)
  # for a huge truncated line. newStringOfCap only takes a hint, so an upper
  # bound is fine. Saturate the *4 so an absurdly large cap can't overflow to a
  # negative capacity.
  let capBytesHint =
    if maxLineLen <= 0 or maxLineLen > high(int) div 4:
      high(int)
    else:
      maxLineLen * 4
  var totalLen = 0
  for i in startLine .. rangeEnd:
    let contrib = min(lines[i].len, capBytesHint)
    totalLen += contrib + 1 # '\n'
  var text = CappedText(str: newStringOfCap(totalLen))
  for i in startLine .. rangeEnd:
    text.addLine(lines[i], maxLineLen)
  text.str.spaceNuls()
  (move text.str, move text.tails)

proc isCut(line: string, maxLineLen: int): bool =
  ## Whether `addLine` cuts `line`.
  maxLineLen > 0 and line.len > maxLineLen and
    line.charSubStr(0, maxLineLen).len < line.len

proc parseLines(
    getLine: proc(i: int): string,
    first, last: int,
    initialState: TokenizerState,
    reservedWords: seq[ReservedWord],
    language: SourceLanguage,
    maxLineLen: int,
    colors: bool,
    chunk, budget: int,
    maxRead = int.high,
): tuple[segments: seq[ColorSegment], lineStates: seq[TokenizerState], cost: int] =
  ## Parse from line `first`, entered in `initialState`, up to `last` or until
  ## `budget` is spent (0 = unlimited), one line at least: `lineStates` has one
  ## state per line parsed. Up to `chunk` lines are lexed in one go, and one the
  ## cap cuts on its own, as the line below starts from what all of it leaves
  ## open. A line costs 1, and a cut one also what is read of it for that (see
  ## `stateAfterCutLine`), at most about `maxRead` bytes in all. Matter reads no
  ## line past the cap.
  let cuts = initialState.backend == hbBuiltin
  var
    row = first
    state = initialState
    readable = maxRead

  template parse(lines: seq[string]) =
    let
      (text, tails) = buildBufferStrCapped(lines, 0, lines.high, maxLineLen)
      made = initHighlightIncrementalFromStr(
        text, row, row + lines.high, state, reservedWords, language, tails, colors
      )
    result.segments.add made.segments
    result.lineStates.add made.lineStates

  while row <= last and (budget <= 0 or result.cost < budget):
    var
      lines: seq[string]
      cutLine: seq[string] # None or one, below `lines`.
    while cutLine.len == 0 and lines.len < chunk and row + lines.len <= last and
        (budget <= 0 or result.cost < budget):
      var line = getLine(row + lines.len)
      inc result.cost
      if cuts and line.isCut(maxLineLen):
        cutLine.add move line
      else:
        lines.add move line
    if lines.len > 0:
      parse(lines)
      row += lines.len
      state = result.lineStates[^1]
    if cutLine.len > 0:
      if colors:
        parse(cutLine)
        result.lineStates.setLen(result.lineStates.len - 1)
      var head = cutLine[0].charSubStr(0, maxLineLen) & '\n'
      head.spaceNuls()
      let (ended, read) =
        stateAfterCutLine(cutLine[0], head, row, state, language, readable)
      readable = max(0, readable - read)
      result.cost += read div StateBytesPerLine
      inc row
      state = ended
      state.cut = true
      result.lineStates.add state

proc initHighlightIncremental*(
    lines: seq[string],
    startLine: int,
    endLine: int,
    initialState: TokenizerState,
    reservedWords: seq[ReservedWord],
    language: SourceLanguage,
    maxLineLen: int = 0,
    maxRead = int.high,
): tuple[segments: seq[ColorSegment], lineStates: seq[TokenizerState]] =
  ## Parse lines[startLine..endLine] and produce color segments with matching
  ## row numbers. `lines` must contain entries at indices startLine..endLine.
  ## `maxLineLen` caps the colors of each line, and `maxRead` what is read past
  ## that (see `parseLines`).
  if language == SourceLanguage.langNone or lines.len == 0:
    return (segments: @[], lineStates: @[])
  let parsed = parseLines(
    proc(i: int): string =
      lines[i],
    startLine,
    min(endLine, lines.high),
    initialState,
    reservedWords,
    language,
    maxLineLen,
    colors = true,
    chunk = int.high,
    budget = 0,
    maxRead = maxRead,
  )
  (parsed.segments, parsed.lineStates)

proc parseLineStates*(
    getLine: proc(i: int): string,
    first, last: int,
    initialState: TokenizerState,
    language: SourceLanguage,
    maxLineLen: int,
    budget = 0,
): tuple[states: seq[TokenizerState], cost: int] =
  ## The tokenizer state at the end of each of the rows from `first`, entered in
  ## `initialState`, up to `last` or until `budget` is spent, and what they cost
  ## of it (see `parseLines`). Read `ChunkSize` lines at a time, so that an exact
  ## state is never further up than that.
  if language == SourceLanguage.langNone:
    return
  let parsed = parseLines(
    getLine,
    first,
    last,
    initialState,
    @[],
    language,
    maxLineLen,
    colors = false,
    chunk = ChunkSize,
    budget = budget,
  )
  (parsed.lineStates, parsed.cost)

proc resumePoint*(
    incrHighlight: IncrementalHighlight, line, reach, settled: int
): Option[tuple[line: int, state: TokenizerState]] =
  ## Where the builtin tokenizer can start and read `line` as a full parse
  ## does, with the state to start from: the nearest line at most `reach` above
  ## `line` whose cached entering state is among the first `settled`, the ones
  ## up to date, and exact, or line 0 (start fresh there). None when there is
  ## no such line. The state may be one inside a token begun further up.
  for start in countdown(line, max(0, line - reach)):
    if start == 0:
      return some((0, TokenizerState()))
    if start - 1 < settled:
      let s = incrHighlight.lineStates[start - 1]
      if s.backend == hbBuiltin and not s.inexact:
        return some((start, s))

type ColorRun* = object ## The colors of consecutive rows, made together.
  firstRow*, lastRow*: int
  colors*: Highlight

const
  ColorRunRows* = 50 ## Rows a `colorRun` makes at most.
  ColorRunBytes = 32 * 1024
    ## Text past which a `colorRun` takes no more rows: long lines, of which a
    ## screen shows few. It takes as much as it read above them if that is more.

proc colorRun*(
    incrHighlight: IncrementalHighlight,
    line, lineCount, settled: int,
    addRow: proc(text: var CappedText, row: int),
    reservedWords: seq[ReservedWord],
    language: SourceLanguage,
): ColorRun =
  ## The colors a full parse gives the rows from `line` on, for a screen's
  ## worth of them, from the states cached at the ends of lines. `line` must be
  ## among the first `settled`, whose states are up to date; the rows after it
  ## come out right whatever their states are, as the text alone decides them.
  ## Not so below a line the cap cut, where the run ends: what is past the cap
  ## decides there, which only the state tells. `addRow` adds a row's line.
  var
    start = line
    stop = min(lineCount, line + ColorRunRows)
    state: TokenizerState
  if incrHighlight.backend == hbBuiltin:
    (start, state) = incrHighlight.resumePoint(line, line, line).get
  else:
    # Its states are exact at every line.
    state = incrHighlight.cachedTokenizerState(line, language)
    when defined(moe.matter) or defined(features.moe.matter):
      if state.backend == hbMatter:
        # A re-parse that retried after a failure starts below a state that
        # still says failed; the line's own state tells what it did.
        let failed = incrHighlight.lineStates[line].matterState.failed
        state.matterState.failed = failed
        # Whether a line failed is not up to its text but to the parse, so the
        # run ends where that changes or is not known yet.
        for row in line + 1 ..< stop:
          if row >= settled or incrHighlight.lineStates[row].matterState.failed != failed:
            stop = row
            break

  var text: CappedText
  for row in start .. line - 1:
    text.addRow(row)
  let above = text.str.len
  # The next run reads the rows above again, so few rows must not cost many.
  let enough = max(ColorRunBytes, above)
  var last = line
  text.addRow(line)
  # No row above `line` is cut: the state past one is exact.
  while last + 1 < stop and text.str.len - above < enough and
      not (incrHighlight.backend == hbBuiltin and text.endsCut):
    inc last
    text.addRow(last)
  text.str.spaceNuls()

  var made = initHighlightIncrementalFromStr(
    text.str,
    start,
    last,
    state,
    reservedWords,
    language,
    text.tails,
    timed = false, # The parse told which lines fail.
  )
  template segments(): untyped =
    made.segments

  if start < line:
    let (first, _) = segments.rowWindow(line, last)
    segments = segments[first .. ^1]
  ColorRun(firstRow: line, lastRow: last, colors: Highlight(colorSegments: segments))

proc advanceParse*(
    incrHighlight: IncrementalHighlight,
    lineCount: int,
    getLine: proc(i: int): string,
    language: SourceLanguage,
    maxLineLen: int,
    budgetLines: int,
    parsedLines: var int,
): bool =
  ## Parse on from the settled lines, whether a write or the load left the rest
  ## to do, until every line is settled. `budgetLines` bounds the work of a
  ## call (chunks are atomic, so one may slightly exceed it); `<= 0` is no
  ## bound. Returns true while lines are left; call again to go on.
  ## `parsedLines` receives what the lines parsed cost (see `parseLines`).
  parsedLines = 0
  if language == SourceLanguage.langNone:
    return false
  incrHighlight.followLineCount(lineCount)
  template states(): untyped =
    incrHighlight.lineStates

  template reuse(): untyped =
    incrHighlight.reuse

  if reuse.a <= reuse.b and incrHighlight.moved != 0:
    states.moveLines(reuse.a - incrHighlight.moved, incrHighlight.moved)
  incrHighlight.moved = 0

  while incrHighlight.settled < lineCount and
      (budgetLines <= 0 or parsedLines < budgetLines):
    # Back to a state a parse may start from. The rows on the way are parsed
    # again, so they are not settled.
    var first = incrHighlight.settled
    while first > 0 and states[first - 1].inexact:
      dec first
    incrHighlight.settled = first
    if reuse.a > reuse.b:
      states.setLen(first)

    var last = min(first + ChunkSize - 1, lineCount - 1)
    # End where there is an exact state to meet, if there is one.
    for row in countdown(min(last, reuse.b), max(first, reuse.a)):
      if not states[row].inexact:
        last = row
        break

    var entering = incrHighlight.cachedTokenizerState(first, language)
    when defined(moe.matter) or defined(features.moe.matter):
      if incrHighlight.retryFailed and entering.backend == hbMatter:
        entering.matterState.failed = false
    incrHighlight.retryFailed = false

    let (made, cost) =
      parseLineStates(getLine, first, last, entering, language, maxLineLen, ChunkSize)
    parsedLines += cost
    # Lines that cost much end it sooner.
    last = first + made.high
    let met = last in reuse and not states[last].inexact and made[^1] == states[last]
    for i, state in made:
      if first + i < states.len:
        states[first + i] = state
      else:
        states.add state

    if met:
      incrHighlight.settled = reuse.b + 1
      reuse = 0 .. -1
    else:
      incrHighlight.settled = last + 1
      # The states above are of another parse than those below.
      reuse.a = max(reuse.a, incrHighlight.settled)

  if incrHighlight.settled >= lineCount:
    states.setLen(lineCount)
  incrHighlight.settled < lineCount

var
  filetypeExtensions: Table[string, SourceLanguage]
    ## `[Filetype.Extension]`: extension without the dot -> language.
  installedFiletypeExtensions: Table[string, string]
    ## The names `filetypeExtensions` was built from.

proc setFiletypeExtensions*(extensions: Table[string, string]) =
  ## Install `[Filetype.Extension]`: extension -> filetype name, or `none` for
  ## plain text. Unknown names are skipped.
  if extensions == installedFiletypeExtensions:
    return
  installedFiletypeExtensions = extensions
  filetypeExtensions.clear()
  for ext, name in extensions:
    if cmpIgnoreStyle(name, NoFiletype) == 0:
      filetypeExtensions[ext] = SourceLanguage.langNone
    else:
      let language = getSourceLanguage(name)
      if language != SourceLanguage.langNone:
        filetypeExtensions[ext] = language

proc detectLanguage*(filename: string): SourceLanguage =
  # Check basename (takes precedence over the extension)
  let basename = filename.extractFilename
  case basename
  of "COMMIT_EDITMSG":
    return SourceLanguage.langCommitEditMsg
  of "git-rebase-todo":
    return SourceLanguage.langGitRebaseTodo
  of ".gitignore":
    return SourceLanguage.langGitignore
  of "nimble.lock":
    return SourceLanguage.langJson
  of "hyprland.conf", "hyprlock.conf", "hypridle.conf", "hyprpaper.conf",
      "hyprsunset.conf", "hyprlauncher.conf", "hyprtoolkit.conf", "hyprqt6engine.conf",
      "xdph.conf":
    return SourceLanguage.langHyprland
  of "application-style.conf":
    # hyprland-qt-support's config. The name is generic, so only under hypr/.
    let dir =
      try:
        filename.absolutePath.normalizedPath.parentDir
      except OSError:
        # The current directory is gone.
        filename.normalizedPath.parentDir
    if dir.lastPathPart == "hypr":
      return SourceLanguage.langHyprland
  of ".bashrc", ".bash_profile", "bash_profile", ".bash_login", ".bash_logout",
      ".bash_aliases", ".profile":
    return SourceLanguage.langBash
  of ".zshrc", ".zprofile", "zprofile", ".zshenv", ".zlogin", ".zlogout":
    return SourceLanguage.langZsh
  of ".exrc", "_exrc":
    return SourceLanguage.langVim
  else:
    # Check for Dockerfile variants (Dockerfile, Dockerfile.prod, etc.)
    if basename.startsWith("Dockerfile"):
      return SourceLanguage.langDockerfile

  # Otherwise, determine the language by the file extension (case-sensitive),
  # the user's mapping first as in Neovim's `vim.filetype.add`.
  let ext = filename.splitFile.ext
  if ext.len > 1:
    filetypeExtensions.withValue(ext[1 ..^ 1], language):
      return language[]
  case ext
  of ".astro":
    return SourceLanguage.langAstro
  of ".c", ".dox", ".h", ".i":
    return SourceLanguage.langC
  of ".C", ".CPP", ".H", ".HPP", ".c++", ".cc", ".cp", ".cpp", ".cxx", ".h++", ".hh",
      ".hp", ".hpp", ".hxx", ".ii", ".tcc":
    return SourceLanguage.langCpp
  of ".cs":
    return SourceLanguage.langCsharp
  of ".css":
    return SourceLanguage.langCss
  of ".dockerfile":
    return SourceLanguage.langDockerfile
  of ".go":
    return SourceLanguage.langGo
  of ".cabal", ".hs":
    return SourceLanguage.langHaskell
  of ".html":
    return SourceLanguage.langHtml
  of ".java":
    return SourceLanguage.langJava
  of ".js":
    return SourceLanguage.langJavaScript
  of ".jsx":
    return SourceLanguage.langJsx
  of ".ts":
    return SourceLanguage.langTypeScript
  of ".tsx":
    return SourceLanguage.langTsx
  of ".markdown", ".md", ".Rmd", ".rmd":
    return SourceLanguage.langMarkdown
  of ".nim", ".nimble", ".nims":
    return SourceLanguage.langNim
  of ".py", ".pyw", ".pyx":
    return SourceLanguage.langPython
  of ".rs":
    return SourceLanguage.langRust
  of ".scss":
    return SourceLanguage.langScss
  of ".bash", ".sh":
    return SourceLanguage.langBash
  of ".fish":
    return SourceLanguage.langFish
  of ".zsh", ".zshrc", ".zshenv", ".zlogin", ".zlogout", ".zprofile":
    return SourceLanguage.langZsh
  of ".tcl", ".tk", ".itcl", ".itk":
    return SourceLanguage.langTcl
  of ".toml":
    return SourceLanguage.langToml
  of ".cff", ".yaml", ".yml":
    return SourceLanguage.langYaml
  of ".json":
    return SourceLanguage.langJson
  of ".jsonc":
    return SourceLanguage.langJsonc
  of ".tex", ".sty", ".cls", ".ltx", ".dtx":
    return SourceLanguage.langLatex
  of ".lisp", ".lsp", ".cl", ".el", ".scm", ".ss", ".rkt", ".asd", ".fasl":
    return SourceLanguage.langLisp
  of ".log":
    return SourceLanguage.langLog
  of ".lua", ".luau", ".rockspec":
    return SourceLanguage.langLua
  of ".hl":
    return SourceLanguage.langHyprland
  of ".vim":
    return SourceLanguage.langVim
  of ".xml", ".svg", ".xsd", ".xsl", ".xslt", ".rss", ".atom", ".plist":
    return SourceLanguage.langXml
  else:
    # Vim's `*vimrc*` (`.vimrc.local`), but not a compressed file (`g:ft_ignore_pat`)
    const compressed = [".Z", ".gz", ".bz2", ".zip", ".tgz"]
    if "vimrc" in basename and ext notin compressed:
      return SourceLanguage.langVim
    return SourceLanguage.langNone

# LSP Semantic Tokens Support

proc semanticTokenTypeToColor*(
    typeName: string, modifiers: seq[string] = @[]
): EditorColorPairIndex =
  ## Convert semantic token type name to EditorColorPairIndex.
  ## Supports both LSP standard types and rust-analyzer specific types.
  ##
  ## Standard LSP token types (LSP 3.16+):
  ##   namespace, type, class, enum, interface, struct, typeParameter,
  ##   parameter, variable, property, enumMember, event, function,
  ##   method, macro, keyword, modifier, comment, string, number,
  ##   regexp, operator, decorator
  ##
  ## Rust-analyzer specific types:
  ##   lifetime, attribute, derive, union, typeAlias, builtinType,
  ##   selfKeyword, selfTypeKeyword, formatSpecifier, escapeSequence,
  ##   label, generic, constParameter, unresolvedReference, punctuation,
  ##   angle, arithmetic, bitwise, brace, bracket, colon, comma,
  ##   comparison, dot, logical, macroBang, parenthesis, semicolon,
  ##   attributeBracket, builtinAttribute, deriveHelper, toolModule,
  ##   invalidEscapeSequence

  # Check for deprecated modifier first (can affect any type)
  # Deprecated items typically use a strike-through style but we return
  # the base color here - style handling should be done separately

  case typeName
  # Standard LSP token types
  of "namespace":
    EditorColorPairIndex.namespace
  of "type":
    EditorColorPairIndex.typeName
  of "class":
    EditorColorPairIndex.className
  of "enum":
    EditorColorPairIndex.enumName
  of "interface":
    EditorColorPairIndex.interfaceName
  of "struct":
    EditorColorPairIndex.typeName
  of "typeParameter":
    EditorColorPairIndex.typeParameter
  of "parameter":
    EditorColorPairIndex.parameter
  of "variable":
    # Check for specific modifiers
    if "readonly" in modifiers or "static" in modifiers:
      EditorColorPairIndex.constParameter
    else:
      EditorColorPairIndex.variable
  of "property":
    EditorColorPairIndex.property
  of "enumMember":
    EditorColorPairIndex.enumMember
  of "event":
    EditorColorPairIndex.event
  of "function":
    EditorColorPairIndex.function
  of "method":
    EditorColorPairIndex.`method`
  of "macro":
    EditorColorPairIndex.`macro`
  of "keyword":
    EditorColorPairIndex.keyword
  of "modifier":
    EditorColorPairIndex.keyword
  of "comment":
    EditorColorPairIndex.comment
  of "string":
    EditorColorPairIndex.lspString
  of "number":
    EditorColorPairIndex.decNumber
  of "regexp":
    EditorColorPairIndex.regexp
  of "operator":
    EditorColorPairIndex.operator
  of "decorator":
    EditorColorPairIndex.decorator

  # Rust-analyzer specific token types
  of "lifetime":
    EditorColorPairIndex.lifetime
  of "attribute":
    EditorColorPairIndex.attribute
  of "derive":
    EditorColorPairIndex.derive
  of "union":
    EditorColorPairIndex.union
  of "typeAlias":
    EditorColorPairIndex.typeAlias
  of "builtinType":
    EditorColorPairIndex.builtinType
  of "selfKeyword":
    EditorColorPairIndex.selfKeyword
  of "selfTypeKeyword":
    EditorColorPairIndex.selfTypeKeyword
  of "formatSpecifier":
    EditorColorPairIndex.formatSpecifier
  of "escapeSequence":
    EditorColorPairIndex.escapeSequence
  of "invalidEscapeSequence":
    EditorColorPairIndex.invalidEscapeSequence
  of "label":
    EditorColorPairIndex.label
  of "generic":
    EditorColorPairIndex.generic
  of "constParameter":
    EditorColorPairIndex.constParameter
  of "unresolvedReference":
    EditorColorPairIndex.unresolvedReference
  of "punctuation":
    EditorColorPairIndex.punctuation
  of "angle":
    EditorColorPairIndex.angle
  of "arithmetic":
    EditorColorPairIndex.arithmetic
  of "bitwise":
    EditorColorPairIndex.bitwise
  of "brace":
    EditorColorPairIndex.brace
  of "bracket":
    EditorColorPairIndex.bracket
  of "colon":
    EditorColorPairIndex.colon
  of "comma":
    EditorColorPairIndex.comma
  of "comparison":
    EditorColorPairIndex.comparison
  of "dot":
    EditorColorPairIndex.dot
  of "logical":
    EditorColorPairIndex.logical
  of "macroBang":
    EditorColorPairIndex.macroBang
  of "parenthesis":
    EditorColorPairIndex.parenthesis
  of "semicolon":
    EditorColorPairIndex.semicolon
  of "attributeBracket":
    EditorColorPairIndex.attributeBracket
  of "builtinAttribute":
    EditorColorPairIndex.builtinAttribute
  of "deriveHelper":
    EditorColorPairIndex.deriveHelper
  of "toolModule":
    EditorColorPairIndex.toolModule
  else:
    # Unknown token type - use default
    EditorColorPairIndex.default

proc buildSemanticTypeColorTable*(
    legend: SemanticTokensLegend
): SemanticTypeColorTable =
  result = SemanticTypeColorTable(legend: legend)
  result.baseColors = newSeq[EditorColorPairIndex](legend.tokenTypes.len)
  for i, name in legend.tokenTypes:
    result.baseColors[i] = semanticTokenTypeToColor(name, @[])

proc semanticModifierStyle(modifiers: seq[string]): set[StyleModifier] =
  ## Map LSP standard token modifiers to celina text-attribute set. Only the
  ## text-attribute modifiers are honoured here; `readonly`/`static` shifts
  ## the base colour instead (see `semanticTokenTypeToColor`).
  for m in modifiers:
    case m
    of "deprecated":
      result.incl StyleModifier.Crossed
    of "abstract":
      result.incl StyleModifier.Italic
    of "definition", "declaration":
      result.incl StyleModifier.Bold
    else:
      discard

proc resolveTokenColor*(
    tab: SemanticTypeColorTable, tokenType: int, modBitmask: int
): tuple[color: EditorColorPairIndex, style: set[StyleModifier]] {.inline.} =
  ## Resolve `(colour, style)` from `(tokenType, modBitmask)`, lazily decoding
  ## modifier names on the first sighting of each unique combination.
  if tokenType < 0 or tokenType >= tab.baseColors.len:
    return (EditorColorPairIndex.default, {})
  # Zero-modifier fast path. Callers must pre-filter negatives (a negative
  # bitmask is a spec violation; applySemanticTokens rejects the whole
  # response). Defensive fallback for direct callers of this API: bail to
  # default rather than folding into base colour or poisoning the cache via
  # `.uint32` sign-extension.
  if modBitmask == 0:
    return (tab.baseColors[tokenType], {})
  if modBitmask < 0:
    return (EditorColorPairIndex.default, {})
  let key = (uint64(tokenType) shl 32) or uint64(uint32(modBitmask))
  if key in tab.resolved:
    return tab.resolved[key]
  # First hit for this (type, mods) pair; decode names and cache.
  var mods: seq[string]
  var m = modBitmask
  var idx = 0
  while m != 0 and idx < tab.legend.tokenModifiers.len:
    if (m and 1) != 0:
      mods.add(tab.legend.tokenModifiers[idx])
    m = m shr 1
    inc idx
  let entry = (
    color: semanticTokenTypeToColor(tab.legend.tokenTypes[tokenType], mods),
    style: semanticModifierStyle(mods),
  )
  tab.resolved[key] = entry
  return entry

type
  LineRuneCountFn* = proc(row: int): int {.gcsafe, raises: [].}
    ## Row -> rune count callback used by `applySemanticTokens` for multi-line
    ## token splitting. Return the number of Unicode characters (runes) on
    ## `row`, or `-1` if `row` is out of buffer bounds (signals the splitter
    ## to stop advancing). Must be pure and non-raising.

  LineTextFn* = proc(row: int): string {.gcsafe, raises: [].}
    ## Row -> line text callback used by `applySemanticTokens` to convert
    ## LSP UTF-16 code-unit positions into rune indices. Return "" when
    ## `row` is out of buffer bounds (OOB detection stays with
    ## `LineRuneCountFn`); callers with only ASCII content can omit this
    ## callback to skip the per-token conversion pass. Must be pure and
    ## non-raising.

proc deleteRowsInRange(
    overlay: var Table[int, SemanticOverlayLine], firstRow, lastRow: int
): tuple[deleted: int, outside: int] =
  ## Delete overlay rows in `[firstRow, lastRow]`. Iterates the range rather
  ## than the whole key-set: viewport-sized range applies (~60 rows) stay
  ## cheap even when the overlay covers thousands of populated rows.
  let beforeLen = overlay.len
  for row in firstRow .. lastRow:
    if overlay.hasKey(row):
      overlay.del(row)
  result.deleted = beforeLen - overlay.len
  result.outside = overlay.len

proc addOverlayToken(
    overlay: var Table[int, SemanticOverlayLine],
    row, col, length: int,
    color: EditorColorPairIndex,
    modifiers: set[StyleModifier] = {},
) =
  ## Insert a token into `overlay[row].tokens` while preserving the
  ## sorted-AND-disjoint invariant `SemanticOverlayLine` documents. The
  ## multi-line splitter's per-row unroll can collide with later single-line
  ## tokens on the same row; the new token wins over every overlapping prior,
  ## but each overlapping prior keeps its own head (up to `col`) and tail
  ## (past `col + length`) as separate segments so colours don't leak.
  let tokStyle = Style(
    fg: ColorValue(kind: Default), bg: ColorValue(kind: Default), modifiers: modifiers
  )
  let newTok = SemanticOverlayToken(
    firstColumn: col, length: length, color: color, style: tokStyle
  )
  if not overlay.hasKey(row):
    overlay[row] = SemanticOverlayLine(tokens: @[newTok])
    return

  let prior = overlay[row].tokens
  # Drop once the row is at `MaxSemanticTokensPerRow`. Bounds slow-path cost.
  if prior.len >= MaxSemanticTokensPerRow:
    return
  # Fast path: LSP delta encoding is monotonically increasing per row, so most
  # additions land past the last token with no overlap. Skip the rebuild.
  if prior.len == 0 or prior[^1].firstColumn + prior[^1].length <= col:
    overlay[row].tokens.add(newTok)
    return

  # Slow path: rebuild the row. A back-walk cannot correctly handle the case
  # where an inner prior (e.g. a single-line token nested inside a multi-line
  # wrap's carved-out tail) extends past `newEnd` at the same time as a
  # further-right prior — the tail's colour must come from the inner prior at
  # position `newEnd`, not from the outermost prior that gets walked first.
  let newEnd = col + length
  var newTokens: seq[SemanticOverlayToken] = @[]
  var inserted = false
  for t in prior:
    let tEnd = t.firstColumn + t.length
    if tEnd <= col:
      # Entirely before the new token; keep intact.
      newTokens.add(t)
      continue
    if t.firstColumn >= newEnd:
      # Entirely past the new token; keep intact, insert new token before it.
      if not inserted:
        newTokens.add(newTok)
        inserted = true
      newTokens.add(t)
      continue
    # Overlaps: split into head (kept), overlap (replaced), tail (kept).
    if t.firstColumn < col:
      newTokens.add(
        SemanticOverlayToken(
          firstColumn: t.firstColumn,
          length: col - t.firstColumn,
          color: t.color,
          style: t.style,
        )
      )
    if not inserted:
      newTokens.add(newTok)
      inserted = true
    if tEnd > newEnd:
      newTokens.add(
        SemanticOverlayToken(
          firstColumn: newEnd, length: tEnd - newEnd, color: t.color, style: t.style
        )
      )
  if not inserted:
    newTokens.add(newTok)
  overlay[row].tokens = newTokens

proc semanticMoveAcross*(h: Highlight, edit: SpanEdit) =
  ## Move overlay tokens across `edit`; drop tokens it cuts into.
  if h.isNil or h.semantic.len == 0:
    return
  var head, tail: seq[SemanticOverlayToken]
  h.semantic.withValue(edit.start.line, line):
    for tok in line.tokens:
      if tok.firstColumn + tok.length <= edit.start.column:
        head.add tok
  h.semantic.withValue(edit.oldEnd.line, line):
    for tok in line.tokens:
      if tok.firstColumn >= edit.oldEnd.column:
        var moved = tok
        moved.firstColumn += edit.newEnd.column - edit.oldEnd.column
        tail.add moved
  let rowDelta = edit.newEnd.line - edit.oldEnd.line
  if edit.oldEnd.line != edit.start.line or rowDelta != 0:
    var moved = initTable[int, SemanticOverlayLine]()
    for row, line in h.semantic.pairs:
      if row < edit.start.line:
        moved[row] = line
      elif row > edit.oldEnd.line:
        moved[row + rowDelta] = line
    h.semantic = moved
  template put(row: int, kept: seq[SemanticOverlayToken]) =
    if kept.len > 0:
      h.semantic[row] = SemanticOverlayLine(tokens: kept)
    else:
      h.semantic.del(row)

  if edit.newEnd.line == edit.start.line:
    head.add tail
    put(edit.start.line, head)
  else:
    put(edit.start.line, head)
    put(edit.newEnd.line, tail)

proc semanticMoveAcross*(h: Highlight, edits: openArray[SpanEdit]) =
  ## Move overlay tokens across `edits`, dropping the tokens they cut into;
  ## one pass when the edits go top down.
  if h.isNil or h.semantic.len == 0:
    return
  if edits.len <= 1 or not edits.goesTopDown:
    for edit in edits:
      h.semanticMoveAcross(edit)
    return

  var src = newSeqOfCap[(int, SemanticOverlayLine)](h.semantic.len)
  for row, line in h.semantic.mpairs:
    src.add (row, move line)
  src.sort(
    proc(a, b: (int, SemanticOverlayLine)): int =
      cmp(a[0], b[0])
  )
  var
    kept = newSeqOfCap[(int, SemanticOverlayLine)](src.len)
    next = 0 # First line of `src` not yet passed
    shift = 0 # Rows the edits so far added

  template take(row: int, into: var seq[SemanticOverlayToken]) =
    ## Take out the tokens on `row` as the edits so far left it.
    if kept.len > 0 and kept[^1][0] == row:
      into = move kept[^1][1].tokens
      kept.setLen(kept.len - 1)
    elif next < src.len and src[next][0] + shift == row:
      into = move src[next][1].tokens
      inc next

  template put(row: int, left: seq[SemanticOverlayToken]) =
    if left.len > 0:
      kept.add (row, SemanticOverlayLine(tokens: left))

  for edit in edits:
    while next < src.len and src[next][0] + shift < edit.start.line:
      kept.add (src[next][0] + shift, move src[next][1])
      inc next
    var head, tail, onStart, onEnd: seq[SemanticOverlayToken]
    take(edit.start.line, onStart)
    for tok in onStart:
      if tok.firstColumn + tok.length <= edit.start.column:
        head.add tok
    if edit.oldEnd.line == edit.start.line:
      onEnd = onStart
    else:
      # The rows between go with the text they held.
      while next < src.len and src[next][0] + shift < edit.oldEnd.line:
        inc next
      take(edit.oldEnd.line, onEnd)
    for tok in onEnd:
      if tok.firstColumn >= edit.oldEnd.column:
        var moved = tok
        moved.firstColumn += edit.newEnd.column - edit.oldEnd.column
        tail.add moved
    shift += edit.newEnd.line - edit.oldEnd.line
    if edit.newEnd.line == edit.start.line:
      head.add tail
      put(edit.start.line, head)
    else:
      put(edit.start.line, head)
      put(edit.newEnd.line, tail)
  while next < src.len:
    kept.add (src[next][0] + shift, move src[next][1])
    inc next

  var moved = initTable[int, SemanticOverlayLine](kept.len)
  for i in 0 ..< kept.len:
    moved[kept[i][0]] = move kept[i][1]
  h.semantic = moved

proc applySemanticTokens*(
    highlight: Highlight,
    resp: JsonNode,
    colorTab: SemanticTypeColorTable,
    contentVersion: int,
    getLineRuneCount: LineRuneCountFn = nil,
    updateFirstRow: int = -1,
    updateLastRow: int = -1,
    getLineText: LineTextFn = nil,
): SemanticApplyOutcome =
  ## Build a semantic overlay from an LSP `textDocument/semanticTokens` response
  ## and swap it into `highlight.semantic`. Never touches `colorSegments`.
  ##
  ## `updateFirstRow`/`updateLastRow`: when non-negative, the response is
  ## treated as authoritative over that inclusive row range only; entries on
  ## rows outside the range are preserved from prior responses. Use for
  ## `semanticTokens/range` replies. Leave at `-1` for a full-document reply
  ## (full replace).
  if resp.isNil or resp.kind != JObject or not resp.hasKey("data"):
    return saoRejectedMalformed
  let dataNode = resp["data"]
  if dataNode.kind != JArray:
    return saoRejectedMalformed

  # Range apply requires BOTH bounds set; a partial pair (one -1, one >=0)
  # is a caller bug that used to be silently treated as full-doc replace.
  # An inverted range (first > last) is likewise a caller bug — it would
  # silently no-op (empty Nim slice iteration + filter-none merge) and the
  # caller would stamp the cache as valid.
  if (updateFirstRow < 0) != (updateLastRow < 0):
    return saoRejectedMalformed
  if updateFirstRow >= 0 and updateFirstRow > updateLastRow:
    return saoRejectedMalformed

  # No legend means we cannot trust ANY server assertion for this stream,
  # including "empty" replies. Check BEFORE the mod-5/cap branches so the
  # actionable "legend not yet available" outcome is not shadowed by a
  # simultaneously malformed-length response.
  if colorTab.baseColors.len == 0:
    return saoRejectedNoLegend

  let dataLen = dataNode.len
  if dataLen mod 5 != 0:
    return saoRejectedMalformed
  if dataLen > MaxSemanticTokens * 5:
    return saoRejectedCap
  # Deferred legend-swap: a server dynamically re-registered with a different
  # legend invalidates every existing overlay entry (their stored colour was
  # resolved against the prior legend). Compute the intent up front but only
  # apply it AFTER parsing succeeds, so a mid-parse malformed byte does not
  # wipe the prior overlay across the whole buffer.
  # Only fire on a real legend change (both sides non-empty).
  let needsLegendWipe =
    highlight.semantic.len > 0 and colorTab.legend.tokenTypes.len > 0 and
    highlight.semanticLegend.tokenTypes.len > 0 and
    highlight.semanticLegend != colorTab.legend
  if dataLen == 0:
    # Empty range reply = "no tokens in this range"; clear just that range.
    if needsLegendWipe:
      highlight.semantic.clear()
      highlight.semanticContentVersion = -1
    highlight.semanticLegend = colorTab.legend
    if updateFirstRow >= 0 and updateLastRow >= 0:
      discard deleteRowsInRange(highlight.semantic, updateFirstRow, updateLastRow)
      # Range reply: rows outside the range retain their prior stamp, so
      # advance semanticContentVersion only when the overlay is empty (no
      # older rows survive to be mis-labelled as fresh).
      if highlight.semantic.len == 0:
        highlight.semanticContentVersion = contentVersion
    else:
      # Full-doc empty reply = "no tokens in this document" per LSP spec.
      # Clearing the whole overlay honours that; the earlier design that
      # preserved it left ghost tokens visible after config changes /
      # semantic-tokens teardown.
      highlight.semantic.clear()
      highlight.semanticContentVersion = contentVersion
    return saoDone

  var overlay = initTable[int, SemanticOverlayLine]()
  var currentLine = 0
  var currentChar = 0
  var i = 0
  # Per-row memoization for `getLineText`. Clustered tokens (dozens per row is
  # typical) would otherwise fetch and re-walk the same line's text once per
  # token; cache it across adjacent tokens on the same row.
  var cachedTextRow = -1
  var cachedText = ""

  while i < dataLen:
    # Non-JInt entries would getInt-fallthrough to 0 and corrupt the delta
    # chain silently.
    if dataNode[i].kind != JInt or dataNode[i + 1].kind != JInt or
        dataNode[i + 2].kind != JInt or dataNode[i + 3].kind != JInt or
        dataNode[i + 4].kind != JInt:
      return saoRejectedMalformed
    let deltaLine = dataNode[i].getInt
    let deltaStart = dataNode[i + 1].getInt
    let length = dataNode[i + 2].getInt
    let tokenType = dataNode[i + 3].getInt
    let tokenModifiers = dataNode[i + 4].getInt
    i += 5

    # LSP spec: deltaLine/deltaStart/length/tokenModifiers are uinteger. A
    # negative from a buggy server would silently corrupt the delta chain or
    # poison the (type,mods) cache; reject the whole response so the caller
    # can retry cleanly instead of painting a scrambled overlay. Also reject
    # tokenModifiers above uint32 so the (type<<32)|mods cache key cannot
    # silently collide (LSP spec caps at uint32; would need >=33 modifiers
    # in a legend, but the truncation would be silent).
    if deltaLine < 0 or deltaStart < 0 or length < 0 or tokenModifiers < 0 or
        deltaLine > int(high(uint32)) or deltaStart > int(high(uint32)) or
        length > int(high(uint32)) or tokenModifiers > int(high(uint32)):
      return saoRejectedMalformed

    if deltaLine > 0:
      currentLine += deltaLine
      currentChar = deltaStart
    else:
      currentChar += deltaStart

    if length <= 0 or currentLine < 0 or currentChar < 0:
      continue
    # Range-scoped reply: `deltaLine` is monotonically non-negative per LSP
    # spec, so once `currentLine` passes `updateLastRow` no later token can
    # land inside the range. Break early to skip utf16 conversion +
    # resolveTokenColor + addOverlayToken for the tail.
    if updateLastRow >= 0 and currentLine > updateLastRow:
      break
    let (color, style) = resolveTokenColor(colorTab, tokenType, tokenModifiers)
    if color == EditorColorPairIndex.default and style == {}:
      continue

    # LSP positions are UTF-16 code units by default (positionEncoding); the
    # overlay stores rune indices. Convert per-row so wrap rows with non-BMP
    # runes are counted correctly.
    var applyCol = currentChar
    var startRowRunes = length # rune count for the start row's portion
    var utf16Remaining = 0 # UTF-16 units left to distribute over wrap rows
    if getLineText != nil:
      if cachedTextRow != currentLine:
        cachedText = getLineText(currentLine)
        cachedTextRow = currentLine
      let (startRune, _) = utf16OffsetToChar(cachedText, currentChar)
      let (endRune, endUtf16Walked) =
        utf16OffsetToChar(cachedText, currentChar + length)
      applyCol = startRune
      startRowRunes = endRune - startRune
      utf16Remaining = max(0, (currentChar + length) - endUtf16Walked)

    if getLineRuneCount == nil:
      # No splitter callback: paint only the start-row portion. Stamping a
      # phantom oversized overlay entry pinned to `currentLine` would violate
      # the SemanticOverlayLine invariant.
      overlay.addOverlayToken(currentLine, applyCol, startRowRunes, color, style)
    else:
      # Multi-line token split; buffer-end break bounds the loop.
      # Range-scoped replies: the splitter stops at `updateLastRow`; rows past
      # the request range would be dropped by the merge below, so unrolling
      # into them is wasted work AND would risk stomping a subsequent same-row
      # token via `addOverlayToken`'s truncation.
      let firstRowLen = getLineRuneCount(currentLine)
      # Drop stale-position tokens whose start is at or past current EOL.
      # `>=` (not `>`) so a token starting exactly at EOL is dropped instead
      # of spilling onto the next row with a wrong colour.
      if firstRowLen < 0 or applyCol >= firstRowLen:
        continue
      # If the token starts outside a range apply, drop it entirely.
      if updateLastRow >= 0 and currentLine > updateLastRow:
        continue

      # Paint the start row (rune-based split when no getLineText; else the
      # UTF-16-derived rune count clipped to the row).
      let startAvail = max(0, firstRowLen - applyCol)
      var startPaint = min(startRowRunes, startAvail)
      var runeOverflow = 0
      if getLineText == nil:
        # Positions treated as runes: split the total length rune-by-rune.
        if length <= startAvail:
          overlay.addOverlayToken(currentLine, applyCol, length, color, style)
          continue
        startPaint = startAvail
        runeOverflow = length - startAvail
      overlay.addOverlayToken(currentLine, applyCol, startPaint, color, style)
      if utf16Remaining == 0 and runeOverflow == 0:
        continue

      # multilineTokenSupport=true: LSP length counts each \n boundary as 1
      # UTF-16 unit; consume one per row transition.
      var row = currentLine + 1
      let maxRow = currentLine + MaxSemanticTokenRowSpan
      while utf16Remaining > 0 or runeOverflow > 0:
        if updateLastRow >= 0 and row > updateLastRow:
          break
        if row > maxRow:
          break
        let rowLen = getLineRuneCount(row)
        if rowLen < 0:
          break
        if getLineText != nil:
          dec utf16Remaining
          if utf16Remaining == 0:
            break
          let rowText = getLineText(row)
          let (rowRunes, rowUtf16) = utf16OffsetToChar(rowText, high(int32))
          if utf16Remaining >= rowUtf16:
            if rowRunes > 0:
              overlay.addOverlayToken(row, 0, rowRunes, color, style)
            utf16Remaining -= rowUtf16
            inc row
          else:
            let (partialRunes, _) = utf16OffsetToChar(rowText, utf16Remaining)
            if partialRunes > 0:
              overlay.addOverlayToken(row, 0, partialRunes, color, style)
            utf16Remaining = 0
        else:
          dec runeOverflow
          if runeOverflow == 0:
            break
          if rowLen == 0:
            inc row
            continue
          if runeOverflow <= rowLen:
            overlay.addOverlayToken(row, 0, runeOverflow, color, style)
            runeOverflow = 0
          else:
            overlay.addOverlayToken(row, 0, rowLen, color, style)
            runeOverflow -= rowLen
            inc row

  # LSP delta encoding is monotonically increasing per row (deltaLine and
  # deltaStart are uinteger by spec), so tokens land in order without a sort.

  # Parse succeeded: now apply the deferred legend-swap wipe and legend
  # adoption, so a rejected parse above leaves the prior overlay intact.
  if needsLegendWipe:
    highlight.semantic.clear()
    highlight.semanticContentVersion = -1
  highlight.semanticLegend = colorTab.legend

  if updateFirstRow < 0 or updateLastRow < 0:
    # Full-doc reply: every row is fresh at this contentVersion. `swap` avoids
    # copying every bucket + per-row token seq that `=` would incur.
    swap(highlight.semantic, overlay)
    highlight.semanticContentVersion = contentVersion
  else:
    # Range reply: drop existing entries in the request range, then merge.
    # `deleteRowsInRange` also tells us if any outside-range rows survived
    # (their older resolved colours must keep the older stamp).
    let (_, outsideRows) =
      deleteRowsInRange(highlight.semantic, updateFirstRow, updateLastRow)
    for row, line in overlay.pairs:
      if row >= updateFirstRow and row <= updateLastRow:
        highlight.semantic[row] = line
    if outsideRows == 0:
      highlight.semanticContentVersion = contentVersion
  return saoDone
