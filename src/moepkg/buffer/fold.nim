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

## User-facing fold operations (vim-style manual folding).
## `FoldState` type and moving the folds across an edit live in `core.nim`
## because they are needed by `newTextBuffer` and the mutation helpers.

import std/[algorithm, options]

import core
import ../unicode_utils

proc setByHand(state: var FoldState, picks: openArray[int], closed: bool) =
  ## Open or close the folds at `picks` (ascending) by hand, as Vim's
  ## setManualFoldWin, one after another: each fold around one that goes by
  ## 'foldlevel' keeps how 'foldlevel' puts it by hand, and the folds right in
  ## it go by 'foldlevel'.
  for pick in picks:
    var chain: seq[int] # outer first
    var i = pick
    while i >= 0:
      chain.add i
      i = state.parentOf(i)
    var byLevel = false
    for k in countdown(chain.high, 0):
      let fold = chain[k]
      byLevel = byLevel or state.folds[fold].flag == ffLevel
      if byLevel:
        let depth = chain.len - k
        state.setFlag(fold, if depth > state.level: ffClosed else: ffOpen)
        for child in state.foldChildren(fold):
          state.setFlag(child, ffLevel)
    state.setFlag(pick, if closed: ffClosed else: ffOpen)

proc addFold*(
    state: var FoldState,
    startLine, endLine: int,
    collapsed: bool = true,
    collapsedText: Option[string] = none(string),
    source: FoldSource = fsManual,
): bool =
  ## Add a new fold. Returns true if successful, false if it conflicts with an
  ## existing fold.
  ## Folds are kept sorted by startLine (outer-first when start lines tie).
  ## Single-line folds (startLine == endLine) are allowed.
  ## Nested and disjoint folds are allowed; only *crossing* (partial overlap)
  ## folds are rejected, and an LSP range that repeats an LSP fold. Any other
  ## repeat nests, as Vim's `zf` does over a fold, so a refresh that re-adds
  ## the LSP folds keeps one a manual fold repeats. LSP servers only ever
  ## produce disjoint or properly-nested ranges, but the crossing guard stays
  ## for safety.
  ## collapsed: Whether the fold starts collapsed (default: true)
  ## collapsedText: Custom text to display when collapsed (from LSP)
  ## source: Origin of the fold (manual or LSP)
  if startLine > endLine or startLine < 0:
    return false

  for fold in state.folds:
    if fold.startLine > endLine:
      break
    if startLine == fold.startLine and endLine == fold.endLine and source == fsLsp and
        fold.source == fsLsp:
      return false
    let
      disjoint = endLine < fold.startLine or startLine > fold.endLine
      newContainsOld = startLine <= fold.startLine and endLine >= fold.endLine
      oldContainsNew = startLine >= fold.startLine and endLine <= fold.endLine
    # Allow disjoint and proper containment; reject crossing (partial overlap).
    if not (disjoint or newContainsOld or oldContainsNew):
      return false

  # Insert keeping the list sorted by startLine, and outer-first (larger endLine
  # first) when start lines tie, so lookups return the outermost fold first.
  var insertIdx = state.folds.len
  for i, fold in state.folds:
    if startLine < fold.startLine or
        (startLine == fold.startLine and endLine > fold.endLine):
      insertIdx = i
      break

  state.insertFoldAt(
    insertIdx,
    Fold(
      startLine: startLine,
      endLine: endLine,
      flag: if collapsed: ffClosed else: ffOpen,
      collapsedText: collapsedText,
      source: source,
    ),
  )
  # As asked even in a fold going by 'foldlevel', as Vim's foldCreate.
  state.setByHand([insertIdx], collapsed)
  return true

proc foldIndexAt*(state: FoldState, line: int): Option[int] =
  ## Index of the outermost fold containing `line`, if any.
  ## Returning an index (rather than a `ptr Fold`) is safe across mutations
  ## that grow the folds and reallocate their buffer.
  var outer = -1
  for i in state.foldsAround(line):
    outer = i
  if outer >= 0:
    return some(outer)

proc foldIndexAtInnermost*(state: FoldState, line: int): Option[int] =
  ## Index of the innermost fold containing `line`, if any: the one vim's
  ## open/close/toggle/delete at the cursor works on.
  let i = state.innermostFoldAt(line)
  if i >= 0:
    return some(i)

proc foldIndexAtStartLine*(state: FoldState, line: int): Option[int] =
  ## Index of the outermost fold that starts at `line`, if any.
  let i = state.folds.lowerBound(
    line,
    proc(fold: Fold, row: int): int =
      cmp(fold.startLine, row),
  )
  if i < state.folds.len and state.folds[i].startLine == line:
    return some(i)

proc getFoldAt*(state: FoldState, line: int): Option[Fold] =
  ## Get a copy of the fold containing `line` (if any). For read-only use.
  let idx = state.foldIndexAt(line)
  if idx.isSome:
    return some(state.folds[idx.get])

proc getFoldAtStartLine*(state: FoldState, line: int): Option[Fold] =
  ## Get a copy of the fold that starts at `line` (if any). For read-only use.
  let idx = state.foldIndexAtStartLine(line)
  if idx.isSome:
    return some(state.folds[idx.get])

proc getCollapsedFoldAt*(state: FoldState, line: int): Option[Fold] =
  ## The fold drawn closed that holds `line`: the outermost one, which hides
  ## the rest.
  let i = state.outermostClosedAt(line, drawn = true)
  if i >= 0:
    return some(state.folds[i])

proc isLineInCollapsedFold*(state: FoldState, line: int): bool =
  ## Check if a line is inside a collapsed fold (but not the start line)
  let fold = state.getCollapsedFoldAt(line)
  fold.isSome and line > fold.get.startLine

proc foldStart*(buffer: TextBuffer, line: int): int =
  ## The first line of the closed fold `line` is in, or `line`.
  let fold = buffer.foldState.getCollapsedFoldAt(line)
  if fold.isSome: fold.get.startLine else: line

proc foldEnd*(buffer: TextBuffer, line: int): int =
  ## The last line of the closed fold `line` is in, or `line`.
  let fold = buffer.foldState.getCollapsedFoldAt(line)
  if fold.isSome: fold.get.endLine else: line

proc endsInCollapsedFold*(state: FoldState, startLine, endLine: int): bool =
  ## True when either end line of the range lies in a collapsed fold. A fold the
  ## range only contains does not count: its lines are whole lines of the range
  ## anyway, so an operator keeps its shape across it, as in Vim.
  state.getCollapsedFoldAt(startLine).isSome or state.getCollapsedFoldAt(endLine).isSome

proc snapRangeToFolds*(
    state: FoldState, startLine, endLine: int
): tuple[startLine, endLine: int] =
  ## Widen an inclusive line range so every collapsed fold it touches is covered
  ## whole, as vim does. The folds drawn closed at either end are the
  ## outermost there, so no other one reaches past them. Does not modify the
  ## fold state.
  var
    lo = min(startLine, endLine)
    hi = max(startLine, endLine)
  let
    atLo = state.getCollapsedFoldAt(lo)
    atHi = state.getCollapsedFoldAt(hi)
  if atLo.isSome:
    lo = atLo.get.startLine
  if atHi.isSome:
    hi = atHi.get.endLine
  (lo, hi)

proc collapsedFoldIndexAt(state: FoldState, line: int): Option[int] =
  ## Index of the outermost collapsed fold containing `line`, even a one-line
  ## one, which is not drawn closed: the one Vim's zo opens.
  let i = state.outermostClosedAt(line)
  if i >= 0:
    return some(i)

proc foldIndexUnderCursor(state: FoldState, line: int): Option[int] =
  ## The fold a cursor on `line` is on, as Vim picks it: the collapsed fold
  ## drawn there, else the innermost one.
  result = state.collapsedFoldIndexAt(line)
  if result.isNone:
    result = state.foldIndexAtInnermost(line)

proc openFold*(state: var FoldState, line: int): bool =
  ## Open the collapsed fold drawn at `line`, so a fold nested in it, even one
  ## with the same range, takes another `zo`. Returns true only when a fold was
  ## opened, so callers can tell an already-open fold apart.
  let idx = state.collapsedFoldIndexAt(line)
  if idx.isSome:
    state.setByHand([idx.get], false)
    return true

proc closeFold*(state: var FoldState, line: int): bool =
  ## Close the innermost open fold at `line`, so a fold around a collapsed one
  ## still closes, as in Vim. One a collapsed fold hides is left alone. Returns
  ## true only when a fold was closed.
  var chain: seq[int]
  for i in state.foldsAround(line):
    chain.add i
  var best = -1
  # Outer first: a closed one hides those in it.
  for k in countdown(chain.high, 0):
    if state.isClosed(chain[k]):
      break
    best = chain[k]
  if best >= 0:
    state.setByHand([best], true)
    return true

proc openFoldRecursive*(state: var FoldState, line: int): bool =
  ## Open the collapsed fold drawn at `line` and every fold nested in it, as
  ## Vim's zO does. Open folds around `line` are left as they are. Returns
  ## true only when a fold was opened.
  let idx = state.collapsedFoldIndexAt(line)
  if idx.isNone:
    return false
  var picks: seq[int]
  for i in idx.get ..< state.subtreeEnd(idx.get):
    picks.add i
  state.setByHand(picks, false)
  return true

proc closeFoldRecursive*(state: var FoldState, line: int): bool =
  ## Close every fold containing `line`, as Vim's zC does. Returns true only
  ## when a fold was closed.
  var picks: seq[int]
  for i in state.foldsAround(line):
    picks.add i
    result = result or not state.isClosed(i)
  picks.reverse
  state.setByHand(picks, true)

proc deleteFold*(state: var FoldState, line: int): bool =
  ## Delete the fold under the cursor: the collapsed one drawn at `line`, else
  ## the innermost. Returns true if a fold was deleted. The folds right in one
  ## going by 'foldlevel' go on so, as Vim's deleteFoldEntry.
  let idx = state.foldIndexUnderCursor(line)
  if idx.isNone:
    return false
  state.deleteFoldAt(idx.get)
  return true

proc openFoldsInRange*(state: var FoldState, startLine, endLine: int): bool =
  ## Open every collapsed fold overlapping the inclusive line range
  ## [min(startLine, endLine), max(startLine, endLine)]. Returns true if any
  ## fold was opened. Used so range edits (visual mode, :s, :d) never modify
  ## lines hidden inside a collapsed fold. None is with 'nofoldenable', as
  ## Vim's foldOpenCursor.
  if state.disabled:
    return false
  let
    lo = min(startLine, endLine)
    hi = max(startLine, endLine)
  # The folds overlapping the range: those holding `lo` and starting above
  # it, and those starting in it.
  var picks: seq[int]
  for i in state.foldsAround(lo):
    if state.folds[i].startLine < lo and state.isClosed(i):
      picks.add i
  picks.reverse
  let first = state.folds.lowerBound(
    lo,
    proc(fold: Fold, row: int): int =
      cmp(fold.startLine, row),
  )
  for i in first ..< state.folds.len:
    if state.folds[i].startLine > hi:
      break
    if state.isClosed(i):
      picks.add i
  if picks.len > 0:
    state.setByHand(picks, false)
    return true

proc deepestNesting*(state: FoldState): int =
  ## The deepest fold nesting, 0 without folds (Vim's getDeepestNesting).
  for depth in state.foldDepths:
    result = max(result, depth)

proc applyFoldLevel*(state: var FoldState, level: int) =
  ## Set 'foldlevel' to `level` and put every fold on it, closing those nested
  ## deeper and opening the rest, as Vim's newFoldLevel.
  state.level = level
  state.setAllFlags(ffLevel)

proc deleteAllFolds*(state: var FoldState) =
  ## Delete all folds (zD command)
  state.clearFolds()

proc getNextVisibleLine*(state: FoldState, line: int, maxLine: int): int =
  ## Get the next visible line after a folded region
  ## If line is inside a collapsed fold, skip to the line after the fold
  let fold = state.getCollapsedFoldAt(line)
  if fold.isSome:
    return min(fold.get.endLine + 1, maxLine)
  return line

proc formatFoldText*(b: TextBuffer, fold: Fold): string =
  ## Format the display text for a collapsed fold (vim-style)
  ## Example: "+-- 10 lines: func foo() {...}"
  ## If LSP provided collapsedText, use it instead of generating preview
  let lineCount = fold.endLine - fold.startLine + 1

  # Use LSP-provided collapsedText if available
  if fold.collapsedText.isSome and fold.collapsedText.get.len > 0:
    result = "+-- " & $lineCount & " lines: " & fold.collapsedText.get
  else:
    let preview = b.getLine(fold.startLine).truncateToCharsWithSuffix(40)
    result = "+-- " & $lineCount & " lines: " & preview

proc setFoldMethod*(b: TextBuffer, foldMethod: FoldMethod) =
  ## Set 'foldmethod'. Leaving indent keeps the folds as manual ones, as Vim
  ## does; going to indent makes them from the text at the next sync, each
  ## kept open or closed as the fold it overlaps.
  if b.foldMethod == foldMethod:
    return
  b.foldMethod = foldMethod
  b.foldState.indentKey = IndentFoldKey()
  if foldMethod != fmIndent:
    b.foldState.relabelFolds(fsIndent, fsManual)
