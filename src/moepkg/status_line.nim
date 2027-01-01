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

import std/[strformat, options, strutils, os]

import celina_backend as celina

import types, buffer/core, modes, color, config, git_cache, unicode_utils, display_path
import syntax/tokenizer

proc toggleStatusLine*(state: var EditorState) =
  state.showStatusLine = not state.showStatusLine

proc setStatusLineVisible*(state: var EditorState, visible: bool) =
  state.showStatusLine = visible

proc toggleMultiStatusLine*(state: var EditorState) =
  state.multiStatusLine = not state.multiStatusLine

proc setMultiStatusLine*(state: var EditorState, enabled: bool) =
  state.multiStatusLine = enabled

static:
  # Verify the `statusLine<Mode>Mode` → `statusLine<Mode>ModeLabel` →
  # `statusLine<Mode>ModeInactive` triplet layout in `EditorColorPairIndex`
  # that `toStatusLineModeLabelColorIndex` and
  # `toStatusLineModeInactiveColorIndex` depend on.
  for i in EditorColorPairIndex:
    let name = $i
    if name.startsWith("statusLine") and name.endsWith("Mode"):
      doAssert $succ(i) == name & "Label",
        "expected " & name & "Label to follow " & name
      doAssert $succ(i, 2) == name & "Inactive",
        "expected " & name & "Inactive to follow " & name & "Label"

proc toStatusLineViewColorIndex(view: ModeStateKind): EditorColorPairIndex =
  ## `toStatusLineModeColorIndex` for a listing in `NormalModeViews`.
  case view
  of mskHelp: EditorColorPairIndex.statusLineHelpMode
  of mskLogViewer: EditorColorPairIndex.statusLineLogViewerMode
  of mskBufferManager: EditorColorPairIndex.statusLineBufferManagerMode
  of mskBookmarkManager: EditorColorPairIndex.statusLineBookmarkManagerMode
  of mskBackupManager: EditorColorPairIndex.statusLineBackupManagerMode
  of mskRecoveryManager: EditorColorPairIndex.statusLineRecoveryManagerMode
  of mskDiffViewer: EditorColorPairIndex.statusLineDiffViewerMode
  else: EditorColorPairIndex.statusLineNormalMode

static:
  for view in NormalModeViews:
    doAssert toStatusLineViewColorIndex(view) !=
      EditorColorPairIndex.statusLineNormalMode, "no status line color for " & $view

proc toStatusLineModeColorIndex(mode: StatusMode): EditorColorPairIndex =
  ## Map an editor mode to its status line background color pair.
  ## The label/inactive variants directly follow this index in
  ## `EditorColorPairIndex` (see `toStatusLineModeLabelColorIndex`
  ## and `toStatusLineModeInactiveColorIndex`).
  if mode.namesView:
    return toStatusLineViewColorIndex(mode.view)
  case mode.mode
  of EditorMode.Normal:
    EditorColorPairIndex.statusLineNormalMode
  of EditorMode.Insert:
    EditorColorPairIndex.statusLineInsertMode
  of EditorMode.Visual, EditorMode.VisualLine, EditorMode.VisualBlock:
    EditorColorPairIndex.statusLineVisualMode
  of EditorMode.Replace:
    EditorColorPairIndex.statusLineReplaceMode
  of EditorMode.Command:
    EditorColorPairIndex.statusLineExMode
  of EditorMode.Filer:
    EditorColorPairIndex.statusLineFilerMode
  of EditorMode.RecentFile:
    EditorColorPairIndex.statusLineRecentFileMode
  of EditorMode.Debug:
    EditorColorPairIndex.statusLineDebugMode
  of EditorMode.Config:
    EditorColorPairIndex.statusLineConfigMode
  of EditorMode.References:
    EditorColorPairIndex.statusLineReferencesMode
  of EditorMode.DocumentSymbol:
    EditorColorPairIndex.statusLineDocumentSymbolMode
  of EditorMode.CallHierarchy:
    EditorColorPairIndex.statusLineCallHierarchyMode
  of EditorMode.Terminal:
    EditorColorPairIndex.statusLineTerminalMode
  of EditorMode.FileTree:
    EditorColorPairIndex.statusLineFileTreeMode

proc toStatusLineModeLabelColorIndex(mode: StatusMode): EditorColorPairIndex =
  ## Map an editor mode to its status line mode label color pair.
  ## Relies on the enum layout `statusLine<Mode>Mode` →
  ## `statusLine<Mode>ModeLabel` → `statusLine<Mode>ModeInactive`.
  succ(toStatusLineModeColorIndex(mode))

proc toStatusLineModeInactiveColorIndex(mode: StatusMode): EditorColorPairIndex =
  ## Map an editor mode to its status line color pair in an inactive window.
  succ(toStatusLineModeColorIndex(mode), 2)

proc getStatusLineModeStyle(mode: StatusMode, isActiveWindow: bool): Style =
  ## Get the status line background style of a window in `mode`
  let index =
    if isActiveWindow:
      toStatusLineModeColorIndex(mode)
    else:
      toStatusLineModeInactiveColorIndex(mode)
  getThemeStyle(index, {StyleModifier.Bold})

proc getStatusLineModeLabelStyle(mode: StatusMode): Style =
  ## Get the status line mode label style based on current mode
  getThemeStyle(toStatusLineModeLabelColorIndex(mode), {StyleModifier.Bold})

proc getOverlayStyle(overlay: OverlayKind): Style =
  ## Get the status line background style for overlay modes
  getThemeStyle(EditorColorPairIndex.statusLineExMode, {StyleModifier.Bold})

proc getOverlayLabelStyle(overlay: OverlayKind): Style =
  ## Get the status line label style for overlay modes
  getThemeStyle(EditorColorPairIndex.statusLineExModeLabel, {StyleModifier.Bold})

const PreservedWorkMark* = "[recover]"
  ## A crash preserved work for this file that nobody has dealt with yet.

const PartialListMark* = "[partial]"
  ## The listing may be missing rows. Short enough to stay whole beside the mode
  ## label in half of 80 columns.

type
  StatusRole = enum
    ## How a part left of the ruler gives way in a narrow status line, after
    ## what stands for it in Vim.
    srLabel
      ## Vim's mode message and "recording @a", on the command line: kept at
      ## any width, drawn in the mode label's style
    srExtra
      ## Not in Vim's status line: goes, last first, before the name loses its
      ## last path component
    srMark
      ## A flag by Vim's file name: kept while the name is cut, then the flags
      ## lose their start as Vim's do
    srName ## Vim's file name: loses its start, `<` marking the cut
    srBufferName
      ## A buffer's name in place of a path, such as a terminal's: as `srName`,
      ## but no path component to keep, so extras go before it is cut

  StatusBuffers* = object
    ## The two buffers a window's status line reads. They differ where the
    ## window draws a copy, as Terminal-Normal draws its session's.
    view*: TextBuffer ## What the window draws: its lines and the cursor's line
    shown*: TextBuffer
      ## What the window stands for: its name, path, marks, file type and git
      ## state
    partial*: bool ## `shown` is a listing that may be missing rows

  StatusItem = object ## One part of a status line left of the ruler.
    text: string
    role: StatusRole

  Ruler = object
    text: string
    fieldWidth: int
      ## Columns kept for `text` wherever the cursor is in its line and
      ## whatever the mode, as Vim's ruler width: the file name is cut against
      ## them, not against `text`. Grows with the cursor line's length and git
      ## counts past `WidestNumber`, so it can change between lines
    cutAt: int ## Byte in `text` where it is cut, as Vim's %<: `{<}`, else its start

proc shownPath(rawPath: string): string =
  ## `rawPath` as the status line shows it, with the home as `~`.
  sanitizeForDisplay(homeReplace(rawPath))

proc shownName(rawPath: string): string =
  ## The last component of the real path, so the home itself keeps its name.
  sanitizeForDisplay(rawPath.extractFilename())

proc shownDirectory(rawPath: string): string =
  ## The parent of the real path with the home as `~`, so the home itself
  ## shows its parent and not `.`.
  if rawPath.len > 0:
    shownPath(rawPath.parentDir())
  else:
    ""

type NameForm = enum
  nfTail ## The last component, as Vim's %t
  nfName ## The name as opened, as Vim's %f
  nfFull ## The full name, as Vim's %F

func showsFile(m: StatusMode): bool =
  ## Whether the window is on a buffer's text, in a file editing mode.
  m.mode.isFileEditMode and m.view == mskNone

proc shownFileName(textBuffer: TextBuffer, mode: StatusMode, form: NameForm): string =
  ## The name of `textBuffer` in `mode`, for the file display and the
  ## placeholders alike: a buffer's own name in Terminal and file-edit modes, in
  ## a listing too, `[No Name]` without a file in file-edit modes, else its path
  ## in `form`, a directory ending in a separator in the Filer.
  if textBuffer.displayName.isSome:
    return
      if mode.mode == EditorMode.Terminal or mode.mode.isFileEditMode:
        sanitizeForDisplay(textBuffer.displayName.get)
      else:
        ""
  if textBuffer.fullPath.isNone:
    return if mode.showsFile: "[No Name]" else: ""
  let rawPath = textBuffer.bufferName.get
  result =
    case form
    of nfTail:
      shownName(rawPath)
    of nfName:
      shownPath(rawPath)
    of nfFull:
      shownPath(textBuffer.fullPathString)
  if mode.mode == EditorMode.Filer and dirExists(textBuffer.fullPathString) and
      not result.endsWith(DirSep):
    result.add DirSep

proc windowName*(window: EditorWindow): string =
  ## What `:tabs` calls `window`: its buffer as the status line names it, else
  ## the listing or the mode that stands for it there.
  let mode = window.statusMode
  if mode.view == mskNone:
    result = shownFileName(window.buffer, mode, nfName)
  if result.len == 0:
    result =
      "[" & (if mode.view != mskNone: viewLabel(mode.view)
      else: modeLabel(mode)) & "]"

proc part(text: string, role: StatusRole): StatusItem =
  StatusItem(text: text, role: role)

proc buildFileDisplay(
    textBuffer: TextBuffer,
    mode: StatusMode,
    config: StatusLineConfig,
    owesPreservedWork = false,
    partial = false,
): seq[StatusItem] =
  ## The file display parts as config settings choose them: the file name,
  ## directory, and changed mark. Special modes (non-file-edit modes) show
  ## none, since the mode label stands for them. A buffer with a display name
  ## shows that instead, as in the tab line.

  # Filer mode: show directory path
  if mode.mode == EditorMode.Filer:
    if textBuffer.fullPath.isSome:
      let form = if config.fullPath: nfFull else: nfName
      result.add part(" " & shownFileName(textBuffer, mode, form), srName)
    return

  # As in the tab line, no changed mark: such a buffer is no file to save.
  if textBuffer.displayName.isSome:
    let name = shownFileName(textBuffer, mode, nfFull)
    if name.len > 0:
      if owesPreservedWork:
        result.add part(" " & PreservedWorkMark, srMark)
      if partial:
        result.add part(" " & PartialListMark, srMark)
      result.add part(" " & name, srBufferName)
    return

  # For other special modes, the mode label is already shown separately
  if not mode.showsFile:
    return

  if textBuffer.fullPath.isNone:
    return @[part(" " & shownFileName(textBuffer, mode, nfFull), srName)]

  # Not behind a setting: it stands for text that exists nowhere else.
  if owesPreservedWork:
    result.add part(" " & PreservedWorkMark, srMark)

  let name =
    if config.fullPath:
      shownFileName(textBuffer, mode, nfFull)
    elif config.directory:
      shownFileName(textBuffer, mode, nfName)
    elif config.filename:
      shownFileName(textBuffer, mode, nfTail)
    else:
      ""
  # Not padded: a file name's own trailing spaces are part of it.
  if name.len > 0:
    result.add part(" " & name, srName)

  # Add changed mark if enabled and buffer is modified
  if config.changedMark and textBuffer.isModified:
    result.add part(" [+]", srMark)

proc buildGitInfo(
    gc: GitCacheState,
    textBuffer: TextBuffer,
    mode: StatusMode,
    config: StatusLineConfig,
    isActiveWindow: bool,
): seq[StatusItem] =
  ## Git parts (changed lines and branch name) shown ahead of the file name

  if mode.mode == EditorMode.FileTree:
    return

  # Git changed lines count (if enabled and active window or showGitInactive)
  if config.gitChangedLines and (isActiveWindow or config.showGitInactive):
    if textBuffer.fullPath.isSome:
      let counts = gc.gitDiffCounts(textBuffer)
      # Always show +N ~N -N format
      result.add part(
        " +" & $counts.added & " ~" & $counts.modified & " -" & $counts.deleted, srExtra
      )

  # Git branch name (if enabled and active window or showGitInactive)
  if config.gitBranchName and (isActiveWindow or config.showGitInactive):
    if textBuffer.fullPath.isSome:
      let branch = sanitizeForDisplay(gc.gitBranchName(textBuffer))
      if branch.len > 0:
        result.add part(" ᚠ " & branch, srExtra)

proc buildSearchCount(state: EditorState): seq[StatusItem] =
  ## The cursor's place among the search's matches, as Vim's `[3/10]`,
  ## `[?/??]` while it is being counted.
  if state.searchCount.isNone:
    return
  let count = state.searchCount.get
  if not count.complete:
    result.add part(" [?/??]", srExtra)
  elif count.total > 0:
    result.add part(fmt" [{count.current}/{count.total}]", srExtra)

proc lineEndingLabel(textBuffer: TextBuffer): string =
  ## Raw buffer: `lineEnding` is unused; report RAW.
  if not textBuffer.allowsTextTransforms:
    "RAW"
  else:
    $textBuffer.lineEnding

const
  WidestNumber = 999
    ## The ruler's field fits columns and git counts up to this, and grows
    ## with the cursor's line or the counts past it
  WidestModeText = block:
    var widest = ""
    for mode in EditorMode:
      for resumes in [
        none(EditorMode), some(EditorMode.Insert), some(EditorMode.Replace)
      ]:
        if modeLabel(mode, resumes).len > widest.len:
          widest = modeLabel(mode, resumes)
    for view in NormalModeViews:
      if viewLabel(view).len > widest.len:
        widest = viewLabel(view)
    for overlay in OverlayKind:
      if overlayLabel(overlay).len > widest.len:
        widest = overlayLabel(overlay)
    if PickerNormalLabel.len > widest.len:
      widest = PickerNormalLabel
    widest

proc windowModeText(
    state: EditorState, mode: StatusMode, isActiveWindow: bool
): string =
  ## The mode a window's status line names. Only the active window has an
  ## overlay or an Insert or Replace to resume.
  if isActiveWindow and state.overlay.isSome:
    state.overlayModeLabel
  else:
    modeLabel(
      mode,
      if isActiveWindow:
        state.resumedMode
      else:
        none(EditorMode),
    )

const MaxPlaceholderLen = "totalColumns".len

proc sanitizeMarked(raw: string, at: int): tuple[text: string, at: int] =
  ## `raw` as `sanitizeForDisplay` makes it, and where byte `at` of `raw` is in
  ## it, moved to the next character when inside one.
  result.at = -1
  var i = 0
  while i < raw.len:
    if result.at < 0 and i >= at:
      result.at = result.text.len
    let (r, size) = raw.charAtByte(i)
    result.text.add r.displayText
    i += size
  if result.at < 0:
    result.at = result.text.len

type RulerFacts = object
  ## Values both the ruler's text and its field use, looked up once
  lineLen: int ## Characters of the cursor's line in the view, 0 past its end
  counts: tuple[added, modified, deleted: int]

proc rulerFacts(
    gc: GitCacheState, buffers: StatusBuffers, cursor: BufferPosition
): RulerFacts =
  let view = buffers.view
  result.lineLen =
    if cursor.line < view.len:
      view.getLineLen(cursor.line)
    else:
      0
  if buffers.shown.fullPath.isSome:
    result.counts = gc.gitDiffCounts(buffers.shown)

proc expandSetupText(
    gc: GitCacheState,
    buffers: StatusBuffers,
    cursor: BufferPosition,
    mode: StatusMode,
    modeText, setupText: string,
    facts: RulerFacts,
    widest = false,
): tuple[text: string, cutAt: int] =
  ## Parse setupText format string and replace placeholders with the values of
  ## the window showing `buffers`: lines and columns of its view, the rest of
  ## the buffer it shows. `widest` puts what changes without the
  ## buffer changing at its widest, for the ruler's field: the last line, the
  ## widest mode, and columns and git counts at least `WidestNumber`, more when
  ## the cursor's line or the counts are.
  ## Supported placeholders:
  ##   {lineNumber}    - Current line number (1-indexed)
  ##   {totalLines}    - Total lines in buffer
  ##   {columnNumber}  - Current column number (1-indexed)
  ##   {totalColumns}  - Total columns in current line
  ##   {encoding}      - File encoding (e.g., "UTF-8")
  ##   {fileType}      - File type/language (e.g., "Nim", "Toml")
  ##   {percentage}    - Line percentage (e.g., "50%")
  ##   {mode}          - Current editor mode
  ##   {filename}      - File name's last component, as Vim's %t
  ##   {directory}     - Directory of the full name, as Vim's %:p:h, with the home shown as `~`
  ##   {filePath}      - File name as Vim's %f, with the home shown as `~`
  ##   {fullPath}      - Full name as Vim's %F, with the home shown as `~`
  ##   {lineEnding}    - Line ending (LF, CRLF, CR, or RAW for undecoded bytes)
  ##   {gitBranch}     - Git branch name
  ##   {gitChanges}    - Git changes (+N ~N -N)
  ##   {<}             - Where the ruler is cut when too wide; shows nothing
  ## The three names show as the file display does; see `shownFileName`.
  ## Blanks around the text go, but not those of a value.
  let
    view = buffers.view
    shown = buffers.shown
    totalLines = view.len
    # The last line also has the widest percentage
    currentLine =
      if widest:
        max(totalLines, cursor.line + 1)
      else:
        cursor.line + 1
    lineLen = facts.lineLen
    # Insert puts the cursor one past the line's end
    currentCol =
      if widest:
        max([WidestNumber, lineLen + 1, cursor.column + 1])
      else:
        cursor.column + 1
    totalCols =
      if widest:
        max(WidestNumber, lineLen)
      else:
        lineLen
    percentage =
      if widest:
        100
      elif totalLines > 0:
        int((currentLine.float / totalLines.float) * 100.0)
      else:
        0
    fileType =
      if shown.language != SourceLanguage.langNone:
        sourceLanguageToStr[shown.language]
      else:
        ""
    encoding = encodingToString(shown.encoding)
    modeStr = if widest: WidestModeText else: modeText

  # Get git info (uses cached values to avoid per-frame subprocess spawns)
  var gitBranch = ""
  var gitChanges = ""
  if shown.fullPath.isSome:
    gitBranch = sanitizeForDisplay(gc.gitBranchName(shown))
    var counts = facts.counts
    if widest:
      counts.added = max(WidestNumber, counts.added)
      counts.modified = max(WidestNumber, counts.modified)
      counts.deleted = max(WidestNumber, counts.deleted)
    gitChanges = "+" & $counts.added & " ~" & $counts.modified & " -" & $counts.deleted

  var
    raw = ""
    cutAt = -1
    valueStart = -1
    valueEnd = 0
    i = 0
  while i < setupText.len:
    let close =
      if setupText[i] == '{':
        setupText.find('}', i + 1, min(i + 1 + MaxPlaceholderLen, setupText.high))
      else:
        -1
    if close < 0:
      raw.add setupText[i]
      inc i
      continue
    let value =
      case setupText[i + 1 ..< close]
      of "lineNumber":
        $currentLine
      of "totalLines":
        $totalLines
      of "columnNumber":
        $currentCol
      of "totalColumns":
        $totalCols
      of "encoding":
        encoding
      of "lineEnding":
        lineEndingLabel(shown)
      of "fileType":
        fileType
      of "percentage":
        $percentage & "%"
      of "mode":
        modeStr
      of "filename":
        shownFileName(shown, mode, nfTail)
      of "directory":
        shownDirectory(shown.fullPathString)
      of "filePath":
        shownFileName(shown, mode, nfName)
      of "fullPath":
        shownFileName(shown, mode, nfFull)
      of "gitBranch":
        gitBranch
      of "gitChanges":
        gitChanges
      of "<":
        if cutAt < 0:
          cutAt = raw.len
        ""
      else:
        raw.add '{'
        inc i
        continue
    if value.len > 0:
      if valueStart < 0:
        valueStart = raw.len
      raw.add value
      valueEnd = raw.len
    i = close + 1
  # Blanks of the format go, not those of a value such as a file name
  const Blank = {'\0' .. ' ', '\x7f'}
  var
    first = 0
    last = raw.len
  let headEnd = if valueStart < 0: raw.len else: valueStart
  while first < headEnd and raw[first] in Blank:
    inc first
  while last > max(valueEnd, first) and raw[last - 1] in Blank:
    dec last
  raw = raw[first ..< last]
  cutAt =
    if cutAt < 0:
      0
    else:
      clamp(cutAt - first, 0, raw.len)
  let (text, at) = sanitizeMarked(raw, cutAt)
  (text: text, cutAt: at)

proc buildRuler(
    gc: GitCacheState,
    buffers: StatusBuffers,
    cursor: BufferPosition,
    modeText: string,
    mode: StatusMode,
    config: StatusLineConfig,
): Ruler =
  ## The ruler of the window showing `buffers` in `mode`, in the setupText
  ## format as Vim's 'rulerformat'. Not padded: the layout spaces it.
  if mode.mode == EditorMode.FileTree:
    return
  let
    format = config.effectiveSetupText
    facts = rulerFacts(gc, buffers, cursor)
  (result.text, result.cutAt) =
    expandSetupText(gc, buffers, cursor, mode, modeText, format, facts)
  result.fieldWidth = charDisplayWidth(
    expandSetupText(gc, buffers, cursor, mode, modeText, format, facts, widest = true).text
  )

const MinCutWidth = 3 ## Narrower, a cut file name shows nothing but its mark

proc lastColumns(text: string, width: int): string =
  ## The end of `text` that fits in `width` columns.
  var
    shownWidth = charDisplayWidth(text)
    byteOff = 0
  # Zero-width marks go with the character they combine with
  while byteOff < text.len:
    let (r, size) = text.charAtByte(byteOff)
    if shownWidth <= width and r.charWidth > 0:
      break
    shownWidth -= r.charWidth
    byteOff += size
  text[byteOff .. ^1]

proc cutFromLeft(text: string, width: int): string =
  ## `text` in `width` columns, losing its start with `<` marking the cut, or
  ## nothing when that leaves less than `MinCutWidth`. A leading separator
  ## space stays.
  if charDisplayWidth(text) <= width:
    return text
  if width < MinCutWidth:
    return
  let lead = if text.startsWith(' '): " " else: ""
  lead & "<" & lastColumns(text[lead.len .. ^1], width - lead.len - 1)

proc cutRuler(ruler: Ruler, width: int): string =
  ## `ruler`'s text in `width` columns as Vim cuts a ruler: losing what
  ## follows its cut with `<` marking it, or its end with `>` when what
  ## precedes the cut does not fit. Blanks fill what half a wide character
  ## leaves, keeping the start in place.
  if charDisplayWidth(ruler.text) <= width:
    return ruler.text
  let
    at = ruler.cutAt
    headWidth = charDisplayWidth(ruler.text[0 ..< at])
  result =
    if headWidth >= width:
      truncateToWidthWithSuffix(ruler.text, width, ">")
    else:
      ruler.text[0 ..< at] & "<" &
        lastColumns(ruler.text[at .. ^1], width - headWidth - 1)
  result.add ' '.repeat(max(width - charDisplayWidth(result), 0))

proc keptWidth(name: string): int =
  ## Columns `name` keeps before extras go: its last path component, behind
  ## the `<` of the cut.
  let
    lead = if name.startsWith(' '): 1 else: 0
    path =
      if name.endsWith('/'):
        name[0 ..< ^1]
      else:
        name
    slash = path.rfind('/')
  if slash < 0:
    charDisplayWidth(name)
  else:
    min(charDisplayWidth(name), lead + 1 + charDisplayWidth(name[slash + 1 .. ^1]))

proc layoutStatusLine(
    left: openArray[StatusItem], ruler: Ruler, width: int
): tuple[left: seq[string], ruler: string, rulerCol: int] =
  ## What of `left` and `ruler` a status line `width` columns wide shows, and
  ## the column the ruler starts at, laid out as Vim lays out a file name and
  ## a ruler: the ruler's field stays right of the middle and its text, flush
  ## right in it, loses its start (or what follows `{<}`, or its end when what
  ## precedes `{<}` does not fit), and the name gets the columns left of the
  ## field, losing its start. Labels keep their columns, extras go before the
  ## name loses its last path component (or a buffer name, having no path, any
  ## of itself), and the marks lose their start once the name is gone.
  var
    widths = newSeq[int](left.len)
    labelWidth, extraWidth, markWidth, nameKept = 0
  for i, item in left:
    widths[i] = charDisplayWidth(item.text)
    case item.role
    of srLabel:
      labelWidth += widths[i]
    of srExtra:
      extraWidth += widths[i]
    of srMark:
      markWidth += widths[i]
    of srName:
      nameKept += keptWidth(item.text)
    of srBufferName:
      nameKept += widths[i]

  # A blank column on each side of the ruler's field
  let field =
    min(ruler.fieldWidth, min(width div 2, width - min(labelWidth, width)) - 2)
  result.ruler = cutRuler(ruler, field)
  var room = width
  if result.ruler.len > 0:
    room = width - field - 2
    # Flush right: the field's spare columns go left of the ruler
    result.rulerCol = width - charDisplayWidth(result.ruler) - 1

  var dropped = newSeq[bool](left.len)
  for i in countdown(left.high, 0):
    if labelWidth + extraWidth + markWidth + nameKept <= room:
      break
    if left[i].role == srExtra:
      dropped[i] = true
      extraWidth -= widths[i]

  let
    fileRoom = room - labelWidth - extraWidth
    nameRoom = fileRoom - markWidth
  var
    marksAfter = markWidth
    used = 0
  result.left = newSeq[string](left.len)
  for i, item in left:
    if dropped[i]:
      continue
    result.left[i] =
      case item.role
      of srLabel, srExtra:
        # Kept extras fit: only labels wider than the window lose their end
        truncateToWidthWithSuffix(item.text, room - used, "")
      of srName, srBufferName:
        cutFromLeft(item.text, nameRoom)
      of srMark:
        # The marks after this one keep their columns, as Vim's trailing flags
        marksAfter -= widths[i]
        cutFromLeft(item.text, fileRoom - marksAfter)
    used += charDisplayWidth(result.left[i])

proc drawStatusLineRow(
    buffer: var Buffer,
    x, y, width: int,
    left: openArray[StatusItem],
    ruler: Ruler,
    labelStyle, lineStyle: Style,
) =
  ## Draw one status line in `width` columns from `x`, `left` from its left
  ## edge and `ruler` in its field by the right edge, as `layoutStatusLine`
  ## lays them out.
  let shown = layoutStatusLine(left, ruler, width)
  if width > 0:
    buffer.setString(x, y, " ".repeat(width), lineStyle)

  var leftX = x
  for i, item in left:
    if shown.left[i].len > 0:
      let style = if item.role == srLabel: labelStyle else: lineStyle
      leftX = buffer.setCharString(leftX, y, shown.left[i], style)

  if shown.ruler.len > 0:
    discard buffer.setCharString(x + shown.rulerCol, y, shown.ruler, lineStyle)

proc drawStatusLine(
    state: EditorState,
    buffers: StatusBuffers,
    cursor: BufferPosition,
    buffer: var Buffer,
    x, y, width: int,
    mode: StatusMode,
    config: StatusLineConfig,
    isActiveWindow, showMode, owesPreservedWork: bool,
    recordingLabel: string,
) =
  ## Draw the status line of a window in `mode` with its cursor at `cursor`.
  ## Only the active window shows an overlay, LSP progress and
  ## `recordingLabel`. `owesPreservedWork` is for `buffers.shown`.
  let modeText = state.windowModeText(mode, isActiveWindow)

  # Use overlay styles if an overlay is active, otherwise use mode styles
  let (labelStyle, lineStyle) =
    if isActiveWindow and state.overlay.isSome:
      (getOverlayLabelStyle(state.overlay.get), getOverlayStyle(state.overlay.get))
    else:
      (getStatusLineModeLabelStyle(mode), getStatusLineModeStyle(mode, isActiveWindow))

  var left: seq[StatusItem]
  if showMode:
    left.add part(fmt" {modeText} ", srLabel)
  if isActiveWindow and recordingLabel.len > 0:
    # Vim shows it after the mode message
    left.add part(fmt" {recordingLabel} ", srLabel)
  left.add buildGitInfo(state.git, buffers.shown, mode, config, isActiveWindow)
  left.add buildFileDisplay(
    buffers.shown, mode, config, owesPreservedWork, buffers.partial
  )
  if isActiveWindow:
    left.add state.buildSearchCount()
  if isActiveWindow and state.ui.lspProgressText.len > 0:
    # A blank column apart from the file name
    left.add part(fmt"  {sanitizeForDisplay(state.ui.lspProgressText)} ", srExtra)

  buffer.drawStatusLineRow(
    x,
    y,
    width,
    left,
    buildRuler(state.git, buffers, cursor, modeText, mode, config),
    labelStyle,
    lineStyle,
  )

proc renderStatusLine*(
    state: EditorState,
    buffers: StatusBuffers,
    buffer: var Buffer,
    statusLineY: int,
    config: StatusLineConfig,
    owesPreservedWork = false,
    recordingLabel = "",
) =
  ## Render the status line at the specified Y position
  if not state.showStatusLine:
    return

  state.drawStatusLine(
    buffers,
    state.cursor,
    buffer,
    buffer.area.x,
    statusLineY,
    buffer.area.width,
    state.activeWindow.statusMode,
    config,
    isActiveWindow = true,
    showMode = config.mode,
    owesPreservedWork,
    recordingLabel,
  )

proc renderWindowStatusLine*(
    state: EditorState,
    buffers: StatusBuffers,
    buffer: var Buffer,
    statusLineY: int,
    statusLineX: int,
    statusLineWidth: int,
    isActiveWindow: bool,
    windowMode: StatusMode,
    windowCursor: BufferPosition,
    config: StatusLineConfig,
    owesPreservedWork = false,
    recordingLabel = "",
) =
  ## Render a status line for a specific window. Only the active window shows
  ## `recordingLabel`.
  state.drawStatusLine(
    buffers,
    windowCursor,
    buffer,
    statusLineX,
    statusLineY,
    statusLineWidth,
    windowMode,
    config,
    isActiveWindow,
    # Show mode for active window, or inactive if showModeInactive
    showMode = config.mode and (isActiveWindow or config.showModeInactive),
    owesPreservedWork,
    recordingLabel,
  )
