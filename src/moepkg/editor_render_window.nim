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

## Window and line rendering procedures

import std/[algorithm, enumerate, options, os, strutils, unicode, tables]

import celina_backend as celina

import
  types/editor_types,
  editor_window_layout,
  visible_rows,
  editor_render_helpers,
  render_utils,
  sidebar,
  color,
  unicode_utils,
  highlight,
  modes,
  colorcode,
  git_conflict,
  style_patch,
  git_cache,
  editor_codelens,
  virtual_text,
  command_line,
  buffer,
  visual_selection,
  visual_block,
  yank_highlight,
  wanted_column,
  search_ops,
  uri_utils
import command_handlers/[visual_handler, ex_range]
import editor_substitute

type
  LineStyleContext* = object
    ## Per-line state used while rendering one buffer line. Values are
    ## computed once at the start of the line (`newLineStyleContext`) and then
    ## read by the per-character style pipeline, replacing what used to be 7+
    ## individually-threaded parameters across getSelectionStyle /
    ## baseStyleWithOverlay / overlayPatchSyntax.
    lineIndex*: int
    bufferId*: BufferId
      ## Buffer being rendered, checked by overlays cached for one buffer at a
      ## time (document highlights). `BufferId(0)` without a buffer.
    lineEnd*: int ## Column just past the line's last character
    isActiveWindow*: bool
    isCursorLine*: bool
    visualActive*: bool ## Visual mode runs in the window
    lineConflict*: ConflictMarkerKind
    useTwoColor*: bool
    blockShown*: BlockShown ## What a block selection shows over on this line
    selectionIsYank*: bool ## As the context's
    searchRanges*: seq[ColumnRange]
    searchColor*: EditorColorPairIndex = EditorColorPairIndex.searchResult
    hasNoCursor*: bool
    replaceRanges*: seq[ColumnRange] ## Text the substitute preview wrote
    wordRanges*: seq[ColumnRange]
    colorCodeMatches*: seq[ColorCodeMatch]
    uriRanges*: seq[ColumnRange] ## URIs the syntax layer underlines
    trailingSpaceStart*: int
    lineBg*: Option[ColorValue]
      ## Line-scoped background overlay (Markdown fenced code block). When set,
      ## every cell on this line — including trailing empty cells and any cell
      ## whose syntax segment lacks a bg — inherits this color, so a code block
      ## reads as a uniform stripe rather than only tinted characters. Ranks
      ## below cursor line / cursor column / git conflict / visual selection.
    cursorLineColor*: Option[EditorColorPairIndex]
      ## The buffer's own color for the cursor's line
    undecorated*: bool ## The file-edit decorations stay off this line
    colors*: RowColors ## The line's syntax colors, none without highlighting
    surface*: Option[RowSurface] ## None on the editor's own background

  RowSurface* = object ## What a row is drawn on in place of the editor's background.
    style*: Style ## Its text color is for text hard to read on it
    over*: seq[ColorValue] ## The backgrounds it replaces, the editor's among them
    marks*: bool ## It marks the row, so indentation guides must show on it

  CellStyle* = object ## How a character is drawn.
    style*: Style
    mark*: Option[Style]
      ## The tint of a selection, snippet stop or marked row, if one shows here.

  ShownBytes* = tuple[startByte, startCol, endByte: int]
    ## The bytes of a line its rows show; `startByte` starts character `startCol`.

  LinePrecomputed* = object
    ## Per-logical-line values a row is rendered with. The wrap path builds
    ## this once and hands it to every segment call so the O(line) scans in
    ## `newLineStyleContext` / `analyzeIndentation` do not fire per segment.
    indentInfo*: IndentInfo
    lineCtx*: LineStyleContext

const WholeLine*: ShownBytes = (0, 0, int.high)

template showsText(ctx: RenderContext): bool =
  ## As the window's `showsText`.
  ctx.windowMode.isFileEditMode and not ctx.listing

template decorates(ctx: RenderContext, lineCtx: LineStyleContext): bool =
  ## Whether the file-edit decorations draw on the line.
  ctx.showsText and not lineCtx.undecorated

template hasSyntaxHighlight(e: Editor, buffer: TextBuffer, showsText: bool): bool =
  ## The diff viewer and the terminal color their rows themselves: `:syntax
  ## off` turns syntax highlighting off, not the diff's added/removed tints.
  not buffer.highlight.isNil and (e.showSyntax or buffer.highlight.ownColors) and
    (showsText or buffer.syntaxLanguage != langNone or buffer.isUtilityBuffer)

proc resolveLineConflict(
    e: Editor, textBuffer: TextBuffer, lineIndex: int, line: string
): ConflictMarkerKind =
  ## The git-conflict kind of `line`, line `lineIndex`; none when the highlight
  ## is off.
  if textBuffer != nil and e.config.highlight.gitConflict and
      not textBuffer.isUtilityBuffer:
    textBuffer.lineConflictKind(lineIndex, line)
  else:
    cmkNone

proc resolveLineBg(
    e: Editor, textBuffer: TextBuffer, lineIndex: int
): Option[ColorValue] =
  ## The per-line background overlay (Markdown fenced code block).
  ##
  ## Gated on `e.showSyntax`: without it, character cells fall through the
  ## `hasSyntaxHighlight` branch in `baseStyleWithOverlay` / `textAt`
  ## and never pick up `lineBg`, so applying it to the trailing fill would
  ## paint an unmatched stripe past the text.
  if not e.showSyntax or textBuffer == nil or not textBuffer.isCodeBlockLine(lineIndex):
    return none(ColorValue)
  let bg = getThemeStyle(EditorColorPairIndex.markdownCodeBlock).bg
  if bg.kind != Default:
    some(bg)
  else:
    none(ColorValue)

type ShownSearch* = object
  spec*: SearchSpec
  lines*: Option[Slice[int]]
    ## The lines it shows on; none for all. From shownSearch, in the text
    ## before a `:s` preview; from shownSearchIn, in the window's buffer

proc shownSubstituteLines(e: Editor, range: ExLineRange): Option[Slice[int]] =
  ## The lines of the text before the `:s` preview 'incsearch' highlights in,
  ## as Vim's search_first_line and search_last_line. Worked out from the
  ## buffer as it is now, so lines added since the `:s` was typed count, but
  ## not from the lines the preview broke, which the range no longer names.
  template preview(): untyped =
    e.state.ui.substitutePreview

  if e.holdsLatestPreviewText(e.activeBuffer):
    return preview.searchLines
  let line = if preview.isActive: preview.originalCursor.line else: e.cursor.line
  e.activeBuffer.substituteSearchLines(range, line)

proc shownSearch(e: Editor): ShownSearch =
  ## The search the hlsearch highlight draws. With 'incsearch', what the :s
  ## being typed looks for, in its range, as its preview and cursor jump do, or
  ## what the search prompt holds. The status line counts the same search with
  ## `updateSearchCount`, but none while a command line is typed.
  let state = e.state
  var typed = SearchSpec()
  if state.isCommandOverlay and state.input.search.incsearch:
    let parsed = e.commandLineParser.parseSubstitute(state.commandLine)
    let target = e.commandLineParser.typedSubstitutePattern(parsed)
    if target.pattern.len > 0:
      let lines = e.shownSubstituteLines(parsed.range)
      # A range that names no line shows the last search, as in Vim.
      if lines.isSome:
        return ShownSearch(
          spec: SearchSpec(pattern: target.pattern, noSmartcase: target.noSmartcase),
          lines: lines,
        )
  else:
    typed = SearchSpec(pattern: state.incrementalSearchLine)
  ShownSearch(spec: state.shownSearch(typed))

proc shownSearchIn*(e: Editor, textBuffer: TextBuffer): ShownSearch =
  ## What the hlsearch highlight draws in a window on `textBuffer`, worked out
  ## once a window, and on which of its lines. The lines go by number in every
  ## window, as Vim's do, and in the buffer a `:s` preview writes, down with
  ## the lines it broke.
  if not e.state.input.search.hlsearch:
    return
  result = e.shownSearch()
  if result.lines.isSome and e.holdsLatestPreviewText(textBuffer):
    result.lines.get.b =
      e.state.ui.substitutePreview.swap.get.rowAcross(result.lines.get.b)

proc blockShownOn(
    e: Editor, textBuffer: TextBuffer, ctx: RenderContext, lineIndex: int, text: string
): BlockShown =
  ## What the window's selection shows over on line `lineIndex` when it is a
  ## block, else nothing.
  if ctx.selection.active and ctx.selection.kind == vskBlock and
      lineIndex in ctx.blockArea.firstLine .. ctx.blockArea.lastLine:
    result = ctx.blockArea.shownOn(lineIndex, text, e.state.tabStop(textBuffer))
    if ctx.selectionIsYank:
      # A block takes no line break.
      result.lineEnd = false

proc looksForWord(e: Editor, textBuffer: TextBuffer, ctx: RenderContext): bool =
  ## Whether rows of `textBuffer` highlight the current word.
  textBuffer != nil and not ctx.hasNoCursor and not e.state.isSearchOverlay and
    e.state.currentWord.len > 0

proc newLineStyleContext*(
    e: Editor,
    textBuffer: TextBuffer,
    lineIndex: int,
    line: SharedLine,
    ctx: RenderContext,
    showsLine = true,
    lineEnd = -1,
    shown = WholeLine,
): LineStyleContext =
  ## Compute all per-line state needed by the style pipeline in one place.
  ## `lineEnd` is the `charLen` of `line`, or -1 to count it here.
  ## For a row that shows none of the line (`showsLine` false), neither a
  ## character nor the line break, the overlays (trailing spaces, color
  ## codes, search, current word) are left empty without scanning the line.
  ## The current word's occurrences are found only over the `shown` bytes.
  template fullLine(): untyped =
    line.text

  result = LineStyleContext(
    lineIndex: lineIndex,
    lineEnd: if lineEnd >= 0: lineEnd else: line.charLen,
    blockShown: e.blockShownOn(textBuffer, ctx, lineIndex, fullLine),
    bufferId:
      if textBuffer != nil:
        textBuffer.id
      else:
        BufferId(0),
    selectionIsYank: ctx.selectionIsYank,
    isActiveWindow: ctx.isActiveWindow,
    searchColor: ctx.searchColor,
    hasNoCursor: ctx.hasNoCursor,
    isCursorLine: lineIndex == ctx.cursorLine,
    visualActive: ctx.isActiveWindow and ctx.windowMode.isVisualAllMode,
    lineConflict: e.resolveLineConflict(textBuffer, lineIndex, fullLine),
    useTwoColor: e.config.highlight.gitConflictTwoColor,
    trailingSpaceStart: high(int), # disabled: `col >= trailingSpaceStart` never matches
    lineBg: resolveLineBg(e, textBuffer, lineIndex),
    cursorLineColor:
      if textBuffer != nil and not textBuffer.highlight.isNil:
        textBuffer.highlight.cursorLineColor
      else:
        none(EditorColorPairIndex),
    # A utility buffer's look is its own, also while Visual runs on it.
    undecorated: textBuffer != nil and textBuffer.isUtilityBuffer,
    colors:
      if textBuffer != nil and e.hasSyntaxHighlight(textBuffer, ctx.showsText):
        textBuffer.rowColors(lineIndex)
      else:
        RowColors(),
  )
  if not showsLine:
    return

  # Trailing-space highlighting fires in file-edit mode when enabled (see
  # styleOverrideAt). Skip the trailing-whitespace scan when it cannot fire.
  # Don't clip to the cap: trailing whitespace lives at the line *end*, past
  # the cap, so the input must stay the full line.
  if e.config.highlight.trailingSpaces and ctx.decorates(result):
    result.trailingSpaceStart = findTrailingSpaceStart(fullLine, result.lineEnd)

  # Bound the color-code scan to the cap: scanLineForColorCodes allocates an
  # O(line) byte->rune map, and past the cap the line is plain text anyway.
  # The capped scan reads one character past the cap so the word boundary can
  # still see what follows a code that ends at the cap; matches that reach the
  # cap are dropped.
  # (Search/current-word ranges stay uncapped: they're functional, not
  # decorative — a match past the cap must still be shown.)
  if e.config.highlight.colorCodeHighlight and ctx.decorates(result):
    let cap = if textBuffer != nil: textBuffer.maxHighlightLineLength else: 0
    if cap > 0 and fullLine.len > cap:
      for m in scanLineForColorCodes(fullLine.charSubStr(0, cap + 1)):
        if m.endCol < cap:
          result.colorCodeMatches.add m
    else:
      result.colorCodeMatches = scanLineForColorCodes(fullLine)

  # Found here rather than kept in the highlight, so they need no upkeep
  # through edits and re-parses. Raw buffers would show binary as URIs; a
  # terminal's literal colors carry the program's own underlines.
  if e.config.highlight.uri and textBuffer != nil and
      e.hasSyntaxHighlight(textBuffer, ctx.showsText) and
      not textBuffer.highlight.literalColors and not textBuffer.isUtilityBuffer and
      textBuffer.allowsTextTransforms:
    for m in findAllUris(fullLine, textBuffer.maxHighlightLineLength):
      result.uriRanges.add ColumnRange(startCol: m.start, endCol: m.finish + 1)

  if textBuffer != nil and ctx.search.pattern.len > 0 and
      (ctx.searchLines.isNone or lineIndex in ctx.searchLines.get):
    result.searchRanges = line.findSearchMatchRanges(
      ctx.search.pattern, e.state.input.search.ignoresCase(ctx.search)
    )

  template preview(): untyped =
    e.state.ui.substitutePreview

  if textBuffer != nil and preview.isActive and preview.buffer == textBuffer:
    var i = preview.replaced.lowerBound(
      lineIndex,
      proc(r: ReplacedText, line: int): int =
        cmp(r.line, line),
    )
    while i < preview.replaced.len and preview.replaced[i].line == lineIndex:
      result.replaceRanges.add preview.replaced[i].cols
      i.inc

  if e.looksForWord(textBuffer, ctx):
    let excludeCol = if lineIndex == ctx.cursorLine: ctx.cursorCol else: -1
    result.wordRanges = fullLine.findWordMatchRanges(
      e.state.currentWord, excludeCol, shown.startByte, shown.startCol, shown.endByte
    )

proc hasIndentGuides(e: Editor, textBuffer: TextBuffer, ctx: RenderContext): bool =
  ## Whether guides are on and the leading whitespace drawn is code indentation.
  ## Not in listings and command output, nor in the diff viewer: +/- markers and
  ## synthetic side-by-side rows make the leading-whitespace analysis misfire.
  e.showIndentationLines and ctx.windowMode != EditorMode.DiffViewer and not ctx.listing and
  (
    textBuffer == nil or
    not (textBuffer.isUtilityBuffer or textBuffer.id == e.state.commandOutputBufferId)
  )

proc linePrecomputed*(
    e: Editor,
    textBuffer: TextBuffer,
    lineIndex: int,
    line: SharedLine,
    lineEnd: int,
    ctx: RenderContext,
    showsLine = true,
    shown = WholeLine,
): LinePrecomputed =
  ## The values for rendering the `shown` bytes of `line`. A row that shows
  ## none of the line (`showsLine` false) skips the scans they need. Where no
  ## indentation guides are drawn, the line has no indent.
  LinePrecomputed(
    indentInfo:
      if showsLine and e.hasIndentGuides(textBuffer, ctx):
        analyzeIndentation(line.text, e.state.tabStop(textBuffer))
      else:
        IndentInfo(),
    lineCtx:
      e.newLineStyleContext(textBuffer, lineIndex, line, ctx, showsLine, lineEnd, shown),
  )

# Layer predicates
# Each predicate decides whether one style layer fires at a given cell.
# They are pure functions over Editor + (lineCtx and/or pos) — no side
# effects, no style construction. The 4 priority-chain procs below call
# them in order so the priority list reads as a sequence of named checks.

template matchesSnippetStop(
    e: Editor, lineCtx: LineStyleContext, pos: BufferPosition
): bool =
  ## The pending (still selected) default range of the active snippet
  ## tabstop. Anchored to the active window's session; defaults are
  ## single-line so only the stop's own line is painted. The bounds check
  ## short-circuits before the indexed access, so an out-of-range index is
  ## never dereferenced.
  lineCtx.isActiveWindow and e.state.snippetSession.active and
    e.state.snippetSession.defaultPending and
    e.state.snippetSession.index < e.state.snippetSession.stops.len and (
    block:
      let stop = e.state.snippetSession.stops[e.state.snippetSession.index]
      stop.pos.line == pos.line and pos.column >= stop.pos.column and
        pos.column < stop.pos.column + stop.len
  )

template matchesMatchingParen(
    e: Editor, lineCtx: LineStyleContext, pos: BufferPosition
): bool =
  # `matchingParenPos` is derived from the active window's cursor, so the
  # highlight must only be drawn in the active window — other windows may
  # show an unrelated buffer at the same line/column.
  lineCtx.isActiveWindow and
    (e.state.matchingParenPos == some(pos) or e.state.matchingParenOrigin == some(pos))

template matchesFindCharMatch(
    e: Editor, lineCtx: LineStyleContext, pos: BufferPosition
): bool =
  # Like matchingParen, f/F/t/T match candidates are anchored to the active
  # window's cursor line; never paint them in inactive windows.
  lineCtx.isActiveWindow and e.config.highlight.findCharHighlight and
    e.state.ui.findCharMatches.len > 0 and pos.line == e.state.ui.findCharMatchLine and
    pos.column in e.state.ui.findCharMatches

template matchesCurrentWord(
    e: Editor, lineCtx: LineStyleContext, pos: BufferPosition
): bool =
  not e.state.isSearchOverlay and lineCtx.wordRanges.isColumnInRanges(pos.column)

template matchesReplaceText(lineCtx: LineStyleContext, pos: BufferPosition): bool =
  lineCtx.replaceRanges.isColumnInRanges(pos.column)

template matchesSearchHighlight(lineCtx: LineStyleContext, pos: BufferPosition): bool =
  lineCtx.searchRanges.isColumnInRanges(pos.column)

template gitConflictApplies(lineCtx: LineStyleContext): bool =
  lineCtx.lineConflict != cmkNone

template cursorLineApplies(e: Editor, lineCtx: LineStyleContext): bool =
  ## As in Vim, 'cursorline' is not drawn where Visual mode runs, so the
  ## selection stays clear. The buffer's own color is not 'cursorline'.
  lineCtx.isCursorLine and
    ((e.showCursorLine and not lineCtx.visualActive) or lineCtx.cursorLineColor.isSome)

proc cursorLineStyle(lineCtx: LineStyleContext): Style =
  if lineCtx.cursorLineColor.isSome:
    colorIndexToStyle(lineCtx.cursorLineColor.get)
  else:
    cursorLineHighlightStyle()

template cursorColumnApplies(e: Editor, displayCol: int, cursorDisplayCol: int): bool =
  e.showCursorColumn and displayCol >= 0 and displayCol == cursorDisplayCol

proc documentHighlightAt(
    e: Editor, lineCtx: LineStyleContext, pos: BufferPosition
): Option[int] =
  ## The kind of the document highlight to draw at `pos`, if any.
  if lineCtx.hasNoCursor:
    none(int)
  else:
    e.state.isPositionInDocumentHighlight(lineCtx.bufferId, pos)

proc takesSurface(lineCtx: LineStyleContext, bg: ColorValue): bool =
  ## Whether the row's surface shows in place of `bg`.
  lineCtx.surface.isSome and bg in lineCtx.surface.get.over

proc surfaceBg(lineCtx: LineStyleContext, bg: ColorValue): ColorValue =
  ## `bg`, or the row's surface in place of it.
  if lineCtx.takesSurface(bg): lineCtx.surface.get.style.bg else: bg

proc onSurface(lineCtx: LineStyleContext, style: Style): Style =
  ## `style`, on the row's surface if that shows in place of its background.
  if lineCtx.takesSurface(style.bg):
    style.onTint(lineCtx.surface.get.style)
  else:
    style

proc rowMark(lineCtx: LineStyleContext, bg: ColorValue): Option[Style] =
  ## The row's surface, if it marks the row and shows as `bg`.
  if lineCtx.surface.isSome and lineCtx.surface.get.marks and
      bg == lineCtx.surface.get.style.bg:
    some(lineCtx.surface.get.style)
  else:
    none(Style)

proc guideStyle(cell: CellStyle): Style =
  ## Style of an indentation guide over `cell`.
  if cell.mark.isSome:
    return guideOnTint(cell.mark.get)
  result = indentationLineStyle().merge(bgOnly(cell.style.bg))
  # As a foreground, the default is the terminal's text color.
  if EditorColorPairIndex.indentationLine.hidesText and result.bg.kind != Default:
    result.fg = result.bg

proc leftCutStyle(cell: CellStyle): Style =
  ## Style of the `<` for a character cut by the left edge.
  cutMarkOnTint(cell.mark.get(cell.style))

proc rightCutStyle(lineCtx: LineStyleContext): Style =
  ## Style of the `>` for a character cut by the right edge. As in Vim, on the
  ## row's background only.
  let row =
    lineCtx.onSurface(Style(fg: normalStyle().fg, bg: indentationLineStyle().bg))
  cutMarkOnTint(lineCtx.rowMark(row.bg).get(row))

proc lineOverlay(e: Editor, lineCtx: LineStyleContext): Option[Style] =
  ## What the whole line is drawn in over its own background, if anything.
  ## Priority: gitConflict > cursorLine.
  if lineCtx.gitConflictApplies:
    some(lineCtx.onSurface(conflictStyleFor(lineCtx.lineConflict, lineCtx.useTwoColor)))
  elif e.cursorLineApplies(lineCtx):
    some(lineCtx.cursorLineStyle)
  else:
    none(Style)

proc overlayPatchSyntax(
    e: Editor,
    pos: BufferPosition,
    lineCtx: LineStyleContext,
    displayCol: int,
    cursorDisplayCol: int,
    colorPair: EditorColorPairIndex,
): StylePatch =
  ## Background overlay for the syntax-highlighted code path. Syntax fg and
  ## modifiers are preserved; only the bg may be overridden, except that the
  ## buffer's own `cursorLineColor` and a conflict's marker lines, which are no
  ## code, also set the fg. The marker lines take their own shape as well.
  ## Priority: documentHighlight > gitConflict > cursorLine > cursorColumn.
  let highlightKind = e.documentHighlightAt(lineCtx, pos)
  if highlightKind.isSome:
    return bgOnly(getDocumentHighlightStyle(highlightKind.get).bg)
  let line = e.lineOverlay(lineCtx)
  if lineCtx.gitConflictApplies:
    return
      if lineCtx.useTwoColor and lineCtx.lineConflict.isMarker:
        var patch = full(line.get)
        patch.dropped = {StyleModifier.Bold, StyleModifier.Italic}
        patch
      else:
        bgOnly(line.get.bg)
  # `searchResult` colorPair already paints the bg; suppress cursorLine/Column
  # so the search hit stays visible.
  if colorPair != EditorColorPairIndex.searchResult:
    if line.isSome:
      return
        if lineCtx.cursorLineColor.isSome:
          full(line.get)
        else:
          bgOnly(line.get.bg)
    if e.cursorColumnApplies(displayCol, cursorDisplayCol):
      return bgOnly(cursorColumnHighlightStyle().bg)
  noPatch

type LineText = object
  ## Text of the line before a background that goes over it is known.
  style: Style ## In the text's own colors
  bg: ColorValue ## What it is on when nothing goes over it
  hidden: bool ## The theme gives it the color of its background

proc on(text: LineText, bg: ColorValue, lineCtx: LineStyleContext): Style =
  if lineCtx.surface.isSome and bg == lineCtx.surface.get.style.bg:
    text.style.onTint(lineCtx.surface.get.style, text.hidden)
  else:
    text.style.onBg(bg, text.hidden)

proc shown(text: LineText, lineCtx: LineStyleContext): Style =
  ## `text` with nothing over it.
  text.on(text.bg, lineCtx)

proc segmentText(
    highlight: Highlight,
    pos: BufferPosition,
    seg: int,
    colorPair: EditorColorPairIndex,
    lineCtx: LineStyleContext,
    overlaid: bool,
): LineText =
  ## The text of `pos`, in segment `seg`, from its highlight segments.
  ## `overlaid`: a background goes on top, which reverse video would turn
  ## into the text's color.
  if highlight.literalColors:
    var style = lineCtx.colors.literalStyleAt(seg).withDefaultColors(normalStyle())
    if overlaid:
      style.modifiers.excl(StyleModifier.Reversed)
    return LineText(style: style, bg: lineCtx.surfaceBg(style.bg))
  result = LineText(style: colorIndexToStyle(colorPair), hidden: colorPair.hidesText)
  let uri =
    if lineCtx.uriRanges.isColumnInRanges(pos.column):
      {StyleModifier.Underline}
    else:
      {}
  result.style.modifiers =
    result.style.modifiers +
    highlight.getSegmentModifiers(lineCtx.colors, pos.column, seg, uri)
  let segBg = lineCtx.colors.getSegmentBg(seg)
  # Fence tokens (```) and the language-name keyword carry no segment bg, so
  # without `lineBg` the fence line reads as un-tinted islands inside the block's
  # stripe. Overlays (cursorLine / gitConflict / …) still win on top.
  result.bg = lineCtx.surfaceBg(
    if segBg.isSome:
      segBg.get
    else:
      lineCtx.lineBg.get(result.style.bg)
  )

proc textAt(
    e: Editor,
    buffer: TextBuffer,
    pos: BufferPosition,
    showsText: bool,
    lineCtx: LineStyleContext,
    walk: var SegmentWalk,
): LineText =
  ## The text of `pos` for a background to go over.
  if e.hasSyntaxHighlight(buffer, showsText):
    let seg = lineCtx.colors.segmentIndex(walk, pos.column)
    buffer.highlight.segmentText(
      pos,
      seg,
      buffer.highlight.getColorPair(lineCtx.colors, pos.column, seg),
      lineCtx,
      overlaid = true,
    )
  else:
    let style = normalStyle()
    LineText(
      style: style,
      bg: lineCtx.surfaceBg(style.bg),
      hidden: EditorColorPairIndex.default.hidesText,
    )

proc baseStyleWithOverlay(
    e: Editor,
    buffer: TextBuffer,
    pos: BufferPosition,
    showsText: bool,
    displayCol: int,
    cursorDisplayCol: int,
    lineCtx: LineStyleContext,
    walk: var SegmentWalk,
): Style =
  ## Compute base style (syntax highlight + document highlight / cursor line/column overlay).
  if e.hasSyntaxHighlight(buffer, showsText):
    let
      seg = lineCtx.colors.segmentIndex(walk, pos.column)
      colorPair = buffer.highlight.getColorPair(lineCtx.colors, pos.column, seg)
      overlay =
        e.overlayPatchSyntax(pos, lineCtx, displayCol, cursorDisplayCol, colorPair)
      text =
        buffer.highlight.segmentText(pos, seg, colorPair, lineCtx, overlay.bg.isSome)
    if overlay.bg.isSome and overlay.fg.isNone:
      text.on(overlay.bg.get, lineCtx)
    elif overlay.bg.isNone and colorPair == EditorColorPairIndex.searchResult and
        not lineCtx.takesSurface(text.style.bg):
      # What the cell would be on if it were no match.
      let under = e.overlayPatchSyntax(
        pos, lineCtx, displayCol, cursorDisplayCol, EditorColorPairIndex.default
      )
      text.shown(lineCtx).shownOver(
        under.bg.get(lineCtx.surfaceBg(lineCtx.lineBg.get(normalStyle().bg)))
      )
    else:
      text.shown(lineCtx).merge(overlay)
  else:
    let
      highlightKind = e.documentHighlightAt(lineCtx, pos)
      line = e.lineOverlay(lineCtx)
    if highlightKind.isSome:
      getDocumentHighlightStyle(highlightKind.get)
    elif line.isSome:
      line.get
    elif e.cursorColumnApplies(displayCol, cursorDisplayCol):
      cursorColumnHighlightStyle()
    else:
      e.textAt(buffer, pos, showsText, lineCtx, walk).shown(lineCtx)

proc showsSelected(
    lineCtx: LineStyleContext, selection: VisualSelection, pos: BufferPosition
): bool =
  ## Whether `selection` shows over character `pos` of the line. A block
  ## covers screen cells, which `shownOn` worked out for the line.
  if selection.kind == vskBlock:
    selection.active and pos.column in lineCtx.blockShown.columns
  else:
    selection.isPositionInSelection(pos)

proc showsPastText(
    lineCtx: LineStyleContext, selection: VisualSelection, column: int
): bool =
  ## Whether `selection` shows over the cell after a row's text, as Vim draws
  ## it, the cell standing for `column` at or past the line's end: the line
  ## break when the row shows the line's end, else (scrolled sideways past it)
  ## where the row starts. A character or line selection shows when it covers
  ## `column`, but one starting at or past the line's end takes just the line
  ## break (Vim's `tocol = fromcol + 1` for a start on the NUL). A block shows
  ## only over the line break on its first or last line when it starts there.
  let
    line = lineCtx.lineIndex
    atLineEnd = column == lineCtx.lineEnd
  if selection.kind == vskBlock:
    atLineEnd and lineCtx.blockShown.lineEnd
  else:
    let first = selection.getSelectionRange().start
    selection.isPositionInSelection(BufferPosition(line: line, column: column)) and (
      atLineEnd or selection.kind == vskLine or first.line != line or
      first.column < lineCtx.lineEnd
    )

template tintShown(lineCtx: LineStyleContext, tint: Style, under: untyped): Style =
  ## The highlight `tint` where the cell without it is on `under`, which is
  ## worked out only where `shownOver` needs it.
  block:
    let own = tint
    if lineCtx.takesSurface(own.bg):
      lineCtx.onSurface(own) # The theme marks it by its text only
    elif drawsFewColors():
      own.shownOver(under)
    else:
      own

proc getSelectionStyle*(
    e: Editor,
    buffer: TextBuffer,
    selection: VisualSelection,
    pos: BufferPosition,
    cursorCol: int,
    showsText: bool,
    lineCtx: LineStyleContext,
    walk: var SegmentWalk,
    displayCol: int = -1,
    cursorDisplayCol: int = -1,
): CellStyle =
  ## Get the appropriate style for a character based on selection state and syntax.
  ## Priority: visualSelection > snippetTabStop > matchingParen > findCharMatch >
  ## replaceText > currentWord > searchHighlight > baseStyleWithOverlay.
  ## `walk` carries the segment lookup from one character of the row to the
  ## next.
  template text(): LineText =
    e.textAt(buffer, pos, showsText, lineCtx, walk)

  template base(): Style =
    e.baseStyleWithOverlay(
      buffer, pos, showsText, displayCol, cursorDisplayCol, lineCtx, walk
    )

  template shown(tint: Style): Style =
    lineCtx.tintShown(tint, base().bg)

  template unmarked(drawn: Style): CellStyle =
    CellStyle(style: drawn)

  template tinted(tint: Style): CellStyle =
    # Keep the original foreground (syntax highlight).
    let
      under = text()
      drawn = tint.shown
    CellStyle(
      style: under.style.onTint(drawn, under.hidden),
      mark:
        if drawn.bg == normalStyle().bg:
          none(Style)
        else:
          some(drawn),
    )

  if lineCtx.showsSelected(selection, pos):
    if lineCtx.selectionIsYank:
      return yankHighlightStyle().shown.unmarked
    visualStyle().tinted
  elif e.matchesSnippetStop(lineCtx, pos):
    snippetTabStopStyle().tinted
  elif e.matchesMatchingParen(lineCtx, pos):
    parenPairStyle().shown.unmarked
  elif e.matchesFindCharMatch(lineCtx, pos):
    findCharMatchStyle().shown.unmarked
  elif lineCtx.matchesReplaceText(pos):
    replaceTextStyle().shown.unmarked
  elif e.matchesCurrentWord(lineCtx, pos):
    currentWordStyle().shown.unmarked
  elif lineCtx.matchesSearchHighlight(pos):
    getThemeStyle(lineCtx.searchColor).shown.unmarked
  else:
    let drawn = base()
    CellStyle(style: drawn, mark: lineCtx.rowMark(drawn.bg))

func hasLeftEdgeBar*(term: string): bool =
  ## Whether the terminal `term` names can be expected to have `▏`. The fonts
  ## of the Linux console (`linux`, `linux-16color`, ...) do not. tmux and GNU
  ## screen may be running on it, and their names hide the outer terminal.
  not (term.startsWith("linux") or term.startsWith("tmux") or term.startsWith("screen"))

let drawsLeftEdgeBar = hasLeftEdgeBar(getEnv("TERM"))

func indentGuideSymbol*(leftEdgeBar: bool): string =
  ## A bar along the left edge of its cell, where the indent level starts, or
  ## in the cell's middle where the terminal has no such bar.
  if leftEdgeBar: "▏" else: "│"

proc indentGuideSymbol*(): string =
  ## The guide drawn on this terminal.
  indentGuideSymbol(drawsLeftEdgeBar)

proc shouldShowIndentationGuide*(
    e: Editor, indentInfo: IndentInfo, displayX, step: int
): bool =
  ## Check if an indentation guide should be shown at this position
  ## Uses cached indentInfo to avoid O(n²) performance
  ## displayX: the line's cell (accounting for tabs), at least the indent's
  ##   width for anything after the indent
  ## step: columns of one indent step in the buffer drawn
  if not e.showIndentationLines:
    return false

  # Guides one column apart would fill the whole indent
  if step <= 1:
    return false

  # Only show guides at indent levels (multiples of step)
  if displayX mod step != 0:
    return false

  # The indent must fill the whole level the guide starts
  displayX + step <= indentInfo.width

proc charOverridePatch(
    e: Editor,
    ctx: RenderContext,
    lineCtx: LineStyleContext,
    rune: Rune,
    col: int,
    outside = false,
): StylePatch =
  ## Per-character style overrides applied on top of the resolved base style.
  ## Priority (later wins): fullWidthSpace < trailingSpaces < colorCode.
  ## Returns `noPatch` when no override fires, on text the substitute preview
  ## wrote, which keeps the replaceText color, on a match `searchOnTop`, and on
  ## a lit yank, but for a tab's cells `outside` the block that cuts it.
  if lineCtx.replaceRanges.isColumnInRanges(col) or
      (ctx.searchOnTop and lineCtx.searchRanges.isColumnInRanges(col)) or (
    lineCtx.selectionIsYank and not outside and
    lineCtx.showsSelected(
      ctx.selection, BufferPosition(line: lineCtx.lineIndex, column: col)
    )
  ):
    return noPatch
  var patch = noPatch
  if rune == FULLWIDTH_SPACE and e.config.highlight.fullWidthSpace and
      ctx.decorates(lineCtx):
    patch = full(lineCtx.onSurface(fullWidthSpaceStyle()))
  if e.config.highlight.trailingSpaces and col >= lineCtx.trailingSpaceStart and
      ctx.decorates(lineCtx) and
      (rune == ' '.Rune or rune == TAB_CHAR or rune == FULLWIDTH_SPACE):
    patch = full(lineCtx.onSurface(trailingSpacesStyle()))
  for ccm in lineCtx.colorCodeMatches:
    if col >= ccm.startCol and col <= ccm.endCol:
      patch = full(ccm.style)
      break
  patch

proc linePatch(
    e: Editor, lineCtx: LineStyleContext, displayX, cursorDisplayCol: int
): StylePatch =
  ## Style of a cell past the line's text with no highlight over it. Priority:
  ## gitConflict > cursorLine > cursorColumn > lineBg > surface > none. Returns
  ## `noPatch` when the cell should keep `normalStyle()`.
  let line = e.lineOverlay(lineCtx)
  if line.isSome:
    return full(line.get)
  if e.cursorColumnApplies(displayX, cursorDisplayCol):
    return full(cursorColumnHighlightStyle())
  if lineCtx.lineBg.isSome:
    return bgOnly(lineCtx.surfaceBg(lineCtx.lineBg.get))
  if lineCtx.surface.isSome:
    return bgOnly(lineCtx.surface.get.style.bg)
  noPatch

proc fillBg(
    e: Editor, lineCtx: LineStyleContext, displayX, cursorDisplayCol: int
): ColorValue =
  ## What a cell past the line's text is on with no highlight over it.
  e.linePatch(lineCtx, displayX, cursorDisplayCol).bg.get(normalStyle().bg)

proc lineFillPatch(
    e: Editor,
    lineCtx: LineStyleContext,
    displayX: int,
    cursorDisplayCol: int,
    inVisualSelection, inSearchMatch: bool,
): StylePatch =
  ## Style of a cell past the line's text: the fill and the end-of-line
  ## virtual text. Priority: visualSelection > searchMatch > `linePatch`.
  template shown(tint: Style): Style =
    lineCtx.tintShown(tint, e.fillBg(lineCtx, displayX, cursorDisplayCol))

  if inVisualSelection:
    return full(
      if lineCtx.selectionIsYank:
        yankHighlightStyle().shown
      else:
        visualStyle().shown
    )
  if inSearchMatch:
    return full(getThemeStyle(lineCtx.searchColor).shown)
  e.linePatch(lineCtx, displayX, cursorDisplayCol)

proc appendEndOfLineVirtualText(
    e: Editor,
    buffer: var Buffer,
    ctx: RenderContext,
    lineCtx: LineStyleContext,
    startDisplayX, screenX, screenY: int,
): int =
  ## Collect end-of-line virtual text for `lineCtx.lineIndex` from the providers
  ## in `ctx` and draw it starting at `startDisplayX` (the display column just
  ## past the line's last real rune). Clipped at `ctx.windowRightEdge`. Returns
  ## the display column just past the drawn text (== `startDisplayX` when empty).
  ##
  ## Each cell keeps the chunk's foreground color but takes the line-fill
  ## background overlay (cursor line / cursor column / git conflict) so the
  ## virtual text shares the same background as the trailing fill — otherwise the
  ## current-line highlight stops at the real text and skips the hint.
  result = startDisplayX
  if ctx.virtualTextProviders.len == 0:
    return
  let vt = collectVirtualText(ctx.virtualTextProviders, lineCtx.lineIndex)
  if vt.endOfLine.len == 0:
    return
  for chunk in vt.endOfLine:
    let baseStyle = colorIndexToStyle(chunk.color)
    for (rune, _) in chunk.text.chars:
      let cellRune = sanitizeCellRune(rune)
      let w = runeWidth(cellRune)
      if w == 0:
        # Zero-width rune: fold into the preceding base cell, no advance. Skip
        # a leading mark whose base would be the real text, not virtual text.
        if result > startDisplayX:
          foldZeroWidthRune(buffer, screenX + result, screenY, cellRune)
        continue
      if screenX + result + w > ctx.windowRightEdge:
        return result
      let bgPatch = e.linePatch(lineCtx, result, ctx.cursorDisplayCol)
      let style =
        if bgPatch.bg.isSome:
          baseStyle.onBg(bgPatch.bg.get, chunk.color.hidesText)
        else:
          baseStyle
      buffer.setCell(screenX + result, screenY, cellRune, w, style)
      result += w

proc renderLineSegmentWithSelection*(
    e: Editor,
    textBuffer: TextBuffer,
    buffer: var Buffer,
    displayLine: string,
    screenX, screenY: int,
    lineIndex: int,
    startColumn: int,
    ctx: RenderContext,
    precomputed: LinePrecomputed,
    startCell = 0,
    leftCell = 0,
    wrapCell = 0,
) =
  ## Render a screen row of a line: `displayLine`, the line's text from
  ## column `startColumn`, and the cells after it to the window's right edge.
  ## The row of an empty line, or one scrolled sideways past the text, has an
  ## empty `displayLine`. When `displayLine` reaches the line's end, a
  ## selection over the line break shows in the next cell, and end-of-line
  ## virtual text (inlay hints, etc.) is drawn there before the trailing fill,
  ## followed by an empty search match at the line's end.
  ## `startCell` is the cell `displayLine` starts at, counted from where tabs
  ## are measured, and the row shows the cells from `leftCell` on. As Vim
  ## draws them, a character the left edge cuts shows its remaining cells, a
  ## tab's as blanks and a wide character's as `<`, and a wide character the
  ## right edge cuts shows as `>`. Cells past the right edge are not drawn.
  ## `wrapCell` is the line's cell a wrapped row starts at: tabs are measured
  ## from the row, but indentation guides from the line. Unused on a row that
  ## starts after the indent.
  ## ctx: RenderContext containing cursor position and selection information
  ## precomputed: indentInfo/lineCtx built from the line the caller holds and
  ##   shared across wrap segments of the same logical line. The caller is
  ##   responsible for having already called `updateHighlight`.

  # Aliases, not copies: the context's range seqs can be huge (hlsearch on a
  # long line) and a row is drawn per wrap segment.
  template indentInfo(): IndentInfo =
    precomputed.indentInfo

  template lineCtx(): LineStyleContext =
    precomputed.lineCtx

  let
    tabStop = e.state.tabStop(textBuffer)
    guideStep = e.state.effectiveShiftWidth(textBuffer)

  # Always render character by character to apply syntax highlighting.
  # `displayX` is the cell's column on the row, negative over the cells of a
  # character the left edge cuts; tabs are measured from `leftCell + displayX`.
  var
    displayX = startCell - leftCell
    # The line's cell the character starts at, kept up over the indent only:
    # after it, it stays at or past the indent's width.
    lineCell =
      if startColumn <= indentInfo.leadingWhitespaceEnd:
        wrapCell + startCell
      else:
        indentInfo.width
    afterFiller = false
    segWalk = SegmentWalk()

  # Templates capture displayX / screenX / screenY / e / ctx / lineCtx /
  # indentInfo / buffer from the enclosing scope. They are templates rather
  # than procs to avoid closure-capture overhead and to let displayX mutate
  # in place. Modifier union (vs. full replacement) is intentional: syntax
  # modifiers like Bold/Italic are preserved through char overrides.

  template showsGuide(offset = 0): bool =
    # Whether a guide stands `offset` cells into the character at `lineCell`.
    e.shouldShowIndentationGuide(indentInfo, lineCell + offset, guideStep)

  template styleAt(selection: VisualSelection, col, cell: int): CellStyle =
    # The style of character `col` drawn on row column `cell`, or -1 to leave
    # the cursor column out.
    e.getSelectionStyle(
      textBuffer,
      selection,
      BufferPosition(line: lineIndex, column: col),
      ctx.cursorCol,
      ctx.showsText,
      displayCol = cell,
      cursorDisplayCol = ctx.cursorDisplayCol,
      lineCtx = lineCtx,
      walk = segWalk,
    )

  template renderTabCell(col: int, style: CellStyle) =
    # Tab expands to N spaces up to the next tab stop. Each expanded cell
    # honors indentation-guide drawing; the spaces themselves use a style
    # that may carry the trailingSpaces override. A block's edge can cut the
    # tab, and Vim draws the cells outside the block unselected. A tab drawn
    # at another width than it takes on the line shows whole. The cursor
    # column shows over the one cell under it, as in Vim, so `style` and
    # `outsideStyle` leave it out.
    let
      spacesToNextTab = tabAdvance(leftCell + displayX, tabStop)
      patch = e.charOverridePatch(ctx, lineCtx, TAB_CHAR, col)
      shown = lineCtx.blockShown
      outsideBefore =
        if col == shown.columns.a and spacesToNextTab == shown.firstWidth:
          shown.leadCells
        else:
          0
      outsideAfter =
        if col == shown.columns.b and spacesToNextTab == shown.lastWidth:
          shown.trailCells
        else:
          0
      outsideStyle =
        if outsideBefore + outsideAfter > 0:
          styleAt(VisualSelection(), col, -1)
        else:
          style
      outsidePatch =
        if outsideBefore + outsideAfter > 0:
          e.charOverridePatch(ctx, lineCtx, TAB_CHAR, col, outside = true)
        else:
          patch
    for i in 0 ..< spacesToNextTab:
      let
        outside = i < outsideBefore or i >= spacesToNextTab - outsideAfter
        cellStyle =
          if e.cursorColumnApplies(displayX, ctx.cursorDisplayCol):
            let selection =
              if outside:
                VisualSelection()
              else:
                ctx.selection
            styleAt(selection, col, displayX)
          elif outside:
            outsideStyle
          else:
            style
      if displayX >= 0 and screenX + displayX < ctx.windowRightEdge:
        # On a wrapped row a tab can be drawn wider than it is on the line.
        # Drawn narrower, it leaves out the guides of the cells it lacks.
        if i < tabAdvance(lineCell, tabStop) and showsGuide(i):
          buffer.setCell(
            screenX + displayX, screenY, indentGuideSymbol(), 1, cellStyle.guideStyle
          )
        else:
          let cellPatch = if outside: outsidePatch else: patch
          buffer.setCell(
            screenX + displayX, screenY, " ", 1, cellStyle.style.merge(cellPatch)
          )
      displayX += 1

  template renderInvalidByteCell(rune: Rune, col: int, style: Style) =
    # Undecodable bytes are drawn as `<e3>` (the way vim shows them) so the
    # user can see which byte is there, not a replacement character
    # indistinguishable from one the file really holds.
    # The byte's own foreground over the line's background, the way the
    # indentation guide is drawn, so selection and cursor-line stay visible.
    let byteStyle = EditorColorPairIndex.invalidByte.onTint(style)
    for ch in invalidByteText(rune):
      if displayX >= 0 and screenX + displayX < ctx.windowRightEdge:
        buffer.setCell(screenX + displayX, screenY, $ch, 1, byteStyle)
      displayX += 1

  template renderNormalCell(rune: Rune, col: int, style: CellStyle) =
    let cellRune = sanitizeCellRune(rune)
    let width = charWidth(cellRune)
    if width == 0:
      # Zero-width rune (combining mark / ZWJ / variation selector): fold it
      # into the preceding base cell rather than writing a standalone cell the
      # next glyph would overwrite. displayX does not advance. Skip when this
      # cell starts the segment — its base, if any, is on the previous row —
      # or follows a filler standing for a cut base.
      if displayX > 0 and not afterFiller:
        foldZeroWidthRune(buffer, screenX + displayX, screenY, cellRune)
    elif displayX < 0 or screenX + displayX + width > ctx.windowRightEdge:
      # A wide character cut by an edge, drawn dim like the indentation guide.
      # As in Vim, `<` keeps the cell's background.
      let (filler, fillerStyle) =
        if displayX < 0:
          ("<", style.leftCutStyle)
        else:
          (">", lineCtx.rightCutStyle)
      for x in max(0, displayX) ..< displayX + width:
        if screenX + x < ctx.windowRightEdge:
          buffer.setCell(screenX + x, screenY, filler, 1, fillerStyle)
      displayX += width
      afterFiller = true
    elif cellRune == ' '.Rune and showsGuide():
      if screenX + displayX < ctx.windowRightEdge:
        buffer.setCell(
          screenX + displayX, screenY, indentGuideSymbol(), 1, style.guideStyle
        )
      displayX += 1
      afterFiller = false
    else:
      let renderStyle =
        style.style.merge(e.charOverridePatch(ctx, lineCtx, cellRune, col))
      if screenX + displayX < ctx.windowRightEdge:
        buffer.setCell(screenX + displayX, screenY, cellRune, width, renderStyle)
      displayX += width
      afterFiller = false

  template renderChar(rune: Rune, col: int, style: CellStyle) =
    if rune == TAB_CHAR:
      renderTabCell(col, style)
      afterFiller = false
    elif rune.isInvalidByteRune:
      renderInvalidByteCell(rune, col, style.style)
      afterFiller = false
    else:
      renderNormalCell(rune, col, style)

  var col = startColumn
  for (rune, _) in displayLine.chars:
    # A character the left edge cuts takes the style of its first drawn cell,
    # but a tab's cells take the cursor column one by one.
    let
      cell =
        if rune == TAB_CHAR:
          -1
        else:
          max(0, displayX)
      style = styleAt(ctx.selection, col, cell)
    renderChar(rune, col, style)
    if col <= indentInfo.leadingWhitespaceEnd:
      lineCell += rune.runeCells(lineCell, tabStop)
    col += 1

  # Whether the selection shows over the cell after the text, which virtual
  # text drawn there hides, as in Vim. Past `lineEnd`, the row was scrolled
  # sideways past the line's end and shows nothing of it.
  let
    reachesLineEnd = col == lineCtx.lineEnd
    textEndX = displayX
    selectedEndX =
      if col >= lineCtx.lineEnd and lineCtx.showsPastText(ctx.selection, col):
        displayX
      else:
        -1

  # Draw end-of-line virtual text (inlay hints, etc.) after the real text and
  # before the trailing fill, so the running displayX (and thus cursor-column /
  # cursor-line fill alignment) stays correct.
  if reachesLineEnd:
    displayX =
      e.appendEndOfLineVirtualText(buffer, ctx, lineCtx, displayX, screenX, screenY)

  # An empty search match at the line's end shows over the cell after the
  # virtual text there, unlike the selection, as in Vim.
  let
    matchesLineBreak = reachesLineEnd and lineCtx.searchRanges.isColumnInRanges(col)
    matchedEndX = if matchesLineBreak: displayX else: -1
    lastX = ctx.windowRightEdge - 1

  # With no cell left on the row, Vim shows the match over the row's last
  # cell, but not over a selected line break, nor on a line the cursor line
  # highlights. The right half of a wide character shows none of it.
  if matchesLineBreak and screenX + displayX > lastX and lastX >= screenX and
      selectedEndX < 0 and not e.cursorLineApplies(lineCtx):
    var last = buffer[lastX, screenY]
    if not last.isShadow:
      let lastCell = lastX - screenX

      template under(): ColorValue =
        if displayX == textEndX and col > startColumn:
          e.baseStyleWithOverlay(
            textBuffer,
            BufferPosition(line: lineIndex, column: col - 1),
            ctx.showsText,
            lastCell,
            ctx.cursorDisplayCol,
            lineCtx,
            segWalk,
          ).bg
        else:
          e.fillBg(lineCtx, lastCell, ctx.cursorDisplayCol)

      last.style = lineCtx.tintShown(getThemeStyle(lineCtx.searchColor), under())
      buffer[lastX, screenY] = last

  # Fill the rest of the line to the window right edge.
  # Always fill to clear stale content (e.g. old cursor line highlight).
  while screenX + displayX < ctx.windowRightEdge:
    let fillStyle = normalStyle().merge(
        e.lineFillPatch(
          lineCtx,
          displayX,
          ctx.cursorDisplayCol,
          inVisualSelection = displayX == selectedEndX,
          inSearchMatch = displayX == matchedEndX,
        )
      )
    buffer.setCell(screenX + displayX, screenY, " ", 1, fillStyle)
    displayX += 1

proc renderLineSegmentWithSelection*(
    e: Editor,
    textBuffer: TextBuffer,
    buffer: var Buffer,
    displayLine: string,
    screenX, screenY: int,
    lineIndex: int,
    startColumn: int,
    ctx: RenderContext,
    startCell = 0,
    leftCell = 0,
) =
  ## As the overload taking `precomputed`, building it from the line.
  # The highlight advancement budget is owned by `updateForFrame`; this
  # per-line path must not advance it further.
  let
    line = textBuffer.sharedLine(lineIndex)
    lineEnd = line.charLen
  e.renderLineSegmentWithSelection(
    textBuffer,
    buffer,
    displayLine,
    screenX,
    screenY,
    lineIndex,
    startColumn,
    ctx,
    e.linePrecomputed(
      textBuffer,
      lineIndex,
      line,
      lineEnd,
      ctx,
      showsLine = displayLine.len > 0 or startColumn == lineEnd,
    ),
    startCell,
    leftCell,
  )

proc fmtLineNum(
    state: EditorState, lineIndex, lineFromCursor: int, width: int
): string =
  if state.relativeLineNumbers:
    formatRelativeLineNumber(lineIndex, lineIndex - lineFromCursor, width)
  else:
    formatLineNumber(lineIndex, width)

proc renderWindowLineWrapped*(
    e: Editor,
    buffer: var Buffer,
    window: EditorWindow,
    lineNumOffset: int,
    ctx: RenderContext,
    screenY: var int,
    lineIndex: var int,
    visibleHeight: int,
    skipSegments: int = 0,
) =
  ## Render a single line with wrapping enabled.
  ## `skipSegments` drops the given number of leading wrap segments without
  ## advancing screenY (they are scrolled off the top, vim-style). Only the
  ## viewport's first logical line ever passes a non-zero value.
  let shared = window.buffer.sharedLine(lineIndex)
  template line(): untyped =
    shared.text

  let
    maxScreenY = visibleHeight
    actualScreenY = window.viewport.y + screenY
    sidebarWidth = e.calculateSidebarWidth(window)
    maxWidth = e.wrapWidth(window, lineNumOffset)
    lineCharLen = shared.charLen
    isCurrentLine = (lineIndex == window.cursor.line)
    # Apply currentNumber setting: highlight current line number only if enabled
    lineStyle =
      if isCurrentLine:
        currentLineStyle()
      else:
        lineNumStyle()
    lineNumScreenX = window.viewport.x + sidebarWidth

  if lineCharLen == 0:
    # Don't render if already past visible area
    if screenY >= maxScreenY:
      return
    # Empty line: the line number (if enabled) and the cells after its end
    if lineNumOffset > 0:
      let lineNumStr = e.state.fmtLineNum(lineIndex, ctx.lineFromCursor, lineNumOffset)
      if lineNumScreenX + lineNumStr.len <= buffer.area.width:
        buffer.setString(lineNumScreenX, actualScreenY, lineNumStr, lineStyle)
    let textScreenX = window.viewport.x + sidebarWidth + lineNumOffset
    if textScreenX < buffer.area.width:
      e.renderLineSegmentWithSelection(
        window.buffer,
        buffer,
        "",
        textScreenX,
        actualScreenY,
        lineIndex,
        0,
        ctx,
        precomputed = e.linePrecomputed(window.buffer, lineIndex, shared, 0, ctx),
      )
    inc screenY
    inc lineIndex
    return

  var
    startCharCol = 0
    startByteCol = 0
    wrapLineCount = 0

  # Don't render if already past visible area
  if screenY >= maxScreenY:
    return

  let tabStop = e.state.tabStop(window.buffer)

  # Skip leading wrap segments scrolled off the top (partial first line). Keep
  # wrapLineCount advancing so the resumed first visible row is treated as a
  # continuation row (blank line number, vim-style) rather than the first wrap.
  if skipSegments > 0:
    let skip = line.skipWrapRows(0, skipSegments, maxWidth, tabStop)
    startByteCol = skip.endByte
    startCharCol = skip.chars
    wrapLineCount = skip.skipped

  # Build per-logical-line state once for all on-screen wrap segments. Only the
  # current word needs where they end. The highlight was already advanced by
  # `updateForFrame` before the draw.
  let shownEnd =
    if e.looksForWord(window.buffer, ctx):
      line.skipWrapRows(startByteCol, maxScreenY - screenY, maxWidth, tabStop).endByte
    else:
      line.len
  let precomputed = e.linePrecomputed(
    window.buffer,
    lineIndex,
    shared,
    lineCharLen,
    ctx,
    shown = (startByteCol, startCharCol, shownEnd),
  )

  # The line's cell the row starts at, kept up over the indent only, so the text
  # of a long line is not measured.
  var wrapCell =
    if startCharCol <= precomputed.indentInfo.leadingWhitespaceEnd:
      line.displayWidthUpToWithTabs(startCharCol, tabStop)
    else:
      0

  while startCharCol < lineCharLen and screenY < maxScreenY:
    # Use byte-position-aware function to avoid O(n) skip per segment
    let
      (charCount, _, endBytePos) =
        displayWidthSubstrFromByte(line, startByteCol, maxWidth, tabStop)
      endCharCol = min(startCharCol + max(1, charCount), lineCharLen)
      actualEndByte = if endCharCol >= lineCharLen: line.len else: endBytePos
      displayLine = line[startByteCol ..< actualEndByte]
      textScreenX = window.viewport.x + sidebarWidth + lineNumOffset
      currentActualScreenY = window.viewport.y + screenY

    # Render line number for first wrap, empty space for others (if enabled)
    if lineNumOffset > 0:
      if wrapLineCount == 0:
        let lineNumStr =
          e.state.fmtLineNum(lineIndex, ctx.lineFromCursor, lineNumOffset)
        if lineNumScreenX + lineNumStr.len <= buffer.area.width:
          buffer.setString(lineNumScreenX, currentActualScreenY, lineNumStr, lineStyle)
      else:
        if lineNumScreenX + lineNumOffset <= buffer.area.width:
          let emptyLineNumStr = spaces(lineNumOffset)
          buffer.setString(
            lineNumScreenX, currentActualScreenY, emptyLineNumStr, lineNumStyle()
          )

    if displayLine.len > 0 and textScreenX < buffer.area.width:
      let displayCharCount = endCharCol - startCharCol
      if displayCharCount > 0:
        # Render with selection highlighting if in visual mode.
        # Append end-of-line virtual text only on the final wrap segment.
        e.renderLineSegmentWithSelection(
          window.buffer,
          buffer,
          displayLine,
          textScreenX,
          currentActualScreenY,
          lineIndex,
          startCharCol,
          ctx,
          precomputed = precomputed,
          wrapCell = wrapCell,
        )

    inc screenY
    inc wrapLineCount
    if startCharCol <= precomputed.indentInfo.leadingWhitespaceEnd:
      for (rune, _) in displayLine.chars:
        wrapCell += rune.runeCells(wrapCell, tabStop)
    startCharCol = endCharCol
    startByteCol = actualEndByte

    if screenY >= maxScreenY:
      break

  inc lineIndex

proc renderWindowLineNoWrap*(
    e: Editor,
    buffer: var Buffer,
    window: EditorWindow,
    lineNumOffset: int,
    ctx: RenderContext,
    screenY: int,
    lineIndex: int,
) =
  ## Render a single line without wrapping (horizontal scrolling)
  let shared = window.buffer.sharedLine(lineIndex)
  template line(): untyped =
    shared.text

  let
    actualScreenY = window.viewport.y + screenY
    sidebarWidth = e.calculateSidebarWidth(window)
    isCurrentLine = (lineIndex == window.cursor.line)
    # Apply currentNumber setting: highlight current line number only if enabled
    lineStyle =
      if isCurrentLine:
        currentLineStyle()
      else:
        lineNumStyle()
    lineNumScreenX = window.viewport.x + sidebarWidth

  # Render line number (if enabled)
  if lineNumOffset > 0:
    let lineNumStr = e.state.fmtLineNum(lineIndex, ctx.lineFromCursor, lineNumOffset)
    if lineNumScreenX + lineNumStr.len <= buffer.area.width:
      buffer.setString(lineNumScreenX, actualScreenY, lineNumStr, lineStyle)

  let
    textScreenX = window.viewport.x + sidebarWidth + lineNumOffset
    cellBudget = e.textAreaWidth(window, lineNumOffset)
  if textScreenX >= buffer.area.width or cellBudget <= 0:
    return

  # The row shows the line's cells from `leftCell` on, with tabs measured from
  # the line start.
  let
    leftCell = window.viewport.leftCell
    shown = line.shownFrom(leftCell, cellBudget, e.state.tabStop(window.buffer))
    lineEnd = shared.charLen
  e.renderLineSegmentWithSelection(
    window.buffer,
    buffer,
    line[shown.startByte ..< shown.endByte],
    textScreenX,
    actualScreenY,
    lineIndex,
    shown.column,
    ctx,
    precomputed = e.linePrecomputed(
      window.buffer,
      lineIndex,
      shared,
      lineEnd,
      ctx,
      showsLine = shown.startByte < line.len or shown.column == lineEnd,
      shown = (shown.startByte, shown.column, shown.endByte),
    ),
    startCell = shown.cell,
    leftCell = leftCell,
  )

proc renderWindowSidebar*(
    buffer: var Buffer,
    window: EditorWindow,
    sidebar: Sidebar,
    screenY: int,
    sidebarIndex: int,
    sidebarOffset: int,
) =
  ## Render a single line of the sidebar
  ## screenY: screen row offset from window.viewport.y
  ## sidebarIndex: index into sidebar.buffer (0-based)
  let actualScreenY = window.viewport.y + screenY

  if sidebarIndex >= 0 and sidebarIndex < sidebar.buffer.len:
    for x in 0 ..< sidebar.width:
      let
        item = sidebar.buffer[sidebarIndex][x]
        screenX = window.viewport.x + sidebarOffset + x
      if screenX < buffer.area.width and actualScreenY < buffer.area.height:
        buffer.setString(screenX, actualScreenY, item.text, item.style)

proc textRightEdge(e: Editor, window: EditorWindow): int =
  ## Absolute screen X of the right edge of the window's text, left of the
  ## scrollbar.
  window.viewport.x + window.viewport.width - e.calculateScrollbarWidth(window)

proc yankCoversFold(ctx: RenderContext, buffer: TextBuffer, fold: Fold): bool =
  ## Whether the lit yank took all of `fold`'s text. A block takes only cells.
  if not ctx.selectionIsYank or ctx.selection.kind == vskBlock:
    return false
  let (first, last) = ctx.selection.getSelectionRange()
  if first.line > fold.startLine or last.line < fold.endLine:
    return false
  ctx.selection.kind == vskLine or (
    (first.line < fold.startLine or first.column == 0) and
    (last.line > fold.endLine or last.column >= buffer.getLineLen(fold.endLine) - 1)
  )

proc renderFoldLine*(
    e: Editor,
    buffer: var Buffer,
    window: EditorWindow,
    lineNumOffset: int,
    ctx: RenderContext,
    screenY: int,
    fold: Fold,
) =
  ## Render a collapsed fold marker line (vim-style)
  let
    actualScreenY = window.viewport.y + screenY
    sidebarWidth = e.calculateSidebarWidth(window)
    lineNumScreenX = window.viewport.x + sidebarWidth
    textScreenX = window.viewport.x + sidebarWidth + lineNumOffset
    foldText = window.buffer.formatFoldText(fold)
    windowRightEdge = e.textRightEdge(window)

  # Render line number (if enabled)
  if lineNumOffset > 0:
    let
      lineNumStr = e.state.fmtLineNum(fold.startLine, ctx.lineFromCursor, lineNumOffset)
      style =
        if ctx.lineFromCursor == 0:
          currentLineStyle()
        else:
          lineNumStyle()
    if lineNumScreenX + lineNumStr.len <= buffer.area.width:
      buffer.setString(lineNumScreenX, actualScreenY, lineNumStr, style)

  # Render fold text
  if textScreenX < buffer.area.width:
    let maxWidth = windowRightEdge - textScreenX
    # Truncate by display width (not bytes or rune count) so multibyte/wide
    # characters are neither split nor allowed to overflow the window edge.
    let displayText =
      if maxWidth <= 0:
        ""
      elif foldText.displayWidth > maxWidth:
        let (fitChars, _) = foldText.displayWidthSubstr(0, maxWidth)
        foldText.charSubStr(0, fitChars)
      else:
        foldText
    let style =
      if ctx.yankCoversFold(window.buffer, fold):
        yankHighlightStyle().shownOver(foldStyle().bg)
      else:
        foldStyle()
    buffer.setString(textScreenX, actualScreenY, displayText, style)

proc rowLayoutOf(e: Editor, window: EditorWindow, lineNumOffset: int): RowLayout =
  ## Row walk context for a window, keyed on the width the renderer wraps at.
  initRowLayout(
    window.buffer,
    window.wrapCountCache,
    e.lineWrap,
    e.wrapWidth(window, lineNumOffset),
    e.state.tabStop(window.buffer),
  )

proc renderScrollbar*(
    e: Editor,
    buffer: var Buffer,
    window: EditorWindow,
    visibleHeight: int,
    lineNumOffset: int,
) =
  ## Render a scrollbar on the right edge of the window.
  ## Thumb size/position reflect actual display rows: collapsed folds count as
  ## one marker row and wrapped logical lines count as their wrap segments,
  ## so the thumb tracks what the viewport actually shows.
  let
    scrollbarWidth = e.calculateScrollbarWidth(window)
    scrollbarStartX = window.viewport.x + window.viewport.width - scrollbarWidth

  if visibleHeight <= 0 or scrollbarWidth <= 0:
    return

  let
    rl = e.rowLayoutOf(window, lineNumOffset)
    totalRows = rl.totalRows(window.buffer.len)

  if totalRows <= visibleHeight:
    return

  let
    rowsAbove =
      rl.totalRows(window.viewport.topLine) +
      (if e.lineWrap: window.viewport.topWrapOffset else: 0)
    thumbSize = max(1, (visibleHeight * visibleHeight) div totalRows)
    maxRowsAbove = totalRows - visibleHeight
    thumbPos =
      if maxRowsAbove > 0:
        clamp(
          (rowsAbove * (visibleHeight - thumbSize)) div maxRowsAbove,
          0,
          visibleHeight - thumbSize,
        )
      else:
        0

  for y in 0 ..< visibleHeight:
    let
      screenY = window.viewport.y + y
      isThumb = y >= thumbPos and y < thumbPos + thumbSize
      style =
        if isThumb:
          scrollbarThumbStyle()
        else:
          scrollbarTrackStyle()

    for col in 0 ..< scrollbarWidth:
      let screenX = scrollbarStartX + col
      if screenX < buffer.area.width and screenY < buffer.area.height:
        buffer.setCell(screenX, screenY, " ", 1, style)

proc renderRowMark(
    e: Editor,
    buffer: var Buffer,
    window: EditorWindow,
    ctx: RenderContext,
    screenY, line: int,
) =
  ## Draw a listing entry's mark (a Filer icon, a buffer's number, ...) left of
  ## its name, in the style of the name's first character.
  if line >= window.buffer.len:
    return
  let mark = window.rowMark(line)
  if mark.len == 0:
    return
  var walk = SegmentWalk()
  let
    lineCtx = e.newLineStyleContext(
      window.buffer, line, window.buffer.sharedLine(line), ctx, showsLine = false
    )
    style = e.baseStyleWithOverlay(
      window.buffer,
      BufferPosition(line: line, column: 0),
      ctx.showsText,
      -1,
      ctx.cursorDisplayCol,
      lineCtx,
      walk,
    )
  discard
    buffer.setCharString(window.viewport.x, window.viewport.y + screenY, mark, style)

proc renderWindow*(
    e: Editor,
    buffer: var Buffer,
    window: EditorWindow,
    lineNumOffset: int,
    isBottomWindow: bool,
    isActiveWindow: bool,
) =
  ## Render a single window with sidebar, line numbers and text content
  let
    lineCount = window.buffer.len
    reservedLines = e.calculateReservedLines(isBottomWindow)

    # Clamp to 0: on a tiny terminal the reserves can exceed the viewport
    visibleHeight = max(0, window.viewport.height - reservedLines)

  # Generate sidebar dynamically from buffer markers if enabled
  # Note: sidebar needs visibleHeight rows (screenY goes from 0 to visibleHeight)
  let maybeSidebar =
    if e.showSidebar:
      # When the git-diff gutter is active for a git-tracked file, it is the
      # authoritative (content-based) change indicator, so suppress the session
      # "modified lines" fallback. Both draw the same `~`/`+` glyphs, and the
      # session markers are history-based — they linger after the buffer is
      # edited back to match HEAD (git diff goes empty but the line stays
      # flagged), making it look like a stuck git marker. For non-git / untracked
      # files the git gutter shows nothing, so the session fallback is kept.
      let showSessionMarkers =
        e.showModifiedLines and
        not (e.showGitDiff and e.state.git.isBufferGitTracked(window.buffer))
      some(
        generateSidebarFromBuffer(
          window.buffer,
          window.viewport.topLine,
          visibleHeight,
          modifiedLines = window.buffer.modifiedLines,
          showModifiedLines = showSessionMarkers,
          bookmarks = window.buffer.bookmarks,
        )
      )
    else:
      none(Sidebar)

  # Fold skipping and wrap-segment counting come from the shared row walk, so
  # the painted rows, the screen cursor and the mouse hit-test agree by
  # construction.
  let rl = e.rowLayoutOf(window, lineNumOffset)

  # The cursor's column on its row, where the screen cursor is placed, or -1,
  # which no cell's column matches, when it is scrolled off the left.
  # The Filer's cursor is a whole row.
  let cursorDisplayCol =
    if window.modeState.kind == mskFiler:
      -1
    elif window.cursor.line < lineCount:
      let cellX = rl.cursorCell(
        window.cursor.line, window.cursor.column, window.viewport.leftCell,
        window.cursorOnTabEnd,
      ).cellX
      if cellX < 0: -1 else: cellX
    else:
      window.cursor.column

  # Create render context for this window
  let
    shown = e.shownSearchIn(window.buffer)
    yank = e.state.yankShownIn(window)
  var ctx = RenderContext(
    cursorLine: window.cursor.line,
    cursorCol: window.cursor.column,
    cursorDisplayCol: cursorDisplayCol,
    selection: window.visualSelection,
    blockArea:
      if window.mode == EditorMode.VisualBlock:
        window.buffer.blockArea(
          window.visualSelection, e.state.tabStop(window.buffer), measureWidest = false
        )
      else:
        BlockArea(),
    windowMode: window.mode,
    listing: window.showsListing,
    windowRightEdge: e.textRightEdge(window),
    isActiveWindow: isActiveWindow,
    search: shown.spec,
    searchLines: shown.lines,
    # Virtual text caches (inlay hints, ...) track the active buffer, so only
    # the active window draws them.
    virtualTextProviders:
      if isActiveWindow:
        e.buildVirtualTextProviders()
      else:
        @[],
  )

  if yank.isSome:
    ctx.selection = yank.get.selection
    ctx.blockArea = yank.get.area
    ctx.selectionIsYank = true

  # The frame budget for highlight advancement is owned solely by
  # `updateForFrame`; the draw pass must not advance re-parses, or the
  # per-window charges (N windows x 1000 lines) would bypass the budget.

  # A cursor in a closed fold is on the fold's row.
  let cursorRowLine = window.buffer.foldStart(window.cursor.line)
  var cursorIndex = -1
  for i, row in enumerate(
    rl.visibleLines(
      window.viewport.topLine, window.viewport.topWrapOffset, visibleHeight
    )
  ):
    if row.line == cursorRowLine:
      cursorIndex = i
      break

  for i, row in enumerate(
    rl.visibleLines(
      window.viewport.topLine, window.viewport.topWrapOffset, visibleHeight
    )
  ):
    ctx.lineFromCursor =
      if cursorIndex >= 0:
        i - cursorIndex
      else:
        row.line - cursorRowLine
    # sidebarIndex is 0-based index into sidebar buffer (based on logical line, not screen row)
    let
      sidebarIndex = row.line - window.viewport.topLine
      screenY = row.startRow

    if window.modeState.kind in RowMarkKinds:
      e.renderRowMark(buffer, window, ctx, screenY, row.line)
    elif maybeSidebar.isSome:
      renderWindowSidebar(buffer, window, maybeSidebar.get, screenY, sidebarIndex, 0)

    if row.fold.isSome:
      e.renderFoldLine(buffer, window, lineNumOffset, ctx, screenY, row.fold.get)
    elif e.lineWrap:
      # `renderWindowLineWrapped` advances its own screenY / lineIndex across the
      # segments it paints; the walk owns the next row, so the copies are dropped.
      var
        segScreenY = screenY
        segLine = row.line
      e.renderWindowLineWrapped(
        buffer,
        window,
        lineNumOffset,
        ctx,
        segScreenY,
        segLine,
        visibleHeight,
        skipSegments = row.skipSegments,
      )
    else:
      e.renderWindowLineNoWrap(buffer, window, lineNumOffset, ctx, screenY, row.line)

  # Render scrollbar on the right edge if enabled (file editing modes only)
  if e.calculateScrollbarWidth(window) > 0:
    e.renderScrollbar(buffer, window, visibleHeight, lineNumOffset)

proc renderWindowSeparator*(
    e: Editor, buffer: var Buffer, window: EditorWindow, isBottomWindow: bool
) =
  ## Draw the separators right of and below `window`, on the rows and columns
  ## left free next to it: a tiny terminal, or a status line toggled after the
  ## split, may leave none.
  let
    v = window.viewport
    windows = e.windowManager.windows
    sepX = v.x + v.width
    sepY = v.y + v.height
    rowBelow = windows.firstRowBelow(v, sepY - 1)
    columnRight = windows.firstColumnRight(v)
    hasRowBelow = rowBelow.isSome and sepY < rowBelow.get
    hasColumnRight = columnRight.isSome and sepX < columnRight.get

  if hasRowBelow and sepY < buffer.area.height:
    for x in v.x ..< min(sepX, buffer.area.width):
      buffer.setString(x, sepY, "─", separatorStyle())

  if hasColumnRight and sepX < buffer.area.width:
    # Down the window's text, and across the row below it to the next window.
    let endY =
      if hasRowBelow:
        sepY + 1
      else:
        sepY - e.calculateReservedLines(isBottomWindow)
    for y in v.y ..< min(endY, buffer.area.height):
      buffer.setString(sepX, y, "│", separatorStyle())
