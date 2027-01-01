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

## A picker's preview of the selected item: a buffer of the editor as it is,
## or the start of a file no buffer holds, read as `:e` reads it once the
## selection rests on it, kept for a few files and highlighted a frame's
## budget at a time.

import std/[monotimes, options, os, strutils, times]

when not defined(moe.embedded):
  import std/tables

import pkg/results

import ../types/editor_types
import
  ../[
    types, buffer, editor_buffers, encoding, buffer_load_config, unicode_utils,
    wanted_column,
  ]
import session, layout, preview_matches

when not defined(moe.embedded):
  import ../terminal_mode

const
  PreviewMaxBytes* = 1024 * 1024 ## The start of a larger file is read
  PreviewSettle* = initDuration(milliseconds = 50)
    ## How long the selection rests on a file or a terminal before it is read
  PreviewTerminalInterval* = initDuration(milliseconds = 200)
    ## How long between two readings of a terminal that prints: each goes over
    ## its scrollback
  PreviewMatchWait = initDuration(milliseconds = 4)
    ## How long a frame waits for the matches it asked for: those of an
    ## ordinary screen come in it, so it is not drawn without them first
  PreviewMatchRetry = initDuration(milliseconds = 500)
    ## How long until a search that got no thread is asked for again
  PreviewReadsKept = 8
  PreviewHighlightBudget = 2000
    ## Highlighted a frame, in lines; a long one can cost more
  Title = "Preview"

type PickerPreviewView* = object
  title*: string
  message*: string ## Why the item shows nothing
  buffer*: TextBuffer ## Nil with nothing to show
  topLine*: int
  markLine*: Option[int] ## The line of the item's hit, marked
  markColumn*: int ## The byte of the hit's match in that line
  ofSearch*: bool ## The items are a search's: its matches are lit, not hlsearch's
  search*: Option[PickerSearchSpec]
    ## What the search the items came from matches; none with none to light

proc cutAtLineEnd*(head: string, encoding: CharacterEncoding): string =
  ## `head`, the start of a longer file in `encoding`, up to and with its last
  ## line ending, or to its last whole character with none, so it decodes as
  ## the file does: a cut in a character fails the decode, and the text shows
  ## raw.
  case encoding
  of CharacterEncoding.utf8:
    let lineEnd = head.rfind('\n')
    if lineEnd >= 0:
      return head[0 .. lineEnd]
    let tail = head.utf8TruncatedTailStart
    if tail >= 0:
      head[0 ..< tail]
    else:
      head
  of CharacterEncoding.utf16, CharacterEncoding.utf16Le, CharacterEncoding.utf16Be,
      CharacterEncoding.utf32, CharacterEncoding.utf32Le, CharacterEncoding.utf32Be:
    let
      unit =
        if encoding in {
          CharacterEncoding.utf16, CharacterEncoding.utf16Le, CharacterEncoding.utf16Be
        }: 2 else: 4
      littleEndian =
        case encoding
        of CharacterEncoding.utf16Le, CharacterEncoding.utf32Le:
          true
        of CharacterEncoding.utf16, CharacterEncoding.utf32:
          head.startsWith("\xFF\xFE")
        else:
          false
      zeros = repeat('\0', unit - 1)
      newline =
        if littleEndian:
          "\n" & zeros
        else:
          zeros & "\n"
    var whole = head.len - head.len mod unit
    var i = whole - unit
    while i >= 0:
      if head.continuesWith(newline, i):
        return head[0 ..< i + unit]
      i -= unit
    if unit == 2 and whole >= 2:
      # A high surrogate wants the low one the cut left out.
      let (a, b) = (ord(head[whole - 2]), ord(head[whole - 1]))
      let last =
        if littleEndian:
          a or b shl 8
        else:
          a shl 8 or b
      if last in 0xD800 .. 0xDBFF:
        whole -= 2
    head[0 ..< whole]
  else:
    head

proc readHead(path: string, limit: int, size: int64): string =
  ## The start of `path` as it is now, `limit` bytes at most. `size`, what it
  ## held when looked at, only sizes the first read: it may have grown or
  ## shrunk since.
  var f: File
  if not f.open(path, fmRead):
    raise newException(IOError, "cannot open the file")
  defer:
    f.close()
  result = newString(int(clamp(size + 1, 1'i64, limit.int64)))
  var got = 0
  while true:
    got += f.readBuffer(result[got].addr, result.len - got)
    if got < result.len or result.len == limit:
      break
    result.setLen(min(limit, result.len * 2))
  result.setLen(got)

proc readPreview*(path: string, config: EditorConfig): PreviewRead =
  ## The file at `path` read for the preview: decoded as `:e` decodes it, its
  ## start when it is larger than `PreviewMaxBytes`, and into a buffer the
  ## editor does not hold. Anything but a regular file is not read: opening a
  ## pipe waits for a writer.
  result.path = path
  result.stamp = captureFileStamp(path)
  let size = regularFileSize(path)
  if size < 0:
    result.message =
      if dirExists(path):
        "A directory"
      else:
        try:
          discard getFileInfo(path)
          "Not a regular file"
        except OSError:
          "No such file"
    return
  var head: string
  try:
    # A byte past the limit tells a cut from a file of the limit's size.
    head = readHead(path, PreviewMaxBytes + 1, size)
  except IOError, OSError:
    result.message = "Cannot read: " & getCurrentExceptionMsg().forDisplay
    return
  # Decided from the whole start read, before the cut leaves less of it.
  var encoding = CharacterEncoding.unknown
  if head.len > PreviewMaxBytes:
    result.cut = true
    head.setLen(PreviewMaxBytes)
    encoding = detectCharacterEncoding(head)
    head = head.cutAtLineEnd(encoding)
  # Taken before the binary check on purpose: hashing a binary head for nothing
  # costs less than keeping a copy of every text head until after the decode.
  let raw = fingerprint(head)
  var decoded = decodeForBuffer(move head, encoding)
  if decoded.hasBinaryContent:
    result.message = "A binary file"
    return
  let b = newTextBuffer(detached = true)
  b.loadWithConfig(config):
    let loaded = b.loadFileWithDecoded(path, raw, decoded, raw.size, some(result.stamp))
    if loaded.isErr:
      result.message = "Cannot read: " & loaded.error.forDisplay
      return
  result.buffer = b

proc findRead(reads: seq[PreviewRead], path: string): int =
  for i, read in reads:
    if read.path == path:
      return i
  -1

proc subjectOfFile(e: Editor, path: string, isLocation: bool): PreviewSubject =
  let held = bufferHoldingPath(e.buffers, path)
  if held.isSome:
    PreviewSubject(
      kind: pvBuffer,
      buffer: held.get.id,
      differs: isLocation and (held.get.isModified or held.get.isExternallyModified),
    )
  else:
    PreviewSubject(kind: pvFile, path: path)

proc subjectOf(e: Editor, target: PickerTarget): PreviewSubject =
  ## A file a buffer holds shows the buffer, edits and all: what opening the
  ## item shows, a hit's line where the cursor goes. Whether that buffer still
  ## holds the file a hit was found in is looked at here, as the selection
  ## comes, not on every frame.
  case target.kind
  of ptkBuffer:
    if e.isTerminalBuffer(target.buffer):
      PreviewSubject(kind: pvTerminal, session: target.buffer)
    else:
      PreviewSubject(kind: pvBuffer, buffer: target.buffer)
  of ptkFile:
    e.subjectOfFile(target.path, isLocation = false)
  of ptkLocation:
    e.subjectOfFile(target.locPath, isLocation = true)
  of ptkExCommand:
    PreviewSubject(kind: pvNone)

proc selectedItemIndex(s: PickerSession): Option[int] =
  let row = s.selectedRow
  if row < 0:
    none(int)
  else:
    some(s.rowItem(row))

proc previewSubject*(e: Editor, now: MonoTime): PreviewSubject =
  ## The selected item's subject, worked out again when the selection moved
  ## to another item. A file read before is read again if it changed since.
  let s = e.state.picker
  let item = s.selectedItemIndex
  if item != s.preview.item:
    s.preview.item = item
    s.preview.since = now
    when not defined(moe.embedded):
      s.preview.terminal = TerminalText()
    s.preview.subject =
      if item.isSome:
        e.subjectOf(s.targetOf(item.get))
      else:
        PreviewSubject(kind: pvNone)
    if s.preview.subject.kind == pvFile:
      let path = s.preview.subject.path
      let i = s.preview.reads.findRead(path)
      if i >= 0 and s.preview.reads[i].stamp != captureFileStamp(path):
        s.preview.reads.delete(i)
  s.preview.subject

proc showsPickerPreview*(state: EditorState): bool =
  ## Whether the open picker's items have something to preview and
  ## `[Picker] preview` is on.
  not state.picker.isNil and state.picker.previews and state.config.picker.preview

proc previewedBuffer*(state: EditorState): Option[BufferId] =
  ## The editor's buffer the open picker previews, as last worked out.
  if state.isPickerOverlay and state.showsPickerPreview and
      state.picker.preview.subject.kind == pvBuffer:
    some(state.picker.preview.subject.buffer)
  else:
    none(BufferId)

when not defined(moe.embedded):
  proc shownTerminal(e: Editor, id: BufferId): TerminalText =
    ## What the preview shows of the Terminal session `id`: in Terminal-Normal
    ## the text its windows browse, else the preview's own reading of it.
    let session = e.terminalStates.getOrDefault(id)
    if not session.isNil and session.inTerminalNormal:
      session.text
    else:
      e.state.picker.preview.terminal

proc readTerminal(e: Editor, id: BufferId, now: MonoTime) =
  ## Bring the preview's text of the Terminal session `id` up to its screen.
  ## One in Terminal-Normal is not read (`shownTerminal`).
  when not defined(moe.embedded):
    let session = e.terminalStates.getOrDefault(id)
    if session.isNil or session.inTerminalNormal:
      return
    template preview(): untyped =
      e.state.picker.preview

    if preview.terminal.buffer.isNil:
      preview.terminal.buffer = newTextBuffer(detached = true)
      preview.terminal.buffer.isUtilityBuffer = true
    preview.terminal.refresh(session.grid)
    preview.terminalReadAt = now
    e.state.redraw.request(rrPicker)

proc advanceTerminalPreview(e: Editor, id: BufferId, now: MonoTime) =
  ## Read the Terminal session `id` once the selection rested on it, then as it
  ## prints.
  when not defined(moe.embedded):
    let session = e.terminalStates.getOrDefault(id)
    if session.isNil:
      return
    let
      preview = addr e.state.picker.preview
      due =
        if preview.terminal.buffer.isNil:
          now - preview.since >= PreviewSettle
        else:
          preview.terminal.changes != session.grid.changes and
            now - preview.terminalReadAt >= PreviewTerminalInterval
    if due:
      e.readTerminal(id, now)

proc advancePickerPreview*(e: Editor, now: MonoTime, onScreen: bool) =
  ## Read the selected item's file or terminal once the selection rested on it
  ## for `PreviewSettle`, so items gone over at a key's repeat are not read, and
  ## highlight a file a frame's budget at a time: the editor's sweep goes over its
  ## own buffers only. Nothing is read while the screen has no room for the
  ## preview (`onScreen` false).
  if not e.state.showsPickerPreview:
    # Turned back on, the selection is looked at anew, file stamp included;
    # with no selection the last subject would stay.
    if not e.state.picker.isNil:
      e.state.picker.preview.item = none(int)
      e.state.picker.preview.subject = PreviewSubject(kind: pvNone)
      e.state.picker.preview.reads.setLen(0)
      e.state.picker.preview.scrollItem = none(int)
      when not defined(moe.embedded):
        e.state.picker.preview.terminal = TerminalText()
    return
  if not onScreen:
    return
  let s = e.state.picker
  let subject = e.previewSubject(now)
  if subject.kind == pvTerminal:
    e.advanceTerminalPreview(subject.session, now)
  if subject.kind != pvFile:
    return
  template reads(): untyped =
    s.preview.reads

  let i = reads.findRead(subject.path)
  if i < 0:
    if now - s.preview.since < PreviewSettle:
      return
    reads.insert(readPreview(subject.path, e.config), 0)
    if reads.len > PreviewReadsKept:
      reads.setLen(PreviewReadsKept)
    # Read once the selection settled, not as a key came.
    e.state.redraw.request(rrPicker)
  elif i > 0:
    let read = reads[i]
    reads.delete(i)
    reads.insert(read, 0)
  let shown = reads[0].buffer
  if shown != nil:
    let awaited = shown.highlightNeedsUpdate
    if shown.advanceHighlight(PreviewHighlightBudget) > 0 or awaited:
      e.state.redraw.request(rrPicker)

proc shownBuffer(
    e: Editor, subject: PreviewSubject
): tuple[buffer: TextBuffer, message: string, cut: bool] =
  ## What `subject` shows now, from the buffers and the files read only.
  case subject.kind
  of pvNone:
    discard
  of pvBuffer:
    let b = e.bufferById(subject.buffer)
    if b.isNone:
      result.message = "Buffer no longer available"
    else:
      result.buffer = b.get
  of pvTerminal:
    when not defined(moe.embedded):
      if subject.session in e.terminalStates:
        result.buffer = e.shownTerminal(subject.session).buffer
      else:
        result.message = "Buffer no longer available"
  of pvFile:
    let i = e.state.picker.preview.reads.findRead(subject.path)
    if i >= 0:
      let read = e.state.picker.preview.reads[i]
      result.buffer = read.buffer
      result.message = read.message
      result.cut = read.cut

proc hitAt(s: PickerSession, item: Option[int]): Option[tuple[line, column: int]] =
  ## The line and byte of the hit `item` names, if it names one.
  if item.isSome and item.get < s.items.len:
    let target = s.items[item.get].target
    if target.kind == ptkLocation:
      return some((int(target.line), int(target.column)))
  none(tuple[line, column: int])

proc hitLine(s: PickerSession, item: Option[int]): Option[int] =
  ## The line of the hit `item` names, if it names one.
  let at = s.hitAt(item)
  if at.isSome:
    some(at.get.line)
  else:
    none(int)

proc previewStart(
    s: PickerSession, item: Option[int], height: int, lineCount = int.high
): int =
  ## The top line of `item`'s preview of `lineCount` lines before a scroll:
  ## its hit's line in the middle of `height` rows, as telescope's grep
  ## previewer does with `zz`, or the last rows for a hit past the lines read;
  ## else a terminal's last rows, or the first line.
  let line = s.hitLine(item)
  if line.isNone:
    if s.preview.subject.kind == pvTerminal:
      max(0, lineCount - height)
    else:
      0
  elif line.get >= lineCount:
    max(0, lineCount - height)
  else:
    max(0, line.get - height div 2)

proc rowsDropped(e: Editor): int =
  ## How many rows were ever cut from the top of the previewed terminal's text;
  ## 0 for anything else.
  when not defined(moe.embedded):
    let subject = e.state.picker.preview.subject
    if subject.kind == pvTerminal:
      return e.shownTerminal(subject.session).dropped

proc previewTop(e: Editor, item: Option[int], height: int, lineCount = int.high): int =
  ## The top line of `item`'s preview of `lineCount` lines: where a scroll
  ## left it, else where it starts; short of the last line, or no further than
  ## a terminal's last rows, whose text a cleared screen makes shorter.
  let s = e.state.picker
  let
    top =
      if s.preview.scrollItem == item:
        s.preview.scrollTop - (e.rowsDropped - s.preview.scrollDropped)
      else:
        s.previewStart(item, height, lineCount)
    rows = if s.preview.subject.kind == pvTerminal: height else: 1
  clamp(top, 0, max(0, lineCount - rows))

proc scrollPickerPreview*(e: Editor, lines: int, now: MonoTime, height: int) =
  ## Scroll the selected item's preview of `height` rows `lines` down, up when
  ## negative, as Vim's CTRL-E and CTRL-Y: no further than the last line at
  ## the top. A file still to be read has no last line yet; a terminal is read
  ## now, to scroll from its last rows, and goes no further than those.
  if not e.state.showsPickerPreview:
    return
  let s = e.state.picker
  let subject = e.previewSubject(now)
  when not defined(moe.embedded):
    if subject.kind == pvTerminal and s.preview.terminal.buffer.isNil:
      e.readTerminal(subject.session, now)
  let shown = e.shownBuffer(subject)
  let item = s.preview.item
  if item.isNone:
    return
  let lineCount = if shown.buffer != nil: shown.buffer.len else: int.high
  s.preview.scrollTop =
    clamp(e.previewTop(item, height, lineCount) + lines, 0, max(0, lineCount - 1))
  s.preview.scrollDropped = e.rowsDropped
  s.preview.scrollItem =
    if subject.kind == pvTerminal and s.preview.scrollTop >= lineCount - height:
      # Back at its last rows, which it follows.
      none(int)
    else:
      item

proc pickerPreviewView*(e: Editor, height: int): PickerPreviewView =
  ## What the preview of `height` rows shows of the selected item, as the
  ## frame worked it out.
  if not e.state.showsPickerPreview:
    return
  let s = e.state.picker
  let item = s.selectedItemIndex
  if item != s.preview.item:
    return
  if s.preview.subject.kind == pvNone:
    return
  let shown = e.shownBuffer(s.preview.subject)
  let at = s.hitAt(item)
  let hit =
    if at.isSome:
      some(at.get.line)
    else:
      none(int)
  result.title = Title
  if shown.cut:
    result.title.add " (first " & $(PreviewMaxBytes div (1024 * 1024)) & " MiB"
    if hit.isSome and shown.buffer != nil and hit.get >= shown.buffer.len:
      result.title.add ", line " & $(hit.get + 1) & " past it"
    result.title.add ")"
  elif s.preview.subject.kind == pvBuffer and s.preview.subject.differs:
    result.title.add " (buffer differs from the file searched)"
  result.message = shown.message
  result.buffer = shown.buffer
  result.ofSearch = s.listsMatches
  # The items' run, not the one typed since: their hits are its matches.
  if not s.run.isNil and s.run.kind == prkSearch and s.run.spec.pattern.len > 0:
    result.search = some(s.run.spec.matchPart)
  if shown.buffer != nil:
    result.topLine = e.previewTop(item, height, shown.buffer.len)
    if hit.isSome and hit.get < shown.buffer.len:
      result.markLine = hit
      result.markColumn = at.get.column

proc followPreviewEnd*(e: Editor, height: int) =
  ## Let a scrolled terminal whose text shrank to its last rows, in a preview
  ## of `height` rows, follow them again.
  if not e.state.showsPickerPreview or height <= 0:
    return
  let s = e.state.picker
  if s.preview.scrollItem.isNone or s.preview.subject.kind != pvTerminal:
    return
  let view = e.pickerPreviewView(height)
  if view.buffer != nil and view.topLine >= view.buffer.len - height:
    s.preview.scrollItem = none(int)

proc previewLeftCell*(view: PickerPreviewView, width, height, tabStop: int): int =
  ## The cell of the lines the rows of `view`, `width` cells of text, start at:
  ## one sideways scroll for all, so the hit's match is on screen, in the middle
  ## when past the right edge, as Vim's 'sidescroll' 0 puts the cursor. None
  ## once the hit's line is scrolled out of the rows.
  if view.markLine.isNone or view.markLine.get >= view.buffer.len or width <= 0 or
      view.markLine.get notin view.topLine ..< view.topLine + height:
    return 0
  let
    line = view.buffer.sharedLine(view.markLine.get)
    column = byteToCharPos(line.text, min(view.markColumn, line.text.len))
    span = line.text.cellSpan(column, tabStop)
  if span.last >= width:
    max(0, span.first - width div 2)
  else:
    0

proc previewMatchKey*(
    view: PickerPreviewView, width, height, tabStop: int
): PreviewMatchKey =
  ## What the matches in the rows of `view` depend on. Reads no line, as every
  ## frame asks, drawn or not.
  PreviewMatchKey(
    search: view.search.get,
    buffer: view.buffer.id,
    contentVersion: view.buffer.contentVersion,
    markLine: view.markLine,
    markColumn: view.markColumn,
    topLine: view.topLine,
    width: width,
    height: height,
    tabStop: tabStop,
  )

proc askMatches(view: PickerPreviewView, key: PreviewMatchKey): PreviewMatches =
  ## Ask for the matches in the rows `key` says.
  let leftCell = view.previewLeftCell(key.width, key.height, key.tabStop)
  var rows: seq[PreviewMatchRow]
  for line in key.topLine ..< min(key.topLine + key.height, view.buffer.len):
    let
      shared = view.buffer.sharedLine(line)
      shown = shared.text.shownFrom(leftCell, key.width, key.tabStop)
    rows.add PreviewMatchRow(
      line: shared, column: shown.column, first: shown.startByte, last: shown.endByte
    )
  let hitRow =
    if view.markLine.isSome:
      view.markLine.get - key.topLine
    else:
      -1
  PreviewMatches(
    key: key, ticket: askPreviewMatches(key.search, rows, hitRow, view.markColumn)
  )

proc advancePreviewMatches*(
    e: Editor, rect: PickerRect, until = getMonoTime() + PreviewMatchWait
) =
  ## Find the matches the preview drawn at `rect` lights, asking for them again
  ## only as what it shows changes, or a while after there was no thread to look
  ## for them. A screen slow to search is drawn without
  ## them, and again as they come. They are waited for no later than `until`,
  ## and not while input waits.
  let s = e.state.picker
  if s.isNil:
    return
  template matches(): untyped =
    s.preview.matches

  # A column of margin after the border.
  let
    width = rect.width - 1
    view = e.pickerPreviewView(rect.height)
  if view.buffer.isNil or view.search.isNone or width <= 0 or rect.height <= 0:
    if matches.ticket != 0:
      dropPreviewMatches()
    matches = PreviewMatches()
    return
  let key = view.previewMatchKey(width, rect.height, e.state.tabStop(view.buffer))
  let now = getMonoTime()
  if matches.key == key and matches.ticket == 0 and
      (matches.askAgainAt.isNone or now < matches.askAgainAt.get):
    return
  var waitUntil = now
  # One not asked for any more: the picker was closed meanwhile, and resumed.
  if matches.key != key or not matches.ticket.previewMatchesAsked:
    matches = view.askMatches(key)
    if matches.ticket == 0:
      matches.askAgainAt = some(now + PreviewMatchRetry)
      return
    if not stoppedMatchesAtWork():
      waitUntil = min(now + PreviewMatchWait, until)
  while true:
    let found = takePreviewMatches(matches.ticket)
    if found.isSome:
      matches.ticket = 0
      matches.rows = found.get
      e.state.redraw.request(rrPicker)
      return
    if getMonoTime() >= waitUntil:
      return
    # Keys read during a wait in place are held where `inputArrived` does not look.
    if not e.inputArrived.isNil and not e.waitingInPlace and e.inputArrived():
      return
    sleep(0)
