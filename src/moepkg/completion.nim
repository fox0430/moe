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

## Auto-completion system for Insert mode
##
## This module provides buffer word completion and LSP completion functionality.
## It collects words from the current buffer and/or LSP server and presents them
## in a popup menu for selection.

import
  std/[
    algorithm, sequtils, strutils, unicode, sets, tables, options, json, os, monotimes,
    times,
  ]

import pkg/jsony

import celina_backend as celina

import
  buffer, word_dictionary, command_completion, config_schema, fuzzy_match, color,
  popup_render, unicode_utils, shell_completion, highlight, path_key
import syntax/[tokenizer, syntax_shelllike]
import types/popup_size
import lsp/protocol/types as lspTypes

export lspTypes

type
  CompletionState* = enum
    ## Whether a list is under way. Waiting for the server is `lspRequestId`.
    csIdle ## No list
    csActive ## A list, possibly filtered down to nothing

  CompletionSource* = enum
    csBuffer ## From buffer words
    csLsp ## From LSP server
    csKeyword ## From language keywords
    csFilePath ## From file system paths
    csConfigSchema ## From the moerc.toml schema
    csVariable ## From shell variable names

  CompletionEntry* = object ## A single completion entry
    word*: string ## The word to insert
    label*: string ## Text shown in the popup (falls back to `word` when empty)
    matchScore*: int ## Score for sorting (higher = better match)
    source*: CompletionSource ## Where this entry came from
    kind*: Option[CompletionItemKind] ## LSP completion kind (function, variable, etc.)
    detail*: Option[string] ## LSP detail (e.g., type signature)
    documentation*: Option[string] ## LSP documentation
    textEdit*: Option[TextEdit] ## LSP textEdit for range-based replacement
    additionalTextEdits*: Option[seq[TextEdit]] ## Additional edits to apply
    isSnippet*: bool ## True when the insert text is an LSP snippet (placeholders)
    filterText*: string ## LSP filterText for matching (falls back to label/word)
    sortText*: string ## LSP sortText for ordering (falls back to label/word)
    lspItemIndex*: int ## Index into lspItems (-1 = not from LSP)

  CompletionMenu* = object ## Completion popup state
    entries*: seq[CompletionEntry] ## Replaced with `setEntries`
    columns: Option[MenuColumns] ## Widths of `entries`, once a fit measured them
    selectedIndex*: int ## Currently selected item (0-based)
    scrollOffset*: int ## For scrolling long lists
    maxVisible*: int ## Max items to show (default: 10)
    position*: PopupPosition ## Where the last fit put the window
    prefix*: string ## Current filter prefix
    triggerBufferId: BufferId ## Buffer where completion was triggered
    triggerLine*: int ## Line where completion was triggered
    triggerCol*: int ## Column where completion was triggered
    hasSelection*: bool ## True after first Tab press (enables auto-insert)

  DocPanel* = object ## Documentation panel display state
    lines*: seq[string] ## Text lines to display
    scrollOffset*: int ## Current vertical scroll offset
    visible*: bool ## Whether the panel is visible
    rows: seq[string] ## `lines` wrapped by the last fit, as far as they show
    position*: PopupPosition ## Where the last fit put it; no width when no room

  CompletionManager* = ref object ## Manages completion state and operations
    state*: CompletionState
    menu*: CompletionMenu
    docPanel*: DocPanel ## Documentation panel for selected item
    allWords*: seq[string] ## All collected words from buffer
    counted: Table[BufferId, CountedWords]
      ## Words of the buffers completion reads, which follow each change made
      ## to them while that costs less than reading them again.
    wordScans: int ## Times a buffer was read whole for its words
    lspRequestId*: Option[int] ## Pending LSP request ID
    lspRequestBufferId*: BufferId ## Buffer the pending request was sent for
    cancelLspRequest*: proc(requestId: int)
      ## Tells the server a request is no longer wanted. Nil without LSP.
    lspItems*: seq[CompletionItem]
      ## Raw LSP completion items for the word at the trigger
    lspOnlyAfterDot: bool
    lspResponseReceived: bool
    otherBuffers*: seq[TextBuffer]
      ## Other FileEditMode buffers for multi-buffer completion
    schemaEntries*: seq[CompletionEntry]
      ## moerc.toml schema candidates for the triggered position.
    inShellVariable*: bool
      ## Only shell variable names are offered, set by `refreshBufferWords`.
    environmentWords*: HashSet[string]
      ## Environment variable names offered after a shell `$`, excluding the
      ## word at the cursor.
    isPathCompletion*: bool ## Whether currently in path completion mode
    pathBasePath*: string ## Base directory for resolving relative paths
    pathOriginalPrefix*: string ## Full path prefix typed so far (e.g. "./src/")
    lastLspRequestTime*: MonoTime ## Time of last LSP completion request
    isIncomplete*: bool ## Whether last LSP completion list was incomplete
    lastLspPrefix*: string ## Prefix used for last LSP request
    resolvedIndex*: int ## Index of item being resolved

  CountedWords = ref object
    ## A buffer's words, each with how often it has it, so an edit can take
    ## out the words it removed.
    textId: int64 ## The text they are counted for
    counts: CountTable[string]
    variableUses: CountTable[string]
      ## Shell keywords used as variables, with their counts.
    scanned: int ## Bytes read counting the text whole
    followed: int ## Bytes read following changes since completion last used them

  PopupPosition* = object
    x*, y*: int
    width*, height*: int

  SnippetStopOffset* = object ## A tabstop located inside the expanded snippet text.
    num*: int ## Tabstop number; 0 is the final stop.
    offset*: int ## Character offset of the stop within the expanded text.
    len*: int ## Character length of the placeholder default (0 for bare `$n`).

  SnippetParse = object
    text: string
    finalStop: int ## character offset of `$0` (the final stop), or -1 if absent
    firstStopNum: int ## lowest tabstop number seen (>=1), high(int) if none
    firstStopOffset: int ## character offset of that lowest-numbered stop, or -1
    stops: seq[SnippetStopOffset] ## every stop in source order (mirrors kept)

const
  DefaultMaxVisible* = 10
  MinWordLength* = 2 ## Minimum word length to collect
  MinPrefixLength* = 1 ## Minimum prefix length to trigger (manual)
  AutoTriggerPrefixLength* = 1 ## Minimum prefix length for auto-trigger
  MinPopupWidth* = 15 ## Minimum popup width
  MaxPopupWidth* = 80 ## Maximum popup width
  DefaultWidthLimits* = MenuWidthLimits(min: MinPopupWidth, max: MaxPopupWidth)
  MaxDetailWidth* = 30 ## Maximum detail column width without a configured maximum
  PopupPadding* = 2 ## Padding inside popup (left + right)
  LspDebounceMs* = 100 ## Debounce interval for LSP completion requests
  DocPanelMaxWidth* = 60 ## Maximum width of documentation panel
  DocPanelMinWidth* = 20 ## Minimum width of documentation panel
  DocPanelMaxVisibleLines* = 10 ## Maximum visible lines in doc panel

# Styles are derived from the current theme on each call so that theme changes
# (and the theme being loaded after this module is initialized) are reflected.

# Documentation panel
proc docPanelNormalStyle*(): Style =
  getThemeStyle(EditorColorPairIndex.popupWindow)

proc docPanelBorderStyle*(): Style =
  getThemeStyle(EditorColorPairIndex.popupWindowBorder)

proc docPanelScrollStyle*(): Style =
  getThemeStyle(EditorColorPairIndex.popupWindowScrollBar)

proc popupNormalStyle*(): Style =
  getThemeStyle(EditorColorPairIndex.popupWindow)

proc popupSelectedStyle*(): Style =
  getThemeStyle(EditorColorPairIndex.popupWinCurrentLine)

proc popupDetailStyle*(): Style =
  getThemeStyle(EditorColorPairIndex.popupWindowDetail)

proc popupSelectedDetailStyle*(): Style =
  ## Detail text on the selected row: the detail style over the current line's
  ## background, plus its modifiers.
  let row = getThemeStyle(EditorColorPairIndex.popupWinCurrentLine)
  result = EditorColorPairIndex.popupWindowDetail.readableOnTint(row)
  result.modifiers = result.modifiers + row.modifiers

proc popupBorderStyle*(): Style =
  getThemeStyle(EditorColorPairIndex.popupWindowBorder)

# Forward declaration
proc cancelCompletion*(mgr: CompletionManager)

iterator wordSpans(line: string): Slice[int] =
  ## The bytes of every word of `line` at least `MinWordLength` bytes long.
  ## Walks the line in place: a long line is costly to split into a seq.
  # Use `chars` like the buffer does, so invalid bytes don't borrow
  # neighbours. Carrier runes aren't word chars, so a word is never cut
  # through one.
  var
    bytePos = 0
    wordStart = 0
  for (r, size) in line.chars:
    if not r.isWordChar:
      if bytePos - wordStart >= MinWordLength:
        yield wordStart ..< bytePos
      wordStart = bytePos + size
    bytePos += size

  # Don't forget the last word
  if bytePos - wordStart >= MinWordLength:
    yield wordStart ..< bytePos

proc extractWords*(line: string): seq[string] =
  ## Extract all words from a line
  for span in line.wordSpans:
    result.add(line[span])

proc runBeforeColumn(
    line: string, col: int, isMember: proc(r: Rune): bool {.nimcall.}
): Slice[int] =
  ## The bytes of the run of `isMember` characters that ends at character
  ## `col`, or `-1 .. -1` when `col` is past the end of the line. Walks back
  ## from the column, so it costs the byte search for `col` plus the run.
  if col <= 0:
    return 0 ..< 0
  let endByte = line.columnByte(col)
  if endByte < 0:
    return -1 .. -1
  var runStart = endByte
  while runStart > 0:
    let c = line[runStart - 1]
    if c.uint8 < 0x80'u8:
      # An ASCII byte is a whole character: no search for its start.
      if not Rune(c.ord).isMember:
        break
      dec runStart
    else:
      let prev = line.prevCharStart(runStart)
      if not line.charAtByte(prev)[0].isMember:
        break
      runStart = prev
  runStart ..< endByte

proc extractWordAtPosition*(line: string, col: int): string =
  ## Extract the word at the given column position
  ## Returns the word that the cursor is on or just after
  if line.len == 0 or col < 0:
    return ""

  # `col` is a buffer column, so the characters must be counted the same way.
  let before = line.runBeforeColumn(col, isWordChar)
  if before.a < 0:
    return ""

  # Find word end (go forward from col)
  var endByte = before.b + 1
  while endByte < line.len:
    let (r, size) = line.charAtByte(endByte)
    if not r.isWordChar:
      break
    endByte += size

  # Sliced out of the line rather than rebuilt from runes: `$` on an
  # undecodable byte would emit invalid UTF-8.
  line[before.a ..< endByte]

proc extractPrefixBeforeCursor*(line: string, col: int): string =
  ## Extract the word prefix before the cursor
  ## This is used to filter completions
  if line.len == 0 or col <= 0:
    return ""

  # `col` is a buffer column, so the characters must be counted the same way.
  let before = line.runBeforeColumn(col, isWordChar)
  if before.a < 0:
    return ""

  # Sliced, not rebuilt from runes (see `extractWordAtPosition`).
  line[before]

proc prefixBeforeCursor*(buffer: TextBuffer, line, col: int): string =
  ## `extractPrefixBeforeCursor` on a buffer line. The line is freed on
  ## return: a temporary in the caller would live to the end of the caller.
  extractPrefixBeforeCursor(buffer.getLine(line), col)

proc wordAtPosition(buffer: TextBuffer, line, col: int): string =
  ## `extractWordAtPosition` on a buffer line, freed on return (see
  ## `prefixBeforeCursor`).
  extractWordAtPosition(buffer.getLine(line), col)

proc isPathChar*(r: Rune): bool =
  ## Check if a rune is part of a file path
  ## Includes alphanumeric, underscore, dash, dot, slash, tilde
  let c = r.int32
  if c < 0x80:
    # ASCII first, as in `isWordChar`: `isAlpha` binary-searches even for ASCII.
    return
      c in 'a'.ord .. 'z'.ord or c in 'A'.ord .. 'Z'.ord or c in '0'.ord .. '9'.ord or
      c == '_'.ord or c == '-'.ord or c == '.'.ord or c == '/'.ord or c == '~'.ord
  r.isAlpha

proc extractPathPrefixBeforeCursor*(line: string, col: int): string =
  ## Extract the path prefix before the cursor position.
  ## Scans backwards from cursor collecting path characters.
  ## Returns the path prefix only if it contains a '/' character,
  ## otherwise returns empty string (not a path context).
  if line.len == 0 or col <= 0:
    return ""

  # `col` is a buffer column, so the characters must be counted the same way.
  let before = line.runBeforeColumn(col, isPathChar)
  if before.a < 0:
    return ""

  # Sliced, not rebuilt from runes (see `extractWordAtPosition`).
  let prefix = line[before]

  # Only return as path prefix if it contains a slash
  if '/' in prefix:
    return prefix
  else:
    return ""

proc pathPrefixBeforeCursor*(buffer: TextBuffer, line, col: int): string =
  ## `extractPathPrefixBeforeCursor` on a buffer line, freed on return (see
  ## `prefixBeforeCursor`).
  extractPathPrefixBeforeCursor(buffer.getLine(line), col)

proc collectWordSet(
    buffer: TextBuffer, otherBuffers: seq[TextBuffer]
): HashSet[string] =
  ## Unique words from `buffer` and every distinct buffer in `otherBuffers`.
  ## The word under the cursor is not excluded here — callers drop it from the
  ## returned set when they need to.
  result = initHashSet[string]()
  var seen = initHashSet[BufferId]()
  seen.incl(buffer.id)
  for lineIdx in 0 ..< buffer.len:
    let line = buffer.getLine(lineIdx)
    for span in line.wordSpans:
      result.incl(line[span])

  # Collect words from other open FileEditMode buffers, scanning each distinct
  # buffer once (the same buffer can appear in multiple split windows).
  for otherBuf in otherBuffers:
    if otherBuf.id in seen:
      continue
    seen.incl(otherBuf.id)
    for lineIdx in 0 ..< otherBuf.len:
      let line = otherBuf.getLine(lineIdx)
      for span in line.wordSpans:
        result.incl(line[span])

proc collectBufferWords*(
    buffer: TextBuffer, excludePos: BufferPosition, otherBuffers: seq[TextBuffer] = @[]
): seq[string] =
  ## Collect all unique words from the current buffer and other open buffers.
  ## Excludes the word at the current cursor position. Order is unspecified;
  ## callers rank the entries by match score downstream.
  var wordSet = collectWordSet(buffer, otherBuffers)

  let currentWord = wordAtPosition(buffer, excludePos.line, excludePos.column)
  if currentWord.len > 0:
    wordSet.excl(currentWord)

  result = wordSet.toSeq

# Completion menu operations

proc setEntries*(menu: var CompletionMenu, entries: sink seq[CompletionEntry]) =
  ## Replace the entries and forget the widths measured for the old ones.
  menu.entries = entries
  menu.columns = none(MenuColumns)

proc newCompletionManager*(): CompletionManager =
  ## Create a new completion manager
  CompletionManager(
    state: csIdle,
    menu: CompletionMenu(
      entries: @[],
      selectedIndex: 0,
      scrollOffset: 0,
      maxVisible: DefaultMaxVisible,
      prefix: "",
      triggerLine: 0,
      triggerCol: 0,
    ),
    allWords: @[],
    lspRequestId: none(int),
    lspItems: @[],
    isPathCompletion: false,
    pathBasePath: "",
    pathOriginalPrefix: "",
  )

proc dropLspRequest(mgr: CompletionManager) =
  ## Forget the in-flight request, and stop the server's work on it.
  if mgr.lspRequestId.isSome and not mgr.cancelLspRequest.isNil:
    mgr.cancelLspRequest(mgr.lspRequestId.get)
  mgr.lspRequestId = none(int)

proc dropLspState*(mgr: CompletionManager) =
  ## Forget the server's candidates and the request asking for them.
  mgr.dropLspRequest()
  mgr.lspItems = @[]
  mgr.lspOnlyAfterDot = false
  mgr.lspResponseReceived = false
  mgr.isIncomplete = false
  mgr.lastLspPrefix = ""
  mgr.lastLspRequestTime = default(MonoTime)
  # A resolve in flight is for an entry of the dropped list.
  mgr.resolvedIndex = -1

proc extendsAskedText(mgr: CompletionManager, typed: string): bool =
  ## `typed` extends the text the server was asked about, if any.
  typed.startsWith(mgr.lastLspPrefix)

proc lspListCovers(mgr: CompletionManager, typed: string): bool =
  ## The server's answer, held or awaited, has every match for `typed`, so it
  ## is narrowed rather than asked for again.
  not mgr.isIncomplete and mgr.extendsAskedText(typed)

proc setTrigger(
    mgr: CompletionManager, bufferId: BufferId, line, column: int, typed: string
) =
  ## Start the completed word at (line, column), with `typed` before the cursor.
  ## The server's candidates and their edit ranges are for the text they were
  ## asked for, so they go when the word moves or no longer extends that text.
  if mgr.menu.triggerBufferId != bufferId or mgr.menu.triggerLine != line or
      mgr.menu.triggerCol != column or not mgr.extendsAskedText(typed):
    mgr.dropLspState()
  mgr.menu.triggerBufferId = bufferId
  mgr.menu.triggerLine = line
  mgr.menu.triggerCol = column

proc getDocumentationText(doc: JsonNode): Option[string] =
  ## Extract documentation text from LSP documentation field
  if doc.isNil:
    return none(string)

  case doc.kind
  of JString:
    return some(doc.getStr)
  of JObject:
    # MarkupContent
    if doc.hasKey("value"):
      return some(doc["value"].getStr)
  else:
    discard
  return none(string)

proc matchingBrace(body: string, openIdx: int): int =
  ## Return the index of the '}' matching the '{' at openIdx, honoring nesting
  ## and `\}` escapes. Returns -1 if unbalanced.
  var depth = 0
  var j = openIdx
  while j < body.len:
    let ch = body[j]
    if ch == '\\' and j + 1 < body.len:
      j += 2
      continue
    if ch == '{':
      inc depth
    elif ch == '}':
      dec depth
      if depth == 0:
        return j
    inc j
  return -1

const
  ## How deep `${n:...}` placeholder defaults are expanded recursively. Real
  ## snippets nest a few levels at most; a crafted one can nest without bound
  ## (`${1:${1:...}}`) and exhaust the stack, so stop descending past this.
  MaxSnippetNestingDepth = 32

proc parseSnippet(body: string, depth = 0): SnippetParse =
  ## Recursive worker for expandSnippet. Walks the snippet body once, building
  ## the plain text and recording cursor-stop offsets (the final `$0` and the
  ## lowest-numbered tabstop). Placeholder defaults are parsed recursively so a
  ## stop nested inside a `${n:...}` default is honored, bounded by
  ## MaxSnippetNestingDepth.
  result =
    SnippetParse(text: "", finalStop: -1, firstStopNum: high(int), firstStopOffset: -1)
  var i = 0
  let n = body.len

  template recordStop(num, pos: int) =
    if num == 0:
      if result.finalStop < 0:
        result.finalStop = pos
    elif num >= 1 and num < result.firstStopNum:
      result.firstStopNum = num
      result.firstStopOffset = pos

  while i < n:
    let c = body[i]
    if c == '\\' and i + 1 < n and body[i + 1] in {'$', '}', '\\'}:
      result.text.add(body[i + 1])
      i += 2
    elif c == '$' and i + 1 < n and body[i + 1] == '{':
      let closeIdx = matchingBrace(body, i + 1)
      if closeIdx < 0:
        result.text.add(c) # malformed — emit literally
        inc i
      else:
        let inner = body[i + 2 ..< closeIdx]
        var k = 0
        while k < inner.len and inner[k] in {'0' .. '9'}:
          inc k
        var default = ""
        let colonPos = inner.find(':')
        if colonPos >= 0:
          default = inner[colonPos + 1 ..^ 1]
        let pos = result.text.charLen
        # Numbered tabstop / placeholder. Guard parseInt against an
        # overflowing digit run from a malformed snippet (-1 => ignore).
        let num =
          if k > 0:
            try:
              parseInt(inner[0 ..< k])
            except ValueError:
              -1
          else:
            -1
        if num >= 0:
          recordStop(num, pos)
        var defaultLen = 0
        if default.len > 0:
          if depth < MaxSnippetNestingDepth:
            # Expand the default, lifting any stop nested inside it to our coords.
            let sub = parseSnippet(default, depth + 1)
            if sub.finalStop >= 0 and result.finalStop < 0:
              result.finalStop = pos + sub.finalStop
            if sub.firstStopOffset >= 0 and sub.firstStopNum < result.firstStopNum:
              result.firstStopNum = sub.firstStopNum
              result.firstStopOffset = pos + sub.firstStopOffset
            defaultLen = sub.text.charLen
            if num >= 0:
              result.stops.add(
                SnippetStopOffset(num: num, offset: pos, len: defaultLen)
              )
            for s in sub.stops:
              result.stops.add(
                SnippetStopOffset(num: s.num, offset: pos + s.offset, len: s.len)
              )
            result.text.add(sub.text)
          else:
            # Too deep: keep the default verbatim and stop descending. Cursor
            # stops inside the unexpanded part are lost, which is preferable to
            # a stack overflow from a hostile snippet.
            defaultLen = default.charLen
            if num >= 0:
              result.stops.add(
                SnippetStopOffset(num: num, offset: pos, len: defaultLen)
              )
            result.text.add(default)
        elif num >= 0:
          result.stops.add(SnippetStopOffset(num: num, offset: pos, len: 0))
        i = closeIdx + 1
    elif c == '$' and i + 1 < n and body[i + 1] in {'0' .. '9'}:
      var k = i + 1
      while k < n and body[k] in {'0' .. '9'}:
        inc k
      let num =
        try:
          parseInt(body[i + 1 ..< k])
        except ValueError:
          -1
      if num >= 0:
        recordStop(num, result.text.charLen)
        result.stops.add(
          SnippetStopOffset(num: num, offset: result.text.charLen, len: 0)
        )
      i = k
    elif c == '$' and i + 1 < n and
        (body[i + 1] == '_' or body[i + 1] in {'a' .. 'z', 'A' .. 'Z'}):
      # Bare `$VAR` variable (e.g. $TM_FILENAME). We don't expand snippet
      # variables, so skip the name and drop it to empty — matching the
      # unknown-`${VAR}` handling above instead of leaking a literal `$VAR`.
      var k = i + 1
      while k < n and (
        body[k] == '_' or body[k] in {'a' .. 'z', 'A' .. 'Z', '0' .. '9'}
      )
      :
        inc k
      i = k
    else:
      result.text.add(c)
      inc i

proc expandSnippet*(body: string): tuple[text: string, cursorOffset: int] =
  ## Expand an LSP snippet body (insertTextFormat == Snippet) into plain text
  ## plus the character offset where the cursor should land.
  ##
  ## Minimal support — produces the resulting text and a single primary cursor
  ## position only; there is no multi-tabstop Tab navigation:
  ## - `\$`, `\}`, `\\` are unescaped to literal `$`, `}`, `\`.
  ## - `$0` / `${0}` / `${0:default}` is the final stop (cursor lands here).
  ## - `${n:default}` (n>=1) keeps `default`; `$n` / `${n}` become empty.
  ## - Cursor preference: `$0` if present, else the lowest-numbered stop, else
  ##   the end of the text. A stop nested inside a placeholder default counts.
  ## - Unknown `${VAR}` / `${VAR:default}` and bare `$VAR` drop to `default`
  ##   (or empty); variables are not expanded.
  let p = parseSnippet(body)
  let cursorOffset =
    if p.finalStop >= 0:
      p.finalStop
    elif p.firstStopOffset >= 0:
      p.firstStopOffset
    else:
      p.text.charLen
  (p.text, cursorOffset)

proc expandSnippetWithStops*(
    body: string
): tuple[text: string, stops: seq[SnippetStopOffset]] =
  ## Expand an LSP snippet body into plain text plus the full tabstop list for
  ## Tab-cycling. Same expansion rules as expandSnippet, with stops normalized
  ## for navigation:
  ## - Sorted by tabstop number ascending; `$0` (the final stop) always last.
  ## - Mirror stops (same number appearing more than once) keep only the first
  ##   occurrence; later ones stay in the text as plain defaults but are not
  ##   cycled to.
  let p = parseSnippet(body)
  var stops: seq[SnippetStopOffset] = @[]
  var seen: seq[int] = @[]
  for s in p.stops:
    if s.num notin seen:
      seen.add(s.num)
      stops.add(s)
  stops.sort(
    proc(a, b: SnippetStopOffset): int =
      # $0 sorts after every numbered stop; ties keep source order (stable).
      let an =
        if a.num == 0:
          high(int)
        else:
          a.num
      let bn =
        if b.num == 0:
          high(int)
        else:
          b.num
      cmp(an, bn)
  )
  (p.text, stops)

proc lspItemToEntry*(
    item: CompletionItem, prefix: string, lspItemIndex: int = -1
): CompletionEntry =
  ## Convert an LSP CompletionItem to a CompletionEntry
  # clangd (and some other servers) pad the label with a leading space to align
  # an absent return type, e.g. " replace(int first, int second)". Strip leading
  # whitespace so the popup is not indented; interior spaces (argument
  # separators) are kept. filterText/sortText prefer the server's own fields and
  # only fall back to this trimmed label.
  let label = item.label.strip(trailing = false)
  let word =
    if item.insertText.isSome and item.insertText.get.len > 0:
      item.insertText.get
    else:
      label

  var docText: Option[string] = none(string)
  if item.documentation.isSome:
    docText = getDocumentationText(item.documentation.get)

  # Parse textEdit if present
  var textEditOpt: Option[TextEdit] = none(TextEdit)
  if item.textEdit.isSome:
    let te = item.textEdit.get
    if te.hasKey("range"):
      # Standard TextEdit
      textEditOpt = some(parseTextEdit(te))
    elif te.hasKey("replace"):
      # InsertReplaceEdit — use replace range
      textEditOpt =
        some(TextEdit(range: parseRange(te["replace"]), newText: te["newText"].getStr))

  # Per LSP, filterText/sortText default to the label (not insertText).
  let filterText =
    if item.filterText.isSome and item.filterText.get.len > 0:
      item.filterText.get
    else:
      label
  let sortText =
    if item.sortText.isSome and item.sortText.get.len > 0: item.sortText.get else: label
  let isSnippet = item.insertTextFormat == some(InsertTextFormat.itfSnippet)

  CompletionEntry(
    word: word,
    label: label,
    matchScore: matchScore(prefix, filterText),
    source: csLsp,
    kind: item.kind,
    detail: item.detail,
    documentation: docText,
    textEdit: textEditOpt,
    additionalTextEdits: item.additionalTextEdits,
    isSnippet: isSnippet,
    filterText: filterText,
    sortText: sortText,
    lspItemIndex: lspItemIndex,
  )

func displayText*(entry: CompletionEntry): string =
  ## Text rendered for the entry in the popup. LSP items carry the user-facing
  ## label here; buffer/path/keyword entries leave it empty and fall back to the
  ## inserted word.
  if entry.label.len > 0: entry.label else: entry.word

proc bufferWordEntries(mgr: CompletionManager, prefix: string): seq[CompletionEntry] =
  ## Buffer/keyword completion entries for `prefix`, sorted by match score
  ## (descending) and then alphabetically. With an empty prefix every collected
  ## word is offered (alphabetically, since all scores tie at 0); otherwise only
  ## words that match are kept.
  result = @[]
  if prefix.len == 0:
    for word in mgr.allWords:
      result.add(
        CompletionEntry(
          word: word,
          matchScore: 0,
          source: csBuffer,
          kind: none(CompletionItemKind),
          detail: none(string),
          documentation: none(string),
        )
      )
  else:
    for word in mgr.allWords:
      let score = matchScore(prefix, word)
      if score > 0:
        result.add(
          CompletionEntry(
            word: word,
            matchScore: score,
            source: csBuffer,
            kind: none(CompletionItemKind),
            detail: none(string),
            documentation: none(string),
          )
        )

  result.sort do(a, b: CompletionEntry) -> int:
    if a.matchScore != b.matchScore:
      b.matchScore - a.matchScore
    else:
      cmp(a.word, b.word)

const MoercFileName = "moerc.toml"

proc isConfigFileBuffer*(buffer: TextBuffer): bool =
  ## True for `moerc.toml`, the only file the config schema describes.
  buffer.fullPath.isSome and ($buffer.fullPath.get).extractFilename == MoercFileName

proc enclosingSection(
    buffer: TextBuffer, line: int
): tuple[name: string, inOpenArray: bool] =
  ## The `[Section]` header the line sits under, and whether a multi-line array
  ## is still open above it. ("", false) above the first header.
  ##
  ## Scanned downwards to carry the array depth: an array element (`[1]`) is
  ## shaped like a header and is one only where no array is open.
  var
    name = ""
    depth = 0
    openAt = false
  for i in 0 .. line:
    let text = buffer.getLine(i)
    openAt = depth > 0
    let header = parseSectionHeader(text)
    if header.isSome and (depth == 0 or isKnownSectionHeader(header.get.name)):
      # A known header closes an array left open above it, so an unfinished
      # bracket cannot swallow every section below it.
      name = sectionForHeader(header.get.name, header.get.arrayOfTables)
      depth = 0
      continue
    if depth == 0 and not text.opensArrayValue:
      # Only a value opens an array, so anything else stays at depth zero.
      continue
    depth = arrayDepthAfter(text, depth)
  (name, openAt)

proc refreshSchemaEntries*(
    mgr: CompletionManager, buffer: TextBuffer, cursorLine, cursorCol: int
) =
  ## Rebuild the moerc.toml schema candidates for the cursor position. The
  ## candidate text is relative to the analyzed position, so every path that
  ## moves the cursor must recollect instead of filtering a cached list.
  mgr.schemaEntries = @[]
  if not buffer.isConfigFileBuffer:
    return

  let section = buffer.enclosingSection(cursorLine)
  let ctx = analyzeLine(
    buffer.getLine(cursorLine), cursorCol, section.name, section.inOpenArray
  )
  for c in ctx.candidates:
    let kind =
      case c.kind
      of cckSection: CompletionItemKind.cikModule
      of cckValue: CompletionItemKind.cikEnumMember
      else: CompletionItemKind.cikProperty
    mgr.schemaEntries.add CompletionEntry(
      word: c.text,
      label: c.label,
      source: csConfigSchema,
      kind: some(kind),
      detail: (if c.detail.len > 0: some(c.detail) else: none(string)),
      documentation:
        (if c.documentation.len > 0: some(c.documentation)
        else: none(string)),
      filterText: c.matchText,
      sortText: c.matchText,
      lspItemIndex: -1,
    )

const EnvironmentDetail = "environment"

const ShellStateReach = 1000
  ## Max lines above the cursor to read to catch up with the highlight.

proc expandsShellVariable(buffer: TextBuffer, line, col: int): bool =
  ## Whether the word before column `col` of `line` names an expanded shell
  ## variable, using the tokenizer state entering the line (up to
  ## `ShellStateReach` lines above).
  let language = buffer.syntaxLanguage
  if language notin CompletionShellLanguages:
    return false
  var
    text: string
    stop: int
  block:
    let shared = buffer.sharedLine(line)
    let word = shared.text.runBeforeColumn(col, isWordChar)
    if word.a < 0 or (word.len > 0 and shared.text[word.a] notin IdentStartChars):
      # A digit starts no name: `$1x` is `$1` and `x`.
      return false
    let cap = buffer.maxHighlightLineLength
    # Match the highlight's line-length cap without copying the whole line.
    text =
      if cap > 0 and shared.text.len > cap:
        shared.text.charSubStr(0, cap)
      else:
        shared.text
    if word.a > text.len:
      return false
    stop = word.a
  # The highlight reads each line with its line break.
  text.add '\n'
  text.spaceNuls()
  expandsVariable(text, stop, buffer.enteringState(line, ShellStateReach), language)

func prefixMatchTier(entry: CompletionEntry, prefix: string): int =
  ## Ranking tier by how well the entry matches the typed prefix, so prefix
  ## matches outrank loose fuzzy (subsequence) matches regardless of source:
  ##   0 = case-sensitive prefix, 1 = case-insensitive prefix, 2 = fuzzy only.
  ## The text tested is the same one used to admit the entry (LSP filterText,
  ## otherwise the inserted word).
  if prefix.len == 0:
    return 0
  let text = if entry.filterText.len > 0: entry.filterText else: entry.word
  if text.startsWith(prefix):
    return 0
  if text.toLowerAscii.startsWith(prefix.toLowerAscii):
    return 1
  return 2

proc schemaEntryBlock(mgr: CompletionManager, prefix: string): seq[CompletionEntry] =
  ## The schema candidates matching `prefix`, best match first. An empty
  ## prefix keeps the declaration order of the config type.
  for entry in mgr.schemaEntries:
    if prefix.len == 0:
      result.add entry
    else:
      let score = matchScore(prefix, entry.filterText)
      if score > 0:
        var scored = entry
        scored.matchScore = score
        result.add scored

  if prefix.len > 0:
    result.sort do(a, b: CompletionEntry) -> int:
      result = prefixMatchTier(a, prefix) - prefixMatchTier(b, prefix)
      if result == 0:
        result = b.matchScore - a.matchScore
      if result == 0:
        result = cmp(a.filterText, b.filterText)

proc variableEntryBlock(mgr: CompletionManager, prefix: string): seq[CompletionEntry] =
  ## Variable candidates matching `prefix` from buffer and environment words,
  ## prefix matches first. Environment names are marked as variables.
  var
    shown = initHashSet[string]()
    found: seq[(CompletionEntry, bool)] ## With whether the buffer has it.
  proc offer(found: var seq[(CompletionEntry, bool)], name: string, inBuffer: bool) =
    let score =
      if prefix.len == 0:
        0
      else:
        matchScore(prefix, name)
    if prefix.len == 0 or score > 0:
      shown.incl name
      var entry = CompletionEntry(
        word: name, matchScore: score, source: csVariable, lspItemIndex: -1
      )
      if name in mgr.environmentWords:
        entry.kind = some(cikVariable)
        entry.detail = some(EnvironmentDetail)
      found.add (entry, inBuffer)

  for name in mgr.allWords:
    found.offer(name, true)
  for name in mgr.environmentWords:
    # Skip names already offered from the buffer.
    if name notin shown:
      found.offer(name, false)
  found.sort do(a, b: (CompletionEntry, bool)) -> int:
    result = prefixMatchTier(a[0], prefix) - prefixMatchTier(b[0], prefix)
    if result == 0:
      result = ord(b[1]) - ord(a[1])
    if result == 0:
      result = b[0].matchScore - a[0].matchScore
    if result == 0:
      result = cmp(a[0].word, b[0].word)
  result = newSeqOfCap[CompletionEntry](found.len)
  for f in found:
    result.add f[0]

proc localEntries(mgr: CompletionManager, prefix: string): seq[CompletionEntry] =
  ## The candidates found without the server.
  if mgr.inShellVariable:
    mgr.variableEntryBlock(prefix)
  else:
    mgr.bufferWordEntries(prefix)

proc filterAndSortEntries*(
    mgr: CompletionManager, prefix: string
): seq[CompletionEntry] =
  ## Filter words by prefix and sort by match score.
  ## When LSP items are available the two sources are merged: prefix matches rank
  ## above loose fuzzy matches across both, and within the same match tier the
  ## LSP items (server sortText order) come before the buffer/keyword words
  ## (match-score order). With no LSP items the buffer words stand alone.
  result = @[]

  # Path completion mode: re-collect file paths with updated prefix
  if mgr.isPathCompletion:
    let fullPrefix = mgr.pathOriginalPrefix & prefix
    let fileEntries = collectFilePaths(mgr.pathBasePath, fullPrefix)
    for entry in fileEntries:
      let kind =
        if entry.command.endsWith("/"):
          some(CompletionItemKind.cikFolder)
        else:
          some(CompletionItemKind.cikFile)
      result.add(
        CompletionEntry(
          word: entry.command,
          matchScore: entry.matchScore,
          source: csFilePath,
          kind: kind,
          detail: some(entry.description),
          documentation: none(string),
        )
      )
    return

  let lspOnly = mgr.lspOnlyAfterDot and mgr.lspResponseReceived
  if mgr.lspItems.len > 0 or lspOnly:
    # Collect the LSP items, dropping any whose filterText no longer fuzzy-matches
    # the typed prefix (the server already ranked/filtered them for us).
    for i, item in mgr.lspItems:
      let entry = lspItemToEntry(item, prefix, i)
      if prefix.len == 0 or fuzzyMatch(prefix, entry.filterText):
        result.add(entry)

    # Order the LSP block by the server's sortText (ascending), tie-broken by the
    # word. std/algorithm.sort is a stable merge sort, so equal keys keep the
    # server's original order.
    result.sort do(a, b: CompletionEntry) -> int:
      result = cmp(a.sortText, b.sortText)
      if result == 0:
        result = cmp(a.word, b.word)

    # Merge buffer/keyword words in below the LSP block, in their own score
    # order. The LSP entry for a name is more informative (kind/detail/textEdit),
    # so drop any buffer word an LSP item already offers. Key the dedup on both
    # the LSP item's inserted word and its display label: the label often carries
    # extra detail (e.g. "foo(): int") that would not equal the bare buffer word,
    # so matching either one identifies the same name and avoids a duplicate row.
    var lspShown = initHashSet[string]()
    for e in result:
      lspShown.incl(e.word)
      lspShown.incl(e.displayText)
    if not lspOnly:
      for e in mgr.localEntries(prefix):
        if e.word notin lspShown:
          result.add(e)

    # Promote prefix matches above loose fuzzy matches across BOTH sources, so an
    # exact-prefix keyword (e.g. "if" for "i") is not buried under a fuzzy LSP
    # symbol (e.g. "tokenizer"). The sort is stable, so within a tier the order
    # built above is preserved (LSP sortText first, then buffer score); the
    # server's sortText is thus honored only among same-tier items.
    result.sort do(a, b: CompletionEntry) -> int:
      prefixMatchTier(a, prefix) - prefixMatchTier(b, prefix)
  else:
    # No LSP items: buffer words stand alone (already prefix-before-fuzzy via
    # their match score).
    result = mgr.localEntries(prefix)

  # The schema knows exactly which keys and values are accepted, so its
  # candidates lead the list and buffer words repeating one are dropped.
  let schemaBlock = mgr.schemaEntryBlock(prefix)
  if schemaBlock.len > 0:
    # Dedup on the matched text as well as the inserted one: a value
    # candidate carries TOML quotes in `word` while the buffer word does not,
    # and picking the buffer row would insert an unterminated literal.
    var shown = initHashSet[string]()
    for entry in schemaBlock:
      shown.incl(entry.word)
      if entry.filterText.len > 0:
        shown.incl(entry.filterText)
    var rest = newSeqOfCap[CompletionEntry](result.len)
    for entry in result:
      if entry.word notin shown:
        rest.add(entry)
    result = schemaBlock & rest

proc updateFilter*(mgr: CompletionManager, prefix: string) =
  ## Update the completion filter with new prefix.
  ## Re-filtering rebuilds the entry list and resets the highlight, so any prior
  ## selection is invalidated: clear hasSelection so a stale highlight cannot be
  ## committed by the next keystroke (e.g. Tab then Backspace then a letter).
  mgr.menu.prefix = prefix
  mgr.menu.setEntries(mgr.filterAndSortEntries(prefix))
  mgr.menu.selectedIndex = 0
  mgr.menu.scrollOffset = 0
  mgr.menu.hasSelection = false

proc triggerPathCompletion*(
    mgr: CompletionManager, buffer: TextBuffer, cursorLine, cursorCol: int
) =
  ## Trigger file path completion at the current cursor position.
  ## Uses collectFilePaths from command_completion to gather entries.
  let fullPathPrefix = pathPrefixBeforeCursor(buffer, cursorLine, cursorCol)

  if fullPathPrefix.len == 0:
    mgr.cancelCompletion()
    return

  # Determine base path from buffer's file path or current dir
  let basePath =
    if buffer.fullPath.isSome:
      parentDir($buffer.fullPath.get)
    else:
      currentDir()

  mgr.isPathCompletion = true
  mgr.pathBasePath = basePath

  # Split the path prefix into directory part and filename part
  # e.g. "./src/foo" -> dirPart = "./src/", filenamePart = "foo"
  let lastSlash = fullPathPrefix.rfind('/')
  let dirPart =
    if lastSlash >= 0:
      fullPathPrefix[0 .. lastSlash] # includes the trailing /
    else:
      ""
  let filenamePart =
    if lastSlash >= 0 and lastSlash + 1 < fullPathPrefix.len:
      fullPathPrefix[lastSlash + 1 ..^ 1]
    else:
      ""

  mgr.pathOriginalPrefix = dirPart
  mgr.menu.prefix = filenamePart
  mgr.setTrigger(buffer.id, cursorLine, cursorCol - filenamePart.charLen, filenamePart)
  mgr.menu.hasSelection = false

  # Clear LSP and schema state
  mgr.dropLspState()
  mgr.schemaEntries = @[]
  mgr.inShellVariable = false
  mgr.environmentWords.clear()

  # Collect and filter entries
  mgr.menu.setEntries(mgr.filterAndSortEntries(filenamePart))
  mgr.menu.selectedIndex = 0
  mgr.menu.scrollOffset = 0

  if mgr.menu.entries.len > 0:
    mgr.state = csActive
  else:
    mgr.state = csIdle

const
  ShellKeywordSet = toHashSet(shellKeywords) + toHashSet(zshKeywords)
  DeclaringWords = [
    "declare", "export", "float", "for", "integer", "local", "read", "readonly",
    "select", "typeset", "unset", "vared",
  ] ## Commands whose next argument names a variable.
  UseContext = 16 ## Context bytes needed to judge variable use.

func usedAsVariable(text: string, word: Slice[int]): bool =
  ## Whether `word` in `text` is used as a shell variable: expanded, assigned
  ## (`word=`, `word+=`, `word[`, not `-word=`), or declared after one of
  ## `DeclaringWords` and its options. Only surrounding text is inspected, so
  ## operands such as `dd if=` count too.
  template at(i: int): char =
    if i in 0 .. text.high:
      text[i]
    else:
      '\0'

  let
    first = word.a - UseContext # Look no further back than UseContext
    after = at(word.b + 1)
  var p = word.a - 1
  if at(p) != '-' and (after in {'=', '['} or (after == '+' and at(word.b + 2) == '=')):
    return true

  if at(p) in {' ', '\t'}:
    while true:
      while p > first and at(p) in {' ', '\t'}:
        dec p
      let last = p
      while p > first and at(p) in IdentChars + {'-'}:
        dec p
      if p == last or at(p) in IdentChars + {'-'}:
        return false
      if at(p + 1) != '-':
        return text[p + 1 .. last] in DeclaringWords
      if at(p) notin {' ', '\t'}:
        return false

  while p > first and at(p) in {'#', '!', '+', '^', '=', '~'}:
    dec p
  if at(p) == ')':
    while p > first and at(p) != '(':
      dec p
    return p - 2 >= first and at(p) == '(' and at(p - 1) == '{' and at(p - 2) == '$'
  at(p) == '$' or (at(p) == '{' and p > first and at(p - 1) == '$')

proc add(counts: var CountTable[string], word: string, by: int) =
  if by > 0:
    counts.inc(word)
  elif counts.getOrDefault(word) > 1:
    counts.inc(word, -1)
  else:
    counts.del(word)

proc countWords(words: CountedWords, text: string, within: Slice[int], by: int) =
  ## Add (`by` 1) or remove (`by` -1) the words of `text` in `within`.
  ## Text outside `within` only tells how words are used.
  for span in text.wordSpans:
    if span.a < within.a or span.b > within.b:
      continue
    let word = text[span]
    words.counts.add(word, by)
    if word in ShellKeywordSet and text.usedAsVariable(span):
      words.variableUses.add(word, by)

proc countWords(words: CountedWords, text: string, by: int) =
  words.countWords(text, 0 .. text.high, by)

proc readCounts(buffer: TextBuffer): CountedWords =
  ## The words of `buffer`, read whole.
  result = CountedWords(textId: buffer.textId)
  for line in buffer.lines:
    result.countWords(line, 1)
    result.scanned += line.len + 1

func isAsciiBreak(c: char): bool =
  ## An ASCII byte that is no word character: a character on its own, which
  ## no decoding joins to its neighbours, and a word boundary.
  c.uint8 < 0x80'u8 and not Rune(c.ord).isWordChar

const
  CountedEditMax = 1 shl 20
    ## Bytes of text a change may take out or put in and still be counted; a
    ## larger one leaves the counts to a scan when completion next needs them.
  BreakSearchMax = 64 * 1024 ## Bytes searched for a break either side of a change
  BreakSearchStart = 64
  FollowMin = 64 * 1024
    ## Bytes changes may always read to be followed between two uses of the
    ## counts, however small the text: reading so few again costs nothing.

proc breakBefore(b: TextBuffer, line, at: int): int =
  ## The byte after the last ASCII break before byte `at` of row `line`, or
  ## the row's start: words and characters start there whatever follows.
  ## -1 when neither is within `BreakSearchMax` bytes.
  var
    reach = BreakSearchStart
    seen = at # Bytes from here on were looked at
  while true:
    let
      lo = max(0, at - reach)
      bytes = b.lineBytes(line, lo, seen)
    for i in countdown(bytes.high, 0):
      if bytes[i].isAsciiBreak:
        return lo + i + 1
    if lo == 0:
      return 0
    if reach >= BreakSearchMax:
      return -1
    seen = lo
    reach *= 4

proc breakAfter(b: TextBuffer, line, at: int): int =
  ## The first ASCII break at or after byte `at` of row `line`, or the row's
  ## end; -1 when neither is within `BreakSearchMax` bytes.
  let len = b.lineByteLen(line)
  var
    reach = BreakSearchStart
    seen = at # Bytes before here were looked at
  while true:
    let
      hi = min(len, at + reach)
      bytes = b.lineBytes(line, seen, hi)
    for i in 0 ..< bytes.len:
      if bytes[i].isAsciiBreak:
        return seen + i
    if hi >= len:
      return len
    if reach >= BreakSearchMax:
      return -1
    seen = hi
    reach *= 4

proc countTextEdit(
    words: CountedWords, b: TextBuffer, line, at: int, old, new: string
): int =
  ## Count `old` turning into `new`, which starts at byte `at` of row `line`
  ## of the text as it now is. The bytes read, or -1, counting nothing, when
  ## it cannot be counted.
  # The bytes either side of the change up to an ASCII break are the same
  # before and after it, so only words between those breaks change. Searching
  # `UseContext` bytes out also catches words whose use changed.
  if old.len > CountedEditMax or new.len > CountedEditMax:
    return -1
  let
    newRows = new.count('\n')
    endLine = line + newRows
    endByte =
      if newRows == 0:
        at + new.len
      else:
        new.len - new.rfind('\n') - 1
    endLen = b.lineByteLen(endLine)
    start = b.breakBefore(line, max(0, at - UseContext))
    stop = b.breakAfter(endLine, min(endLen, endByte + UseContext))
  if start < 0 or stop < 0:
    return -1
  let
    lead = min(start, UseContext)
    trail = min(endLen - stop, UseContext)
    left = b.lineBytes(line, start - lead, at)
    right = b.lineBytes(endLine, endByte, stop + trail)
  for (text, by) in [(left & old & right, -1), (left & new & right, 1)]:
    words.countWords(text, lead .. text.high - trail, by)
  2 * (left.len + right.len) + old.len + new.len

proc countChange(words: CountedWords, b: TextBuffer, change: BufferChange): int =
  ## Count `change`, just made to `b`. The bytes read, or -1, counting
  ## nothing, when it cannot be counted.
  case change.kind
  of ckInsertText:
    result = words.countTextEdit(
      b, change.insertPos.line, change.insertByteOffset, "", change.insertText
    )
  of ckDeleteText:
    result = words.countTextEdit(
      b, change.deletePos.line, change.deleteByteOffset, change.deletedText, ""
    )
  of ckDeleteRange:
    result = words.countTextEdit(
      b, change.deleteStartPos.line, change.deleteRangeByteOffset,
      change.deletedRangeText, "",
    )
  # Whole rows: a row starts and ends a word, so its words are its own.
  of ckInsertLine:
    result = change.insertLineText.len
    if result > CountedEditMax:
      return -1
    words.countWords(change.insertLineText, 1)
  of ckDeleteLine:
    result = change.deletedLineText.len
    if result > CountedEditMax:
      return -1
    words.countWords(change.deletedLineText, -1)
  of ckReplaceLine:
    result = change.replaceLineOldText.len + change.replaceLineNewText.len
    if result > CountedEditMax:
      return -1
    words.countWords(change.replaceLineOldText, -1)
    words.countWords(change.replaceLineNewText, 1)
  of ckReplaceLines:
    for hunk in change.replaceLinesHunks:
      for row in hunk.oldText:
        result += row.len
      for row in hunk.newText:
        result += row.len
    if result > CountedEditMax:
      return -1
    for hunk in change.replaceLinesHunks:
      for row in hunk.oldText:
        words.countWords(row, -1)
      for row in hunk.newText:
        words.countWords(row, 1)
  of ckTransaction, ckSnapshot:
    result = -1

proc followWords*(mgr: CompletionManager, b: TextBuffer, change: BufferChange) =
  ## Bring the counts of `b`, if completion keeps any, across `change`, just
  ## made to it. They are dropped, to be read whole when completion next
  ## needs them, if they are not of the text the change was made to, if it
  ## cannot be counted, or once following changes since completion last used
  ## them has read more than reading the text whole did.
  let entry = mgr.counted.getOrDefault(b.id)
  if entry == nil:
    return
  let bytes =
    if change.textIdBefore != UnknownTextId and entry.textId == change.textIdBefore:
      entry.countChange(b, change)
    else:
      -1
  entry.followed += bytes
  if bytes < 0 or entry.followed > max(entry.scanned, FollowMin):
    mgr.counted.del(b.id)
  else:
    entry.textId = change.textIdAfter

proc forgetWords*(mgr: CompletionManager, id: BufferId) =
  ## Drop the counts of buffer `id`, which completion no longer reads.
  mgr.counted.del(id)

proc wordScans*(mgr: CompletionManager): int =
  ## Times a buffer was read whole for its words.
  mgr.wordScans

proc keepsWordsOf*(mgr: CompletionManager, id: BufferId): bool =
  ## Whether the words of buffer `id` are kept to follow its changes.
  id in mgr.counted

proc refreshCounts(mgr: CompletionManager, buffer: TextBuffer): CountedWords =
  ## The counts of the words of `buffer`, read whole unless those kept are of
  ## its text.
  result = mgr.counted.getOrDefault(buffer.id)
  if result != nil and result.textId == buffer.textId:
    result.followed = 0
    return
  inc mgr.wordScans
  result = readCounts(buffer)
  mgr.counted[buffer.id] = result

func inAny(word: string, sources: openArray[CountedWords]): bool =
  for source in sources:
    if word in source.counts:
      return true

proc buildAllWords(
    mgr: CompletionManager,
    sources: seq[CountedWords],
    currentWord: string,
    language: SourceLanguage,
) =
  ## `allWords` from the words of `sources`, the current buffer's first, and
  ## the language keywords, without the word under the cursor.
  var cap = 0
  for source in sources:
    cap += source.counts.len
  mgr.allWords = newSeqOfCap[string](cap)
  for i, source in sources:
    for word in source.counts.keys:
      # A word several buffers have is taken from the first of them.
      if word != currentWord and not word.inAny(sources.toOpenArray(0, i - 1)):
        mgr.allWords.add(word)

  var addedKeywords = initHashSet[string]()
  for keyword in getLanguageKeywords(language):
    # The excluded cursor word is re-admitted if it is also a keyword;
    # otherwise skip keywords already present as buffer words. Dedup the
    # keyword list too.
    if keyword != currentWord and keyword.inAny(sources):
      continue
    if keyword in addedKeywords:
      continue
    mgr.allWords.add(keyword)
    addedKeywords.incl(keyword)

proc buildVariableWords(
    mgr: CompletionManager, sources: seq[CountedWords], currentWord: string
) =
  ## Set `allWords` to words from `sources` that can name variables, and
  ## `environmentWords` to environment variable names, excluding the cursor
  ## word. Shell keywords count only where used as variables.
  func usedInAny(word: string): bool =
    for source in sources:
      if word in source.variableUses:
        return true

  mgr.allWords = @[]
  for i, source in sources:
    for word in source.counts.keys:
      if word != currentWord and word.isVariableName and
          not word.inAny(sources.toOpenArray(0, i - 1)) and
          (word notin ShellKeywordSet or word.usedInAny):
        mgr.allWords.add(word)
  for name in environmentVariables():
    if name != currentWord:
      mgr.environmentWords.incl(name)

proc refreshBufferWords(
    mgr: CompletionManager,
    buffer: TextBuffer,
    cursorLine, cursorCol: int,
    language: SourceLanguage,
) =
  ## Rebuild `mgr.allWords` for the cursor position without the cursor word:
  ## buffer/other-buffer words and keywords, or variable names after `$`.
  ## Counts follow edits via `followWords`; other changes re-read the buffer.
  mgr.inShellVariable = buffer.expandsShellVariable(cursorLine, cursorCol)
  var
    ids = @[buffer.id]
    sources = @[mgr.refreshCounts(buffer)]
  for ob in mgr.otherBuffers:
    if ob.id notin ids:
      ids.add(ob.id)
      sources.add(mgr.refreshCounts(ob))
  var gone: seq[BufferId]
  for id in mgr.counted.keys:
    if id notin ids:
      gone.add(id)
  for id in gone:
    mgr.counted.del(id)

  let currentWord = wordAtPosition(buffer, cursorLine, cursorCol)
  mgr.environmentWords.clear()
  if mgr.inShellVariable:
    mgr.buildVariableWords(sources, currentWord)
  else:
    mgr.buildAllWords(sources, currentWord, language)

proc refreshLocalCandidates*(
    mgr: CompletionManager,
    buffer: TextBuffer,
    cursorLine, cursorCol: int,
    language: SourceLanguage,
) =
  ## Refresh local completion candidates and schema entries at the cursor.
  mgr.refreshBufferWords(buffer, cursorLine, cursorCol, language)
  mgr.refreshSchemaEntries(buffer, cursorLine, cursorCol)

proc updateCompletionContext*(
    mgr: CompletionManager,
    buffer: TextBuffer,
    cursorLine, cursorCol: int,
    lspOnlyAfterDot: bool,
) =
  ## Move the trigger to the word before the cursor, so responses cannot cross
  ## words, and settle whether only the server's candidates are shown there.
  let line = buffer.getLine(cursorLine)
  var before = line.runBeforeColumn(cursorCol, isWordChar)
  if before.a < 0:
    before = 0 ..< 0
  let
    prefix = line[before]
    # '.' is ASCII, so it is the character before the prefix only as the byte
    # right before it.
    isAfterDot = lspOnlyAfterDot and before.a > 0 and line[before.a - 1] == '.'
  mgr.setTrigger(buffer.id, cursorLine, cursorCol - prefix.charLen, prefix)
  if mgr.lspOnlyAfterDot != isAfterDot:
    mgr.dropLspState()
    mgr.lspOnlyAfterDot = isAfterDot

proc triggerCompletion*(
    mgr: CompletionManager,
    buffer: TextBuffer,
    cursorLine, cursorCol: int,
    language: SourceLanguage = langNone,
) =
  ## Trigger completion at current cursor position
  ## Optionally includes language-specific keywords
  let prefix = prefixBeforeCursor(buffer, cursorLine, cursorCol)

  mgr.refreshLocalCandidates(buffer, cursorLine, cursorCol, language)

  # Set trigger position
  mgr.setTrigger(buffer.id, cursorLine, cursorCol - prefix.charLen, prefix)

  # Reset selection state so popup starts with no selection
  mgr.menu.hasSelection = false

  # Filter entries
  mgr.updateFilter(prefix)

  # Only show if we have entries
  if mgr.menu.entries.len > 0:
    mgr.state = csActive
  else:
    mgr.state = csIdle

proc cancelCompletion*(mgr: CompletionManager) =
  ## Cancel/close the completion popup
  mgr.state = csIdle
  mgr.menu.setEntries(@[])
  mgr.menu.selectedIndex = 0
  mgr.menu.scrollOffset = 0
  mgr.menu.prefix = ""
  mgr.menu.hasSelection = false
  mgr.dropLspState()
  mgr.schemaEntries = @[]
  mgr.inShellVariable = false
  mgr.environmentWords.clear()
  mgr.isPathCompletion = false
  mgr.pathBasePath = ""
  mgr.pathOriginalPrefix = ""

proc completeAfterBackspace*(
    mgr: CompletionManager,
    buffer: TextBuffer,
    cursorLine, cursorCol: int,
    canTrigger = true,
): bool =
  ## Follow a Backspace as Vim's ins_compl_bs, dropping stale server
  ## candidates. Returns true when the caller should re-trigger completion;
  ## local candidates are refreshed otherwise.
  let prefix = prefixBeforeCursor(buffer, cursorLine, cursorCol)
  if cursorLine != mgr.menu.triggerLine or cursorCol <= mgr.menu.triggerCol or
      prefix.len < MinPrefixLength:
    mgr.cancelCompletion()
    return false
  if not mgr.lspListCovers(prefix):
    mgr.dropLspState()
    if canTrigger:
      return true
  # The word or config context at the cursor may have changed.
  mgr.refreshLocalCandidates(buffer, cursorLine, cursorCol, buffer.language)
  mgr.updateFilter(prefix)

proc selectNext*(mgr: CompletionManager) =
  ## Select the next completion item
  if mgr.menu.entries.len == 0:
    return

  mgr.menu.selectedIndex = (mgr.menu.selectedIndex + 1) mod mgr.menu.entries.len

proc selectPrevious*(mgr: CompletionManager) =
  ## Select the previous completion item
  if mgr.menu.entries.len == 0:
    return

  if mgr.menu.selectedIndex == 0:
    mgr.menu.selectedIndex = mgr.menu.entries.len - 1
  else:
    dec mgr.menu.selectedIndex

proc getSelectedWord*(mgr: CompletionManager): string =
  ## Get the currently selected completion word
  if mgr.menu.entries.len == 0 or mgr.menu.selectedIndex >= mgr.menu.entries.len:
    return ""
  return mgr.menu.entries[mgr.menu.selectedIndex].word

proc getSelectedEntry*(mgr: CompletionManager): Option[CompletionEntry] =
  ## Get the currently selected completion entry
  if mgr.menu.entries.len == 0 or mgr.menu.selectedIndex >= mgr.menu.entries.len:
    return none(CompletionEntry)
  return some(mgr.menu.entries[mgr.menu.selectedIndex])

proc isActive*(mgr: CompletionManager): bool =
  ## A completion is under way: it has a list or awaits the server's answer.
  mgr.state == csActive or mgr.lspRequestId.isSome

proc calculateMaxWordWidth*(entries: seq[CompletionEntry]): int =
  ## Calculate the maximum displayed word width (in terminal columns) in the entries
  result = 0
  for entry in entries:
    let width = entry.displayText.displayWidth
    if width > result:
      result = width

proc calculateMaxDetailWidth*(entries: seq[CompletionEntry]): int =
  ## Calculate the maximum detail width (in terminal columns) in the entries
  result = 0
  for entry in entries:
    if entry.detail.isSome:
      let width = entry.detail.get.displayWidth
      if width > result:
        result = width

proc menuColumns(entries: seq[CompletionEntry]): MenuColumns =
  ## The columns that show `entries` whole.
  MenuColumns(
    name: calculateMaxWordWidth(entries), detail: calculateMaxDetailWidth(entries)
  )

proc calculatePopupPosition*(
    cursorX, cursorY: int,
    termWidth, termHeight: int,
    entries: seq[CompletionEntry],
    maxVisible: int = DefaultMaxVisible,
    showBorder: bool = true,
    bottomReserve: int = 2,
    widthLimits: MenuWidthLimits = DefaultWidthLimits,
    gap: CursorGap = CursorGap(),
    maxDetailWidth: int = MaxDetailWidth,
    measured: Option[MenuColumns] = none(MenuColumns),
): PopupPosition =
  ## Calculate popup position and size based on content
  ## Width is determined by longest word and detail, within `widthLimits`
  ## Prefers below cursor, falls back to above if not enough space, and shows
  ## fewer entries when neither side has it
  ## bottomReserve: rows at the bottom the popup must not cross — the
  ## (possibly grown) command-line/status area
  ## gap: rows next to the cursor line to leave to signature help
  ## measured: the widths of `entries` when the caller has them
  let visibleItems = min(entries.len, maxVisible)
  let borderSize = if showBorder: 2 else: 0
  let popupHeight = visibleItems + borderSize

  var columns = if measured.isSome: measured.get else: entries.menuColumns
  columns.detail = min(columns.detail, maxDetailWidth)
  let popupWidth = columns.menuContentWidth(widthLimits) + borderSize

  let rect = placeFittedToCursor(
    cursorX,
    cursorY,
    popupWidth,
    popupHeight,
    minHeight = 1 + borderSize,
    initScreen(termWidth, termHeight, bottomReserve),
    gap,
  )
  PopupPosition(x: rect.x, y: rect.y, width: rect.width, height: rect.height)

proc scrollToSelection*(mgr: CompletionManager) =
  ## Scroll the menu so that the selected item is among the `maxVisible` shown.
  mgr.menu.scrollOffset = menuScroll(
    mgr.menu.scrollOffset, mgr.menu.selectedIndex, mgr.menu.maxVisible,
    mgr.menu.entries.len,
  )

proc wrappedRows(docPanel: DocPanel, width, visibleRows: int): seq[string] =
  ## The rows of the panel's text in `width` columns, up to one past the last
  ## that shows.
  let needed = docPanel.scrollOffset + visibleRows + 1
  for line in docPanel.lines:
    result.add wrapLine(line, width, needed - result.len)
    if result.len >= needed:
      return

proc fitDocPanel*(
    docPanel: var DocPanel,
    menu: PopupPosition,
    screen: Screen,
    selectedRow: int = 0,
    cursorY: int = -1,
    gap: CursorGap = CursorGap(),
    limits: PopupLimits = PopupLimits(),
) =
  ## Place the documentation panel by the completion menu and wrap its text.
  ## Prefers the right side of the menu, then the left, then the wider of them
  ## narrowed. When both are narrower than its minimum it goes over or under the
  ## menu, or beside it all the same without the rows for that. It
  ## covers neither the candidates nor the cursor line and the rows of `gap`:
  ## without room for that it gets no width.
  ## selectedRow: rows from the menu's top down to the highlighted candidate,
  ## where a panel beside the menu starts.
  const
    BorderSize = 2
    MinHeight = 1 + BorderSize
  docPanel.position = PopupPosition()
  docPanel.rows.setLen(0)

  var maxLineLen = 0
  for line in docPanel.lines:
    maxLineLen = max(maxLineLen, line.displayWidth)
  let
    widthLimits = menuWidthLimits(
      limits,
      MenuWidthLimits(min: DocPanelMinWidth, max: DocPanelMaxWidth),
      screen.width,
      BorderSize,
    )
    maxRows = max(
      1,
      limits.maxHeight.orElse(cellSize(DocPanelMaxVisibleLines)).toCells(screen.height),
    )
    wantedWidth =
      clamp(maxLineLen + PopupPadding, widthLimits.min, widthLimits.max) + BorderSize
    # The least room to show the panel in: less only for one that fits there.
    leastWidth = min(wantedWidth, DocPanelMinWidth + BorderSize)
    # The least to prefer the side of the menu for.
    minWidth = max(leastWidth, widthLimits.min + BorderSize)
    # The free rows over and under the cursor line, ends excluded.
    over = (top: 0, bottom: cursorY - gap.above)
    under = (top: cursorY + 1 + gap.below, bottom: screen.height - screen.bottomReserve)
    menuIsUnder = menu.y > cursorY
    sideRoom = max(screen.width - menu.x - menu.width, menu.x)
    menuRows = if menuIsUnder: under else: over

  template placeBeside() =
    let width = min(wantedWidth, sideRoom)
    docPanel.rows = docPanel.wrappedRows(width - BorderSize, maxRows)
    let
      height = min(
        min(docPanel.rows.len, maxRows) + BorderSize, menuRows.bottom - menuRows.top
      )
      rect = placeBesidePopup(
        PopupRect(x: menu.x, y: menu.y, width: menu.width, height: menu.height),
        width,
        height,
        initScreen(screen.width, menuRows.bottom),
        yOffset = selectedRow,
      )
    docPanel.position =
      PopupPosition(x: rect.x, y: rect.y, width: rect.width, height: rect.height)

  let hasSideRows = menuRows.bottom - menuRows.top >= MinHeight
  if hasSideRows and sideRoom >= minWidth:
    placeBeside()
    return

  if screen.width < leastWidth:
    return
  let width = min(wantedWidth, screen.width)
  docPanel.rows = docPanel.wrappedRows(width - BorderSize, maxRows)
  let
    wantedHeight = min(docPanel.rows.len, maxRows) + BorderSize
    # Past the menu as seen from the cursor line, or across that line.
    past =
      if menuIsUnder:
        (top: menu.y + menu.height, bottom: under.bottom)
      else:
        (top: over.top, bottom: menu.y)
    across = if menuIsUnder: over else: under
    pastRoom = past.bottom - past.top
    acrossRoom = across.bottom - across.top
    isPast = pastRoom >= min(wantedHeight, acrossRoom)
    height = min(wantedHeight, max(pastRoom, acrossRoom))
    area = if isPast: past else: across
  if height < MinHeight:
    if hasSideRows and sideRoom >= leastWidth:
      placeBeside()
    return
  docPanel.position = PopupPosition(
    x: clamp(menu.x, 0, screen.width - width),
    # Against the menu or the cursor line.
    y:
      if menuIsUnder == isPast:
        area.top
      else:
        area.bottom - height,
    width: width,
    height: height,
  )

proc fitCompletionMenu*(
    mgr: CompletionManager,
    limits: PopupLimits,
    cursorX, cursorY: int,
    screen: Screen,
    showBorder: bool,
    gap: CursorGap = CursorGap(),
    docLimits: PopupLimits = PopupLimits(),
) =
  ## Place the menu for the screen cursor, set how many entries it shows there,
  ## scroll it to the selection, and place the documentation panel by it. Run
  ## each frame before the draw.
  if mgr.menu.entries.len == 0:
    mgr.docPanel.position = PopupPosition()
    return
  let
    borderSize = if showBorder: 2 else: 0
    widthLimits = menuWidthLimits(limits, DefaultWidthLimits, screen.width, borderSize)
    # A configured maximum is the only limit.
    maxDetailWidth = if limits.maxWidth.isSet: widthLimits.max else: MaxDetailWidth
  if mgr.menu.columns.isNone:
    mgr.menu.columns = some(mgr.menu.entries.menuColumns)
  # Anchor the popup to the start of the word being completed, not the
  # current cursor position. This prevents the popup from shifting when
  # cycling through candidates of different lengths.
  mgr.menu.position = calculatePopupPosition(
    cursorX - displayWidth(mgr.menu.prefix),
    cursorY,
    screen.width,
    screen.height,
    mgr.menu.entries,
    max(1, limits.maxHeight.orElse(cellSize(DefaultMaxVisible)).toCells(screen.height)),
    showBorder,
    screen.bottomReserve,
    widthLimits,
    gap,
    maxDetailWidth,
    mgr.menu.columns,
  )
  mgr.menu.maxVisible = mgr.menu.position.height - borderSize
  mgr.scrollToSelection()
  if mgr.docPanel.visible:
    let selectedRow = borderSize div 2 + mgr.menu.selectedIndex - mgr.menu.scrollOffset
    mgr.docPanel.fitDocPanel(
      mgr.menu.position, screen, selectedRow, cursorY, gap, docLimits
    )

proc renderCompletionPopup*(
    termBuffer: var Buffer,
    menu: CompletionMenu,
    pos: PopupPosition,
    showBorder: bool = true,
) =
  ## Render completion popup to terminal buffer
  if menu.entries.len == 0:
    return

  let visibleItems = min(menu.entries.len, menu.maxVisible)

  # Calculate content area (inside border)
  let contentX =
    if showBorder:
      pos.x + 1
    else:
      pos.x
  let contentY =
    if showBorder:
      pos.y + 1
    else:
      pos.y
  let contentWidth =
    if showBorder:
      pos.width - 2
    else:
      pos.width
  let contentHeight = visibleItems

  if showBorder:
    # Draw border if enabled
    drawBorder(termBuffer, pos.x, pos.y, pos.width, pos.height, popupBorderStyle())

  # Content (always rendered)
  let
    measured = if menu.columns.isSome: menu.columns.get else: menu.entries.menuColumns
    columns = measured.fitTo(contentWidth)
  let contentLimit = contentX + contentWidth
  for i in 0 ..< contentHeight:
    let y = contentY + i
    if y >= 0 and y < termBuffer.area.height:
      let entryIdx = menu.scrollOffset + i
      if entryIdx < menu.entries.len:
        let entry = menu.entries[entryIdx]
        # Only highlight if selection mode is active
        let isSelected = menu.hasSelection and entryIdx == menu.selectedIndex
        let style =
          if isSelected:
            popupSelectedStyle()
          else:
            popupNormalStyle()

        # Truncate word by display width (CJK/wide-char safe, contentWidth <= 0 safe).
        # Without a detail beside it, it may take the whole row.
        let
          showsDetail =
            columns.detail > 0 and entry.detail.isSome and entry.detail.get.len > 0
          wordWidth = if showsDetail: columns.name else: contentWidth
        var displayWord = entry.displayText
        if displayWord.displayWidth > wordWidth:
          displayWord = truncateToWidthWithSuffix(displayWord, wordWidth, "…")

        # Draw word
        var x =
          drawClippedRunes(termBuffer, contentX, y, contentLimit, displayWord, style)

        # Draw detail after the word (if available)
        let detailStyle =
          if isSelected:
            popupSelectedDetailStyle()
          else:
            popupDetailStyle()
        if showsDetail:
          # Fill gap between word and detail
          let detailStartX = contentX + columns.name + MenuColumnGap
          x = fillCells(termBuffer, x, y, min(detailStartX, contentLimit), style)

          # Render detail by display width (CJK/wide-char safe, availableDetailWidth <= 0 safe)
          let availableDetailWidth = contentLimit - x
          var displayDetail = entry.detail.get
          if displayDetail.displayWidth > availableDetailWidth:
            displayDetail =
              truncateToWidthWithSuffix(displayDetail, availableDetailWidth, "…")
          x =
            drawClippedRunes(termBuffer, x, y, contentLimit, displayDetail, detailStyle)

        # Fill remaining space with background
        x = fillCells(termBuffer, x, y, contentLimit, style)

proc updateDocPanel*(mgr: CompletionManager) =
  ## Update the documentation panel based on the selected entry
  if not mgr.menu.hasSelection or mgr.menu.entries.len == 0:
    mgr.docPanel.visible = false
    return

  let idx = mgr.menu.selectedIndex
  if idx >= mgr.menu.entries.len:
    mgr.docPanel.visible = false
    return

  let entry = mgr.menu.entries[idx]
  if entry.documentation.isNone or entry.documentation.get.len == 0:
    mgr.docPanel.visible = false
    return

  mgr.docPanel.lines = entry.documentation.get.splitLines()
  mgr.docPanel.scrollOffset = 0
  mgr.docPanel.visible = true

proc renderDocPanel*(termBuffer: var Buffer, docPanel: DocPanel) =
  ## Draw the documentation panel as `fitDocPanel` laid it out. Read-only.
  let pos = docPanel.position
  if not docPanel.visible or pos.width <= 0:
    return

  let contentX = pos.x + 1
  let contentY = pos.y + 1
  let contentWidth = pos.width - 2
  let visibleLines = pos.height - 2
  let canScrollUp = docPanel.scrollOffset > 0
  let canScrollDown = docPanel.scrollOffset + visibleLines < docPanel.rows.len
  let rightX = pos.x + pos.width - 1
  let contentLimit = contentX + contentWidth

  # Border box; scroll indicators replace the right-hand corners when scrollable
  drawBorder(termBuffer, pos.x, pos.y, pos.width, pos.height, docPanelBorderStyle())
  if canScrollUp and pos.y >= 0 and pos.y < termBuffer.area.height and rightX >= 0 and
      rightX < termBuffer.area.width:
    termBuffer[rightX, pos.y] = cell("▲", docPanelScrollStyle())

  # Content lines
  for i in 0 ..< visibleLines:
    let lineY = contentY + i
    if lineY < 0 or lineY >= termBuffer.area.height:
      continue

    let lineIdx = docPanel.scrollOffset + i
    let lineText =
      if lineIdx < docPanel.rows.len:
        docPanel.rows[lineIdx]
      else:
        ""

    let afterText = drawClippedRunes(
      termBuffer, contentX, lineY, contentLimit, lineText, docPanelNormalStyle()
    )
    discard fillCells(termBuffer, afterText, lineY, contentLimit, docPanelNormalStyle())

  # Bottom scroll indicator (the border itself was drawn above)
  let bottomY = contentY + visibleLines
  if canScrollDown and bottomY >= 0 and bottomY < termBuffer.area.height and rightX >= 0 and
      rightX < termBuffer.area.width:
    termBuffer[rightX, bottomY] = cell("▼", docPanelScrollStyle())

# LSP completion support

proc setLspRequestPending*(mgr: CompletionManager, requestId: int, bufferId: BufferId) =
  ## Set the pending LSP request ID and the buffer it was sent for. It asks
  ## about the word as the menu has it.
  mgr.lspRequestId = some(requestId)
  mgr.lspRequestBufferId = bufferId
  mgr.lastLspPrefix = mgr.menu.prefix
  mgr.lastLspRequestTime = getMonoTime()

proc clearLspRequestPending*(mgr: CompletionManager) =
  ## Forget the in-flight request. Its answer targets an old prefix and cursor.
  mgr.dropLspRequest()

proc isPendingLsp*(mgr: CompletionManager): bool =
  ## Check if waiting for LSP response
  mgr.lspRequestId.isSome

proc getLspRequestId*(mgr: CompletionManager): Option[int] =
  ## Get the pending LSP request ID
  mgr.lspRequestId

proc shouldSkipLspRequest*(mgr: CompletionManager, newPrefix: string): bool =
  ## Check if LSP request can be skipped (debounce + client-side filtering)
  ## Returns true if we should skip the request and filter client-side instead
  let now = getMonoTime()
  let elapsed = now - mgr.lastLspRequestTime

  # If last response was complete and new prefix extends the old one,
  # we can filter client-side without a new request
  if mgr.lspItems.len > 0 and mgr.lastLspPrefix.len > 0 and mgr.lspListCovers(newPrefix):
    return true

  # Debounce: skip if too soon since last request
  if elapsed < initDuration(milliseconds = LspDebounceMs):
    return true

  return false

proc setLspItems*(
    mgr: CompletionManager,
    items: seq[CompletionItem],
    isIncomplete: bool = false,
    successful: bool = true,
) =
  ## Set LSP completion items and update the menu
  mgr.lspItems = items
  mgr.lspResponseReceived = successful
  mgr.isIncomplete = isIncomplete
  mgr.lspRequestId = none(int)

  # Update entries with the new LSP items
  mgr.menu.setEntries(mgr.filterAndSortEntries(mgr.menu.prefix))
  mgr.menu.selectedIndex = 0
  mgr.menu.scrollOffset = 0
  mgr.menu.hasSelection = false

  if mgr.menu.entries.len > 0:
    mgr.state = csActive
  else:
    mgr.state = csIdle

proc needsResolve*(mgr: CompletionManager): bool =
  ## Check if the selected item needs resolve (missing detail or documentation)
  if not mgr.menu.hasSelection or mgr.menu.entries.len == 0:
    return false
  let idx = mgr.menu.selectedIndex
  if idx >= mgr.menu.entries.len:
    return false
  let entry = mgr.menu.entries[idx]
  if entry.source != csLsp:
    return false
  return entry.detail.isNone or entry.documentation.isNone

proc getSelectedRawJson*(mgr: CompletionManager): Option[JsonNode] =
  ## Get the JSON for the selected LSP item to echo back on a resolve request.
  ## The original list is no longer kept as JsonNode (it is parsed straight into
  ## typed CompletionItems), so the selected item is re-serialized on demand with
  ## jsony. The opaque `data` resolve token is an Option[JsonNode] and round-trips
  ## verbatim, which is the field servers rely on for completionItem/resolve.
  if not mgr.menu.hasSelection or mgr.menu.entries.len == 0:
    return none(JsonNode)
  let idx = mgr.menu.selectedIndex
  if idx >= mgr.menu.entries.len:
    return none(JsonNode)
  let entry = mgr.menu.entries[idx]
  if entry.source != csLsp:
    return none(JsonNode)

  # Use the stored index for direct lookup (avoids overload ambiguity)
  let lspIdx = entry.lspItemIndex
  if lspIdx >= 0 and lspIdx < mgr.lspItems.len:
    return some(parseJson(mgr.lspItems[lspIdx].toJson))

  return none(JsonNode)

proc updateResolvedEntry*(mgr: CompletionManager, resolved: CompletionItem) =
  ## Update the selected entry with resolved data from completionItem/resolve
  if mgr.menu.entries.len == 0:
    return
  let idx = mgr.resolvedIndex
  if idx < 0 or idx >= mgr.menu.entries.len:
    return

  # The entries may have been rebuilt (refilter / new LSP response) between the
  # resolve request and its response. Drop the result unless the entry at the
  # captured index is still the same item we asked to resolve.
  let resolvedWord =
    if resolved.insertText.isSome and resolved.insertText.get.len > 0:
      resolved.insertText.get
    else:
      # Match how lspItemToEntry builds `word`: the label is trimmed of the
      # leading padding some servers (clangd) add, so the resolve response's
      # raw label must be trimmed the same way or this check always fails
      # for those items and the resolved data is silently dropped.
      resolved.label.strip(trailing = false)
  if mgr.menu.entries[idx].source != csLsp or mgr.menu.entries[idx].word != resolvedWord:
    return

  if resolved.detail.isSome:
    mgr.menu.entries[idx].detail = resolved.detail
  if resolved.documentation.isSome:
    mgr.menu.entries[idx].documentation =
      getDocumentationText(resolved.documentation.get)
  if resolved.additionalTextEdits.isSome:
    mgr.menu.entries[idx].additionalTextEdits = resolved.additionalTextEdits
  if resolved.textEdit.isSome:
    let te = resolved.textEdit.get
    if te.hasKey("range"):
      mgr.menu.entries[idx].textEdit = some(parseTextEdit(te))
    elif te.hasKey("replace"):
      mgr.menu.entries[idx].textEdit =
        some(TextEdit(range: parseRange(te["replace"]), newText: te["newText"].getStr))

proc triggerLspCompletion*(
    mgr: CompletionManager,
    buffer: TextBuffer,
    cursorLine, cursorCol: int,
    language: SourceLanguage = langNone,
) =
  ## Initialize completion state for LSP request
  ## Call this before starting the LSP request
  let prefix = prefixBeforeCursor(buffer, cursorLine, cursorCol)

  # Collect words as fallback (cached per buffer, see `refreshBufferWords`)
  mgr.refreshBufferWords(buffer, cursorLine, cursorCol, language)

  # Set trigger position
  mgr.setTrigger(buffer.id, cursorLine, cursorCol - prefix.charLen, prefix)
  mgr.menu.prefix = prefix
  mgr.menu.hasSelection = false

  # Filter entries (will only show buffer words until LSP responds)
  mgr.menu.setEntries(mgr.filterAndSortEntries(prefix))
  mgr.menu.selectedIndex = 0
  mgr.menu.scrollOffset = 0

  # Show popup with buffer words while waiting for LSP
  if mgr.menu.entries.len > 0:
    mgr.state = csActive

proc completionItemKindToString*(kind: CompletionItemKind): string =
  ## Convert CompletionItemKind to display string
  case kind
  of cikText: "Text"
  of cikMethod: "Method"
  of cikFunction: "Func"
  of cikConstructor: "Constr"
  of cikField: "Field"
  of cikVariable: "Var"
  of cikClass: "Class"
  of cikInterface: "Iface"
  of cikModule: "Module"
  of cikProperty: "Prop"
  of cikUnit: "Unit"
  of cikValue: "Value"
  of cikEnum: "Enum"
  of cikKeyword: "Keyw"
  of cikSnippet: "Snip"
  of cikColor: "Color"
  of cikFile: "File"
  of cikReference: "Ref"
  of cikFolder: "Folder"
  of cikEnumMember: "EnumM"
  of cikConstant: "Const"
  of cikStruct: "Struct"
  of cikEvent: "Event"
  of cikOperator: "Oper"
  of cikTypeParameter: "TypeP"

proc completionItemKindToIcon*(kind: CompletionItemKind): string =
  ## Convert CompletionItemKind to icon character
  case kind
  of cikText: "󰊄"
  of cikMethod: "󰊕"
  of cikFunction: "󰊕"
  of cikConstructor: ""
  of cikField: ""
  of cikVariable: "󰀫"
  of cikClass: ""
  of cikInterface: ""
  of cikModule: ""
  of cikProperty: ""
  of cikUnit: ""
  of cikValue: ""
  of cikEnum: ""
  of cikKeyword: ""
  of cikSnippet: ""
  of cikColor: ""
  of cikFile: ""
  of cikReference: ""
  of cikFolder: ""
  of cikEnumMember: ""
  of cikConstant: ""
  of cikStruct: ""
  of cikEvent: ""
  of cikOperator: ""
  of cikTypeParameter: ""
