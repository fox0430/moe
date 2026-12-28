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

## The undofile of each file buffer, as Vim's 'undofile': written when the
## buffer is saved to its file, read when the file is read into it. It is of use
## only for the text it was written for, so a change from elsewhere that is
## reloaded as an edit, as by a formatter run on save, has it written anew.

import std/[deques, options, os]

import pkg/results

import
  types/editor_types,
  buffer,
  config_sources,
  editor_substitute,
  logger,
  undo_file_format,
  undo_file_store
import buffer/undo_file

const
  MaxEntryBytes = 1_073_741_824
    ## The highest undoFileMaxBytes, and what 0 stands for: one larger could not
    ## be read back.
  MaxReadBytes* = MaxEntryBytes + 1024 * 1024
    ## The most an undofile may weigh to be read: `MaxEntryBytes`, and room for
    ## the header it does not count. Not of the limit now set, so lowering that
    ## does not throw away what was written before.

proc undoFileOn(e: Editor, buffer: TextBuffer): bool =
  e.config.standard.undoFile and buffer.fullPath.isSome and not buffer.isUtilityBuffer

proc undoFileLimits(e: Editor): UndoFileLimits =
  let
    entries = e.config.standard.undoFileMaxEntries
    bytes = e.config.standard.undoFileMaxBytes
  UndoFileLimits(
    entries:
      if entries == 0:
        high(int)
      else:
        entries,
    bytes: if bytes == 0: MaxEntryBytes else: bytes,
  )

proc undoDirOf(e: Editor): string =
  expandUndoDir(e.config.standard.undoDir, e.state.timing.configSources.configDir)

proc undoFileOf(e: Editor, buffer: TextBuffer): string =
  undoFilePath(e.undoDirOf, buffer.fullPathString)

proc warnFor(buffer: TextBuffer, path: string) =
  ## Start over what the user was told of, for an undofile not told of yet.
  if buffer.undoFileWarned.path != path:
    buffer.undoFileWarned = (path, {})

proc newWarning(
    buffer: TextBuffer, warning: UndoFileWarning, msg: string
): seq[string] =
  ## Log `msg`, and give it for the user the first time `warning` befalls
  ## `buffer`: auto save would repeat it every few minutes.
  logError("undofile", msg & " (of " & buffer.fullPathString & ")")
  if warning notin buffer.undoFileWarned.warnings:
    buffer.undoFileWarned.warnings.incl warning
    result.add msg

proc newFileWarning(
    buffer: TextBuffer, warning: UndoFileWarning, msg: string
): seq[string] =
  ## `newWarning` for what is wrong with the undofile itself, which it names.
  buffer.newWarning(warning, msg & ": " & buffer.undoFileWarned.path)

proc writeFailed(buffer: TextBuffer, failure: UndoFileWriteFailure): seq[string] =
  let warning =
    case failure.issue
    of uwiNotUndoFile:
      ufwNotUndoFile
    of uwiNotOwner:
      ufwNotOwner
    of uwiFailed:
      ufwWriteFailed
    of uwiKept:
      logInfo("undofile", failure.msg & ": " & buffer.undoFileWarned.path)
      return
  buffer.newFileWarning(warning, "Undo history not saved: " & failure.msg)

proc isOfFile(header: UndoFileHeader, buffer: TextBuffer): bool =
  header.path == resolvedUndoPath(buffer.fullPathString)

proc isOfText(header: UndoFileHeader, buffer: TextBuffer): bool =
  header.isOfFile(buffer) and header.sameSize(buffer.textSize) and
    header.sameText(buffer.textDigest)

proc readUndoFileFor*(e: Editor, buffer: TextBuffer) =
  ## After `buffer` was read from its file: take up the undo history the
  ## undofile keeps, if it is of this very text. A buffer with a history reads
  ## nothing. What went wrong is queued as a notice: the command that read the
  ## file has yet to report.
  if buffer.hasUndoHistory:
    # That history is the one to keep.
    return
  # Any history that was of an undofile is gone.
  reset buffer.undoFileInUse
  if not e.undoFileOn(buffer):
    return
  let fullPath = buffer.fullPathString
  if not fileExists(fullPath):
    return

  let path = e.undoFileOf(buffer)
  buffer.warnFor(path)
  template problem(warning: UndoFileWarning, msg: string) =
    for said in buffer.newFileWarning(warning, msg):
      buffer.noteUndoFile(said)

  template unread(failure: UndoFileReadFailure) =
    case failure.issue
    of uriMissing:
      discard
    of uriNotRegular, uriNotOwner:
      logInfo("undofile", "Not read: " & failure.msg & ": " & path)
    of uriTooLarge, uriFailed:
      problem(ufwNotRead, "Undo file not read: " & failure.msg)

  template unreadable(failure: UndoFileFailure) =
    case failure.kind
    of ufeVersion:
      problem(ufwNewerForm, "Undo file not read: " & failure.msg)
    of ufeCorrupt:
      problem(ufwBroken, "Undo file is broken: " & failure.msg)

  # Taken first, so one replaced meanwhile is not taken for the one read.
  let stamp = captureFileStamp(path)
  # The head first: one of no use is not read whole.
  let head = readUndoFileHead(path)
  if head.isErr:
    unread(head.error)
    return
  let header = decodeHeader(head.get)
  if header.isErr:
    unreadable(header.error)
    return
  # As Vim, one of another text goes unsaid.
  if not header.get.isOfText(buffer):
    logInfo("undofile", "Of another text, not read: " & path)
    return
  var data = readUndoFile(path, MaxReadBytes)
  if data.isErr:
    unread(data.error)
    return
  var decoded = decodeUndoFile(data.get)
  data.get.reset
  if decoded.isErr:
    unreadable(decoded.error)
    return
  # Another moe may have replaced it since the head was read.
  if decoded.get[0] != header.get:
    logInfo("undofile", "Of another text, not read: " & path)
    return
  var history = move decoded.get[1]
  let dropped = history.fit
  if dropped.isErr:
    problem(ufwBroken, "Undo file is broken: " & dropped.error)
    return
  if dropped.get.len > 0:
    logInfo(
      "undofile",
      "Left out: " & $dropped.get.len & " that did not fit, first " & dropped.get[0],
    )
  # Saved from a raw buffer, whose bad bytes are gone from the text by now.
  if buffer.allowsTextTransforms:
    let undecodable = history.keepDecodable
    if undecodable > 0:
      logInfo(
        "undofile", "Left out: " & $undecodable & " past undecodable bytes: " & path
      )
  buffer.restoreUndoFileHistory(move history)
  buffer.undoFileInUse = (path, stamp)

proc isAnothers(buffer: TextBuffer): bool {.raises: [].} =
  ## Whether what is at the path of the undofile in use is no longer that one.
  ## Most likely another moe's, with its own steps, which this history has only
  ## as a single change. What it holds is not asked: it may be in a newer form.
  let
    (path, stamp) = buffer.undoFileInUse
    now = captureFileStamp(path)
  now.observed != fileObservedAbsent and now != stamp

proc writeUndoFileFor*(
    e: Editor, buffer: TextBuffer, keepAnothers = false
): seq[string] =
  ## After `buffer` was saved to its own file: keep its undo history for the
  ## next session. As in Vim, any history is written, done since or not: the
  ## undofile may be of another moe's text by now, and the last to save has its
  ## history kept. It is never removed, unlike Vim: one of another text is of
  ## use again when the file has that text back. Nothing here fails the save;
  ## what went wrong is returned, to show below its message. `keepAnothers`
  ## leaves one that another moe has written since.
  if not e.undoFileOn(buffer):
    return
  # A `:s` preview's lines are none of the history's.
  if e.previewIsOn(buffer):
    return
  if not buffer.hasUndoHistory and not buffer.inTransaction:
    return
  let path = e.undoFileOf(buffer)
  buffer.warnFor(path)
  let limits = e.undoFileLimits
  var built = buildUndoFileHistory(buffer, limits)
  if built.isErr:
    return buffer.newWarning(ufwCheckFailed, "Undo history not saved: " & built.error)
  buffer.undoFileWarned.warnings.excl ufwCheckFailed

  # Else only what could be redone may be over the limit.
  let hasLastChange = buffer.undoStack.len > 0 or buffer.hasOpenChanges
  if built.get.history.entries.len == 0:
    if built.get.cutShort:
      result = buffer.newWarning(
        ufwCutShort, "Undo history not saved: it no longer fits the text"
      )
    elif built.get.overBytes:
      let change = if hasLastChange: "last change" else: "undone change"
      result = buffer.newWarning(
        ufwOverLimit,
        "Undo history not saved: the " & change & " is over undoFileMaxBytes",
      )
    elif buffer.hasUndoHistory:
      logInfo("undofile", "No undo entry to keep: " & buffer.fullPathString)
    return

  var header = buffer.textDigest
  header.path = resolvedUndoPath(buffer.fullPathString)
  # Asked again at the last: another moe may save while this is made.
  let keepsOther =
    if keepAnothers:
      proc(): bool {.raises: [].} =
        buffer.isAnothers
    else:
      nil
  let wrote = writeUndoFile(path, encodeUndoFile(header, built.get.history), keepsOther)
  if wrote.isErr:
    return buffer.writeFailed(wrote.error)
  buffer.undoFileInUse = (path, wrote.get)
  buffer.undoFileWarned.warnings =
    buffer.undoFileWarned.warnings * {ufwCutShort, ufwOverLimit}
  if built.get.cutShort:
    result = buffer.newWarning(
      ufwCutShort, "Undo history saved in part: the rest no longer fits the text"
    )
    return
  buffer.undoFileWarned.warnings.excl ufwCutShort
  if built.get.overBytes and built.get.history.current == 0 and hasLastChange:
    # Only what could be redone was kept.
    result = buffer.newWarning(
      ufwOverLimit,
      "Undo history saved in part: the last change is over undoFileMaxBytes",
    )
  else:
    buffer.undoFileWarned.warnings.excl ufwOverLimit

proc followsUndoFile(e: Editor, buffer: TextBuffer): bool =
  ## Whether `buffer`'s history is in the undofile it would be saved to now.
  e.undoFileOn(buffer) and buffer.undoFileInUse.path.len > 0 and
    buffer.undoFileInUse.path == e.undoFileOf(buffer)

proc rewriteUndoFile(e: Editor, buffer: TextBuffer): seq[string] =
  ## After a change from elsewhere was taken in as an edit: as Vim, write the
  ## undofile anew, being of the text before. Only one this history was read
  ## from or written to: a file merely changed elsewhere gets none, and one kept
  ## for another text, or written by another moe since, stays. Returns what went
  ## wrong.
  if buffer.isModified or not e.followsUndoFile(buffer) or buffer.isAnothers:
    return
  e.writeUndoFileFor(buffer, keepAnothers = true)

proc noteReadForUndoFile*(e: Editor, buffer: TextBuffer) =
  ## After `buffer` was read from its file: take up its undofile, or write it
  ## anew if the buffer kept its history over the read.
  if not buffer.hasUndoHistory:
    e.readUndoFileFor(buffer)
    return
  for warning in e.rewriteUndoFile(buffer):
    buffer.noteUndoFile(warning)

proc readUndoFiles*(e: Editor) =
  ## After 'undofile' may have come on or its directory changed: take up the
  ## undofiles of the buffers already open. As in Vim, one edited by then keeps
  ## its own history, which its next save writes over what the undofile kept;
  ## an Insert with nothing typed is no edit. A config applied for anything else
  ## looks at none.
  let dir =
    if e.config.standard.undoFile:
      some(e.undoDirOf)
    else:
      none(string)
  if dir == e.state.timing.undoDirInUse:
    return
  e.state.timing.undoDirInUse = dir
  for buffer in e.buffers:
    if buffer.isModified or buffer.hasOpenChanges or e.previewIsOn(buffer):
      continue
    # Made read-only meanwhile, its transaction could not be opened again.
    if buffer.readOnly and buffer.inTransaction:
      continue
    e.readUndoFileFor(buffer)
