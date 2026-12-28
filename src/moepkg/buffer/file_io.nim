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

## File I/O: loadFile / saveFile / getFileContent / reloadFile,
## plus encoding detection/transcoding (UTF-16/32 are stored as UTF-8
## internally and encoded back on save), line-ending normalization, and
## progressive syntax-highlight initialization for the first chunk of
## the file.

import std/[hashes, options, os, strutils]

import pkg/results

import ../[encoding, highlight, logger, path_key]

when defined(posix):
  import std/posix
import core, atomic_write, edit, undo
import highlight as buffer_highlight

export WritePremise, writePremise

type
  DecodedFileContent = object ## Result of `decodeFileContent`.
    text: string ## Decoded UTF-8, or the original bytes when decoding failed.
    encoding: CharacterEncoding
    hasBom: bool
    decodeFailed: bool
    decodeError: string ## Only set when `decodeFailed`.
    attemptedEncoding: Option[CharacterEncoding]
      ## The encoding the bytes were read as, or `none` when nothing was
      ## attempted; `encoding` is reset to unknown on failure.

  FileShape* = object
    ## How a file was written, and so what a save of it has to put back. A
    ## buffer option rather than part of its text: like vim's `fileformat` and
    ## `fileencoding`, these survive an undo.
    encoding*: CharacterEncoding
    hasBom*: bool
    lineEnding*: LineEnding
    endOfLine*: bool

  DecodedText* = object
    ## File bytes read the way a buffer takes them, carrying the shape so bytes
    ## that reach a buffer without going through a load still have something to
    ## be saved by.
    text*: string ## Decoded UTF-8, normalized to \n, or raw bytes on failure.
    shape*: FileShape
    hasBinaryContent*: bool ## NUL near the start.
    decodeFailed*: bool
      ## Nothing read these bytes (bad UTF-8, or a refused UTF-16/32 decode),
      ## so `text` holds them verbatim.
    decodeError*: string ## Only set when `decodeFailed`.
    attemptedEncoding*: Option[CharacterEncoding]
      ## The encoding the reading was attempted as, `none` where none was.

const
  ExternalModErrorMsg* =
    "File was modified externally. Use :w! to force save, or :e! to reload."

  UnreadFileErrorMsg* =
    "File exists but was never read here. Use :w! to overwrite, or :e! to load it."

  UnverifiedFileErrorMsg* = "File on disk could not be checked. Use :w! to save anyway."

  TargetExistsErrorMsg* = "File exists (add ! to override)."

  HeldByAnotherBufferMsg* = "File is loaded in another buffer"

  TranscodedEncodings = {
    CharacterEncoding.utf16Le, CharacterEncoding.utf16Be, CharacterEncoding.utf32Le,
    CharacterEncoding.utf32Be,
  } ## Encodings `decodeFileContent` transcodes; others must read as UTF-8.

  TranscodeCandidates =
    TranscodedEncodings + {CharacterEncoding.utf16, CharacterEncoding.utf32}
    ## Like `TranscodedEncodings` plus BOM forms that `decodeFileContent` narrows.

  UndoableReloadMaxLines* = 10000
    ## Per-reload line cap (both sides); past this, drop undo history.
    ## Same idea as vim's `undoreload`.

  UndoableReloadBudgetLines* = 100000
    ## Cap on lines all reload entries may hold on the undo stack. Per-history:
    ## an overrun drops and refills the budget. Head-room is both whole buffers;
    ## the actual charge is the entry after the diff.

  UndoableReloadMaxBytes* = 1024 * 1024
    ## Byte counterpart of `UndoableReloadMaxLines`, for files of a few very
    ## long lines.

  UndoableReloadBudgetBytes* = 16 * 1024 * 1024
    ## Byte counterpart of `UndoableReloadBudgetLines`.

proc normalizeLineEndings(content: var string): LineEnding =
  ## Convert every line ending to \n in a single pass and report the style
  ## found. Each \r is classified per-occurrence, so mixed line endings stay
  ## separate line breaks instead of being lost or duplicated.
  var hasCR = false
  var hasCRLF = false
  var writePos = 0
  var readPos = 0
  while readPos < content.len:
    let c = content[readPos]
    if c == '\r':
      if readPos + 1 < content.len and content[readPos + 1] == '\n':
        hasCRLF = true
        content[writePos] = '\n'
        inc writePos
        readPos += 2
      else:
        hasCR = true
        content[writePos] = '\n'
        inc writePos
        inc readPos
    else:
      content[writePos] = c
      inc writePos
      inc readPos
  content.setLen(writePos)

  if hasCRLF:
    CRLF
  elif hasCR:
    CR
  else:
    LF

proc markDecodeFailed(
    result: var DecodedFileContent, error: string, attempted: CharacterEncoding
) =
  ## Record that no decoding read `result.text`, which still holds the bytes as
  ## they came in (BOM included) for a raw buffer to save back.
  result.decodeFailed = true
  result.decodeError = error
  result.attemptedEncoding = some(attempted)
  result.encoding = CharacterEncoding.unknown
  result.hasBom = false

proc fingerprint*(content: string): ContentFingerprint =
  ContentFingerprint(size: content.len, hash: hash(content))

proc decodeFileContent(
    content: sink string, expected = CharacterEncoding.unknown
): DecodedFileContent =
  ## Strip BOM and decode `content` to UTF-8. On failure, return raw bytes
  ## with `decodeFailed` set and the reason in `decodeError`. Failure covers
  ## both bytes a Unicode decode refused and bytes no UTF-8 sequence reads.
  ##
  ## `expected` names the encoding `content` is known to be in, in place of
  ## detection: a short or ASCII-only answer reads as UTF-8 whatever it is.
  result.text = content
  result.encoding =
    if expected != CharacterEncoding.unknown:
      expected
    else:
      detectCharacterEncoding(result.text)
  var bomLen = 0
  case result.encoding
  of CharacterEncoding.utf8:
    if result.text.startsWith("\xEF\xBB\xBF"):
      result.hasBom = true
      bomLen = 3
  of CharacterEncoding.utf16:
    result.hasBom = true
    bomLen = 2
    result.encoding =
      if result.text.startsWith("\xFF\xFE"):
        CharacterEncoding.utf16Le
      else:
        CharacterEncoding.utf16Be
  of CharacterEncoding.utf32:
    result.hasBom = true
    bomLen = 4
    result.encoding =
      if result.text.startsWith("\xFF\xFE"):
        CharacterEncoding.utf32Le
      else:
        CharacterEncoding.utf32Be
  of CharacterEncoding.utf16Le, CharacterEncoding.utf16Be, CharacterEncoding.utf32Le,
      CharacterEncoding.utf32Be:
    # Named by BOM-less detection, or by the caller, whose content may still
    # start with the BOM of that byte order.
    if expected != CharacterEncoding.unknown:
      let bom = bomBytes(result.encoding)
      if result.text.startsWith(bom):
        result.hasBom = true
        bomLen = bom.len
  of CharacterEncoding.unknown:
    # The detection sample read as no Unicode encoding, so the bytes are not
    # text and nothing may rewrite them.
    markDecodeFailed(result, "invalid UTF-8", CharacterEncoding.utf8)
    return

  if result.encoding in TranscodedEncodings:
    result.attemptedEncoding = some(result.encoding)
    var decoded =
      decodeToUtf8(result.text.toOpenArray(bomLen, result.text.high), result.encoding)
    if decoded.isOk:
      result.text = move decoded.get
    else:
      markDecodeFailed(result, decoded.error, result.encoding)
    return

  # UTF-8: detection reads only the first sample, so bytes past the cut still
  # have to be read here. No later pass may find bad bytes, or a transform
  # would rewrite them (U+FFFD) instead of saving the file back unchanged.
  if result.text.invalidUtf8At != -1:
    markDecodeFailed(result, "invalid UTF-8", CharacterEncoding.utf8)
  elif bomLen > 0:
    # In place: a slice would hold the whole file a second time.
    let kept = result.text.len - bomLen
    if kept > 0:
      # A literal is shared and read-only until written through `[]=`.
      prepareMutation(result.text)
      moveMem(result.text[0].addr, result.text[bomLen].addr, kept)
    result.text.setLen(kept)

proc decodeForBuffer*(
    content: sink string, expected = CharacterEncoding.unknown
): DecodedText =
  ## Turn file bytes into buffer content: BOM stripped, UTF-16/32 decoded to
  ## UTF-8, every line ending style normalized, and a trailing newline read as
  ## terminating the last line rather than starting an empty one. `expected`
  ## names the encoding when it was decided from more of the file than
  ## `content`, the start of it.
  ##
  ## The one reader: a load and a whole-file replacement both come through
  ## here, so neither can drift from the other.
  var decoded = decodeFileContent(move content, expected)
  result.text = move decoded.text
  result.shape.encoding = decoded.encoding
  result.shape.hasBom = decoded.hasBom
  result.decodeFailed = decoded.decodeFailed
  result.decodeError = move decoded.decodeError
  result.attemptedEncoding = decoded.attemptedEncoding
  # NUL near start indicates binary (git/grep/vim convention), sampled before
  # normalization so the window covers the bytes as decoded.
  result.hasBinaryContent =
    '\0' in
    result.text.toOpenArray(0, min(result.text.high, EncodingDetectionSampleSize - 1))
  if result.decodeFailed:
    # Raw bytes: keep verbatim. `lineEnding` is unused (shows RAW);
    # `endOfLine` is preserved for round-trip.
    result.shape.lineEnding = LF
    result.shape.endOfLine = result.text.len > 0 and result.text[^1] == '\n'
  else:
    result.shape.endOfLine =
      result.text.len > 0 and (result.text.endsWith("\n") or result.text.endsWith("\r"))
    result.shape.lineEnding = normalizeLineEndings(result.text)

func storedLines(text: string): seq[string] =
  ## Normalized `text` split as a load stores it: a line ending ends the last
  ## line rather than starting another.
  result = text.split('\n')
  if result.len > 1 and result[^1].len == 0:
    result.setLen(result.len - 1)

proc decodeTransformedContent*(
    b: TextBuffer, raw: sink string
): Result[seq[string], string] =
  ## The lines of a command's answer to `getFilterInput`, read back as this
  ## buffer's encoding. The buffer keeps its own line ending, BOM and
  ## `endOfLine`.
  ##
  ## Fails rather than guesses: the answer replaces the user's text, so an
  ## undecodable byte or a NUL leaves the buffer alone.
  if not b.allowsTextTransforms:
    return err(rawBytesRejection("transform"))
  var decoded = decodeFileContent(move raw, b.encoding)
  if decoded.decodeFailed:
    let attempted =
      if decoded.attemptedEncoding.isSome: decoded.attemptedEncoding.get else: b.encoding
    return err(
      "output is not valid " & encodingToString(attempted) & ": " & decoded.decodeError
    )
  var text = move decoded.text
  if not b.hasBinaryContent and '\0' in text:
    return err("output holds binary content")
  discard normalizeLineEndings(text)
  ok(text.storedLines)

proc lines*(decoded: DecodedText): seq[string] =
  ## `decoded.text` split the way buffer storage splits it on load.
  decoded.text.storedLines

proc lineCount*(decoded: DecodedText): int =
  ## How many lines `lines` would return, without building them.
  result = decoded.text.count('\n') + 1
  if decoded.text.len > 0 and decoded.text[^1] == '\n':
    dec result

proc fileShape*(b: TextBuffer): FileShape =
  ## How a save of `b` writes its text.
  FileShape(
    encoding: b.encoding,
    hasBom: b.hasBom,
    lineEnding: b.lineEnding,
    endOfLine: b.endOfLine,
  )

proc adoptFileShape*(b: TextBuffer, shape: FileShape) =
  ## Make `b` save its text back the way `shape` was written.
  b.encoding = shape.encoding
  b.hasBom = shape.hasBom
  b.lineEnding = shape.lineEnding
  b.endOfLine = shape.endOfLine

proc noteDecodedContent(b: TextBuffer, decoded: DecodedText) =
  ## Record what the bytes `b` now holds turned out to be, and queue the notice
  ## if that is not ordinary text. `keepRaw` is set here: undecoded bytes must
  ## never reach a buffer that still allows text transforms.
  b.keepRaw = decoded.decodeFailed
  b.hasBinaryContent = decoded.hasBinaryContent
  b.noteContent()

proc replaceWithDecodedText*(
    b: TextBuffer, decoded: DecodedText, description: string, adoptShape = false
): Result[LineDiff, string] =
  ## Make `b` hold `decoded` as one undo entry named `description`.
  ## Undecodable bytes are refused rather than sanitized into U+FFFD.
  ##
  ## `adoptShape` takes the file's encoding/EOL (reload / initial content).
  ## Leave it off when the buffer already has its own shape. Undo restores
  ## the old lines under the new shape. Content kind is always recorded.
  if decoded.decodeFailed:
    return err(
      "Cannot " & description & ": the replacement text holds bytes no decoding read"
    )
  let replaced = b.replaceAllLines(decoded.lines, description)
  if replaced.isErr:
    return err(replaced.error)
  b.noteDecodedContent(decoded)
  if adoptShape:
    b.adoptFileShape(decoded.shape)
  ok(replaced.get)

proc loadFileWithDecoded*(
  b: TextBuffer,
  path: string,
  raw: ContentFingerprint,
  decoded: var DecodedText,
  fileSize: int64 = -1,
  stamp: Option[FileStamp] = none(FileStamp),
): Result[(), string]

proc loadFileWithContent*(
    b: TextBuffer,
    path: string,
    content: sink string,
    fileSize: int64 = -1,
    stamp: Option[FileStamp] = none(FileStamp),
): Result[(), string] =
  ## Init buffer from pre-read content. `stamp` is identity from before the
  ## read; omitted means stamp against the file as it is now.
  let raw = fingerprint(content)
  var decoded = decodeForBuffer(move content)
  b.loadFileWithDecoded(path, raw, decoded, fileSize, stamp)

proc loadUnnamedText*(b: TextBuffer, content: sink string) =
  ## Fill `b`, still empty and without a file, from bytes no file holds, such as
  ## a pipe's. It reads as modified, and no undo takes the text away.
  let size = content.len.int64
  var decoded = decodeForBuffer(move content)
  b.adoptFileShape(decoded.shape)
  b.noteDecodedContent(decoded)
  b.replaceStorage(newBufferStorage(chooseBackendForFile(size), move decoded.text))
  b.changeSeq.inc
  b.clearUndoRedoState()
  b.remakeAllIndentFolds()
  b.lineMarkers = initCowSeq[Option[LineMarkerKind]](b.len)
  b.modifiedLines = newSeq[LineModificationKind](b.len)
  b.highlightNeedsUpdate = true

  # Last, so a subscriber can clamp against a fully consistent buffer.
  b.emitContentReplaced()

proc captureFileStamp*(path: string): FileStamp =
  ## Current state of `path`. Only a missing-file stat is `fileObservedAbsent`.
  try:
    let info = getFileInfo(path)
    if info.kind in {pcFile, pcLinkToFile}:
      presentStamp(
        info.lastWriteTime, info.size.int64, info.id.device.uint64, info.id.file.uint64
      )
    else:
      FileStamp(observed: fileNeverObserved)
  except OSError as e:
    when defined(posix):
      if e.errorCode.cint in [ENOENT, ENOTDIR]:
        FileStamp(observed: fileObservedAbsent)
      else:
        FileStamp(observed: fileNeverObserved)
    else:
      if fileExists(path):
        FileStamp(observed: fileNeverObserved)
      else:
        FileStamp(observed: fileObservedAbsent)

proc applyFileStamp*(b: TextBuffer, stamp: FileStamp) =
  ## Set `stamp` as the baseline for external-change checks.
  b.fileBaseline = stamp
  b.externalModWarned = false
  b.externalDeleteWarned = false
  b.autoSaveSkipWarned = false
  b.reloadDeferred = false

proc noteFileStamp*(b: TextBuffer, path: string) =
  ## Baseline `b` against the file as it is now. A load stamps before reading.
  b.applyFileStamp(captureFileStamp(path))

proc regularFileSize*(path: string): int64 =
  ## Size of the regular file at `path`, or -1. Anything else, a pipe or a
  ## device, reports no size worth comparing and may block a read. Not
  ## `getFileInfo`: it calls every non-directory a file.
  when defined(posix):
    var st: Stat
    if stat(path.cstring, st) != 0 or not S_ISREG(st.st_mode):
      return -1
    st.st_size.int64
  else:
    try:
      let info = getFileInfo(path)
      if info.kind == pcFile: info.size else: -1
    except OSError:
      -1

proc fileHolds*(path, content: string): bool {.raises: [].} =
  ## Whether the regular file at `path` is exactly `content`. Sizes go first,
  ## so most answers read nothing. Unreadable holds nothing.
  try:
    regularFileSize(path) == content.len and readFile(path) == content
  except CatchableError:
    false

proc filesHoldSame*(a, b: string): bool {.raises: [].} =
  ## Whether the regular files at `a` and `b` hold the same bytes. Sizes go
  ## first, so most answers read nothing. Unreadable holds nothing.
  try:
    let size = regularFileSize(a)
    size >= 0 and size == regularFileSize(b) and readFile(a) == readFile(b)
  except CatchableError:
    false

proc fullNameOf*(path: string): Result[FullName, string] =
  ## `fullName` of `path`, or why there is none.
  let full = fullName(path)
  if path.len == 0:
    err("E32: No file name")
  elif full.isNone:
    err("Can't find the full path of \"" & path & "\": the current directory is gone")
  else:
    ok(full.get)

proc loadFile*(b: TextBuffer, path: string): Result[(), string] =
  var content: string

  # Stamp before reading so a write in between is seen as a later change.
  var stamp = captureFileStamp(path)

  # Check if file exists; if not, start with empty content
  if fileExists(path):
    # File exists, read its content
    try:
      content = readFile(path)
    except IOError as e:
      logError("buffer", "Failed to read file " & path & ": " & e.msg)
      return Result[(), string].err e.msg
    if stamp.observed != fileObservedPresent:
      # Re-stat: appeared after the first lookup, or the lookup failed.
      stamp = captureFileStamp(path)
  else:
    # File doesn't exist, start with empty content
    logDebug("buffer", "File does not exist, creating new: " & path)
    content = ""

  let size = content.len.int64
  return b.loadFileWithContent(path, move content, size, some(stamp))

proc loadFileWithDecoded*(
    b: TextBuffer,
    path: string,
    raw: ContentFingerprint,
    decoded: var DecodedText,
    fileSize: int64 = -1,
    stamp: Option[FileStamp] = none(FileStamp),
): Result[(), string] =
  ## Init buffer from file bytes already run through `decodeForBuffer`, for a
  ## caller that had to read the decoded text to decide whether to load at all.
  ## `raw` is the fingerprint of those bytes, taken before they went into the
  ## decode so the file is not held twice. `decoded.text` is moved into the
  ## buffer. `stamp` is identity from before the read; omitted means stamp
  ## against the file as it is now.
  let effFileSize = if fileSize >= 0: fileSize else: raw.size.int64
  let full = ?fullNameOf(path)

  if decoded.decodeFailed:
    logWarn(
      "buffer",
      "Failed to decode " & path & " as " &
        encodingToString(decoded.attemptedEncoding.get(CharacterEncoding.unknown)) & ": " &
        decoded.decodeError & "; keeping raw bytes",
    )

  if b.fullPath != some(full):
    b.clearNotices()
  b.adoptFileShape(decoded.shape)
  b.noteDecodedContent(decoded)

  let newBackend = chooseBackendForFile(effFileSize)
  b.replaceStorage(newBufferStorage(newBackend, move decoded.text))
  b.remakeAllIndentFolds()

  b.takeName(full, path)

  if stamp.isSome:
    b.applyFileStamp(stamp.get)
  else:
    b.noteFileStamp(path)
  b.lastLoadedContent = some(raw)

  b.changeSeq = 0
  b.noteSavedText()

  b.clearUndoRedoState()
  b.clearDiagnostics()
  b.conflictBlocks.setLen(0)
  b.changeList.setLen(0)
  b.changeListPos = 0
  b.changeListAdds = 0
  b.changeListNewChange = false

  b.foldState.clampFoldsToLineCount(b.len)
  while b.bookmarks.len > 0 and b.bookmarks[^1] >= b.len:
    b.bookmarks.setLen(b.bookmarks.len - 1)

  b.lineMarkers = initCowSeq[Option[LineMarkerKind]](b.len)
  b.modifiedLines = newSeq[LineModificationKind](b.len)

  # Raw buffer: skip highlighting.
  b.language =
    if not b.allowsTextTransforms:
      SourceLanguage.langNone
    else:
      detectLanguage(path)

  # What the first screen shows, in whole unless its lines are very long; the
  # frames do the rest.
  b.startHighlight(1000)
  b.highlightNeedsUpdate = false

  # Last, so a subscriber can clamp against a fully consistent buffer.
  b.emitContentReplaced()
  b.emitFileRead()

  return Result[(), string].ok ()

proc fileContent(buffer: TextBuffer, text: string, endOfLine: bool): string =
  ## `text`, in getTextString's form, as `buffer` writes it to a file whose
  ## last line ends when `endOfLine`. Internal \n line endings are restored to
  ## the original line ending style and internal UTF-8 is encoded back to the
  ## buffer's on-disk encoding.
  result = text
  if not buffer.allowsTextTransforms:
    # Raw buffer: return bytes verbatim.
    # Restore trailing newline from `endOfLine`.
    if endOfLine:
      if not result.endsWith("\n"):
        result.add('\n')
    elif result.endsWith("\n"):
      result.setLen(result.len - 1)
    return result

  # Restore original line ending style (internal representation uses \n only)
  case buffer.lineEnding
  of CRLF:
    result = result.replace("\n", "\r\n")
  of CR:
    result = result.replace('\n', '\r')
  of LF:
    discard

  if endOfLine:
    # Ensure content ends with the appropriate line ending
    let endsWithNewline =
      case buffer.lineEnding
      of LF:
        result.endsWith("\n")
      of CRLF:
        result.endsWith("\r\n")
      of CR:
        result.endsWith("\r")
    if result.len == 0 or not endsWithNewline:
      case buffer.lineEnding
      of LF:
        result.add('\n')
      of CRLF:
        result.add("\r\n")
      of CR:
        result.add('\r')
  else:
    # Remove ONE trailing line ending if present (endOfLine=false)
    if result.len > 0:
      if result.endsWith("\r\n"):
        result.setLen(result.len - 2)
      elif result.endsWith("\n") or result.endsWith("\r"):
        result.setLen(result.len - 1)

  # Restore the on-disk encoding (internal representation is UTF-8).
  if buffer.encoding in TranscodeCandidates:
    result = encodeFromUtf8(result, buffer.encoding)
  if buffer.hasBom:
    result = bomBytes(buffer.encoding) & result

proc getFileContent*(buffer: TextBuffer): string =
  ## Get the buffer content as it would be written to a file, its last line
  ## ended or not as `endOfLine` says.
  buffer.fileContent(buffer.getTextString, buffer.endOfLine)

proc getFileContent*(buffer: TextBuffer, text: string): string =
  ## `text`, in getTextString's form, as saving `buffer` would write it.
  buffer.fileContent(text, buffer.endOfLine)

proc getFilterInput*(buffer: TextBuffer): string =
  ## The buffer as a filter command reads it: as written to its file, but with
  ## the last line always ended, so an unchanged answer reads back through
  ## `decodeTransformedContent` as the same lines. Without its end, a last line
  ## left empty would be lost.
  buffer.fileContent(buffer.getTextString, endOfLine = true)

proc fileHoldsBuffer*(b: TextBuffer): bool =
  ## Whether `b`'s file is exactly what saving `b` would write.
  if b.fullPath.isNone:
    return false
  try:
    fileHolds($b.fullPath.get, b.getFileContent())
  except CatchableError:
    false

proc holdsFile(buf: TextBuffer, path: string, full: Option[FullName]): bool =
  if buf.isNil or buf.fullPath.isNone or path.len == 0:
    return false
  let held = buf.fullPath.get
  full == some(held) or sameFileEntity($held, path)

proc bufferHoldsFile*(buf: TextBuffer, path: string): bool =
  ## Whether `buf` holds the file at `path` (full name or entity).
  ## This is the "same file?" predicate: overwrite, holder lookup, save-as.
  buf.holdsFile(path, fullName(path))

iterator buffersHoldingFile*(buffers: openArray[TextBuffer], path: string): TextBuffer =
  ## Every buffer holding the file at `path`.
  let full = fullName(path)
  for buf in buffers:
    if buf.holdsFile(path, full):
      yield buf

proc indexOfBufferHoldingPath*(
    buffers: openArray[TextBuffer], path: string, excluding: TextBuffer = nil
): int =
  ## Index of the buffer holding the file at `path`, or -1. Skips utility and directory buffers.
  let full = fullName(path)
  for i, buf in buffers:
    if buf.isNil or buf.isUtilityBuffer or buf.fullPath.isNone:
      continue
    if not excluding.isNil and buf.id == excluding.id:
      continue
    if buf.holdsFile(path, full):
      return i
  -1

proc bufferHoldingPath*(
    buffers: openArray[TextBuffer], path: string, excluding: TextBuffer = nil
): Option[TextBuffer] =
  ## The buffer holding the file at `path`, if any.
  let i = indexOfBufferHoldingPath(buffers, path, excluding)
  if i < 0:
    none(TextBuffer)
  else:
    some(buffers[i])

proc editedBufferHoldingPath*(
    buffers: openArray[TextBuffer], path: string, excluding: TextBuffer = nil
): Option[TextBuffer] =
  ## Buffer holding `path` with unsaved edits, if any. Clean duplicates don't block writes.
  let full = fullName(path)
  for buf in buffers:
    if buf.isNil or buf.isUtilityBuffer or buf.fullPath.isNone:
      continue
    if not excluding.isNil and buf.id == excluding.id:
      continue
    if buf.isModified and buf.holdsFile(path, full):
      return some(buf)
  none(TextBuffer)

proc diskChangeSince*(b: TextBuffer): DiskChange =
  ## Compare the file at `b`'s path now against its baseline.
  if b.fullPath.isNone:
    return diskUnknown

  let now = captureFileStamp($b.fullPath.get)
  case b.fileBaseline.observed
  of fileNeverObserved:
    diskUnknown
  of fileObservedAbsent:
    case now.observed
    of fileNeverObserved: diskUnknown
    of fileObservedAbsent: diskUnchanged
    of fileObservedPresent: diskAppeared
  of fileObservedPresent:
    case now.observed
    of fileNeverObserved:
      diskUnknown
    of fileObservedAbsent:
      diskVanished
    of fileObservedPresent:
      # `!=`, not "newer than": mtime can move backwards (restore, checkout, clock step).
      if now == b.fileBaseline: diskUnchanged else: diskChanged

proc isExternallyModified*(b: TextBuffer): bool =
  ## Whether on-disk content differs from what this buffer read. Appeared
  ## counts; vanished does not.
  b.diskChangeSince in {diskChanged, diskAppeared}

proc targetExistsOnDisk*(path: string): bool =
  ## Whether anything is at `path` (lstat-based; also matches FIFOs, dirs, dangling links).
  classifyTarget(path).exists

proc writeGate*(
    buffer: TextBuffer, savePath: string, force = false
): tuple[refusal: WriteRefusal, expectAbsent: bool] =
  ## Whether `buffer` may be written to `savePath`, and whether that rests on
  ## the path being empty. Own path uses the baseline; other paths only if empty.
  if force or buffer.isNil:
    return (writeAllowed, false)

  if buffer.bufferHoldsFile(savePath):
    case buffer.diskChangeSince
    of diskUnchanged:
      # Unchanged covers "still absent" and "still same file"; only absent expects emptiness.
      (writeAllowed, buffer.fileBaseline.observed == fileObservedAbsent)
    of diskVanished:
      # Vanished: `:w` recreates the file, as Vim does.
      (writeAllowed, true)
    of diskChanged:
      (writeRefusedChangedOnDisk, false)
    of diskAppeared:
      (writeRefusedUnreadFile, false)
    of diskUnknown:
      # Uncheckable: allow only when there is nothing to lose.
      if targetExistsOnDisk(savePath):
        (writeRefusedUnverifiedFile, false)
      else:
        (writeAllowed, true)
  elif targetExistsOnDisk(savePath):
    (writeRefusedTargetExists, false)
  else:
    (writeAllowed, true)

proc writeRefusal*(buffer: TextBuffer, savePath: string, force = false): WriteRefusal =
  ## Whether `buffer` may be written to `savePath`, and if not, why.
  buffer.writeGate(savePath, force).refusal

proc message*(refusal: WriteRefusal): string =
  ## User message for a refusal; "" when allowed.
  case refusal
  of writeAllowed: ""
  of writeRefusedChangedOnDisk: ExternalModErrorMsg
  of writeRefusedUnreadFile: UnreadFileErrorMsg
  of writeRefusedUnverifiedFile: UnverifiedFileErrorMsg
  of writeRefusedHeldByAnotherBuffer: HeldByAnotherBufferMsg
  of writeRefusedTargetExists: TargetExistsErrorMsg

proc putBufferOnFile(
    buffer: TextBuffer, path: string, checkExternalMod: bool
): Result[string, string] =
  ## Write the buffer bytes to `path`; file half of a save without bookkeeping.
  case buffer.backendKind
  of GapBuffer, SqrtDecomp, Rope, PieceTable:
    # Use debug to avoid spam from autoSave; decode failure already warned at load.
    if not buffer.allowsTextTransforms:
      logDebug("buffer", "Saving raw bytes verbatim (undecodable encoding): " & path)

    let content = buffer.getFileContent

    # Re-check just before writing; pass the gate's premise, not a default.
    let premise =
      if not checkExternalMod:
        wpForce
      else:
        let gate = buffer.writeGate(path)
        if gate.refusal != writeAllowed:
          return Result[string, string].err gate.refusal.message
        writePremise(gate.expectAbsent, force = false)

    let wr = writeAtomic(path, content, premise)
    if wr.isErr:
      logError("buffer", "Failed to write file " & path & ": " & wr.error)
      return Result[string, string].err wr.error
    logDebug("buffer", "File written successfully: " & path)

    return Result[string, string].ok content

proc writeCopy*(
    buffer: TextBuffer, path: string, checkExternalMod: bool = false
): Result[(), string] =
  ## Write the buffer to `path` as a copy (Vim's `:w {file}`): the buffer keeps
  ## its name, baseline and unsaved state.
  let written = buffer.putBufferOnFile(path, checkExternalMod)
  if written.isErr:
    return Result[(), string].err written.error
  return Result[(), string].ok ()

proc saveFile*(
    buffer: TextBuffer,
    path: string,
    checkExternalMod: bool = false,
    joinSince: Option[UndoJoinPoint] = none(UndoJoinPoint),
): Result[(), string] =
  ## Write the buffer to `path` and make that its file. With `joinSince` a
  ## write that succeeds folds the undo entries since into one.
  let full = ?fullNameOf(path)
  let written = buffer.putBufferOnFile(path, checkExternalMod)
  if written.isErr:
    return Result[(), string].err written.error

  # Before `markSaved`: joining reads the modified line marks the edits left.
  if joinSince.isSome:
    buffer.joinUndoSince(joinSince.get)
  buffer.markSaved()
  if buffer.fullPath != some(full):
    # The check ran on the former path; the LSP layer drops its own report.
    buffer.clearDiagnostics({dsrcSyntaxCheck})
  buffer.takeName(full, path)

  buffer.noteFileStamp(path)
  # The bytes on disk are exactly the ones just written.
  buffer.lastLoadedContent = some(fingerprint(written.get))
  buffer.emitFileRead()

  return Result[(), string].ok ()

proc reloadFile*(b: TextBuffer): Result[(), string] =
  ## Reload `b` from disk, preserving its file path, for an explicit reload
  ## (`:e!`): the contents are replaced wholesale and undo history is dropped.
  ## A change detected on disk goes through `reloadFileIfContentChanged`, which
  ## lands as an undoable edit when it can.
  if b.fullPath.isNone:
    return err("Buffer has no file path")

  let path = $b.fullPath.get
  b.loadFile(path)

proc undoBytesAtMost(b: TextBuffer, cap: int): int =
  ## Byte size of `b` (each line plus its break), stopping once past `cap`.
  for line in b.lines:
    result += line.len + 1
    if result > cap:
      return

proc reloadFileIfContentChanged*(b: TextBuffer): Result[bool, string] =
  ## Reload `b` from disk if the on-disk bytes differ from last load/save.
  ## Compared against stored bytes, not a re-serialize (normalization would
  ## look like a change). A no-op write (`touch`) is skipped.
  ##
  ## The reload lands as a single undoable edit while it fits the undo limits;
  ## past them the contents are replaced and undo history is dropped, as in
  ## `reloadFile`. So is a file that was not there until now, into a buffer
  ## with no text and no history: nothing is lost, so that is its first read,
  ## not a change to undo.
  if b.fullPath.isNone:
    return err("Buffer has no file path")

  let path = $b.fullPath.get
  if not fileExists(path):
    return err("File does not exist: " & path)

  let firstRead =
    b.fileBaseline.observed == fileObservedAbsent and not b.hasUndoHistory and b.len == 1 and
    b.lineByteLen(0) == 0
  let stamp = captureFileStamp(path)

  var content: string
  try:
    content = readFile(path)
  except IOError as e:
    logError("buffer", "Failed to read file " & path & ": " & e.msg)
    return err(e.msg)

  let onDisk = fingerprint(content)
  if b.lastLoadedContent.isSome and onDisk == b.lastLoadedContent.get:
    # Same bytes: only the stat moved, so re-baseline and leave the buffer be.
    # The file was still read.
    b.applyFileStamp(stamp)
    b.emitFileRead()
    return ok(false)

  # Both ways in decode, so decode once and hand the result to whichever runs.
  let size = content.len.int64
  var decoded = decodeForBuffer(move content)

  # Prefer a minimal edit so undo history and per-line state survive.
  # Fallback is a wholesale load. Binary content rides no undo entry.
  let oldLineCount = b.len
  var landsAsEdit =
    not firstRead and b.allowsTextTransforms and not b.readOnly and
    oldLineCount <= UndoableReloadMaxLines and
    decoded.lineCount <= UndoableReloadMaxLines and
    decoded.text.len <= UndoableReloadMaxBytes and
    b.reloadUndoLines + oldLineCount + decoded.lineCount <= UndoableReloadBudgetLines and
    chooseBackendForFile(size) == b.backendKind and
    decoded.hasBinaryContent == b.hasBinaryContent
  # A replacement refuses bytes no decoding read, so they only enter wholesale.
  if landsAsEdit:
    landsAsEdit = not decoded.decodeFailed
  if landsAsEdit:
    # Walk the buffer only after cheaper checks pass. Head-room is both whole
    # buffers; count a trailing break the new text may omit.
    let oldBytes = b.undoBytesAtMost(UndoableReloadMaxBytes)
    landsAsEdit =
      oldBytes <= UndoableReloadMaxBytes and
      b.reloadUndoBytes + oldBytes + decoded.text.len + 1 <= UndoableReloadBudgetBytes
  if landsAsEdit:
    # Transaction rollback failure falls back to a wholesale load; a Defect
    # still propagates (the process is already unsound).
    let newestEntryBefore = b.currentChangeId
    var replaced: Result[LineDiff, string]
    try:
      # A reload is not a user change: it adds no changelist position.
      b.withKeptChangeList:
        replaced = b.replaceWithDecodedText(decoded, "reload", adoptShape = true)
    except CatchableError as e:
      replaced = Result[LineDiff, string].err(e.msg)
    if replaced.isOk:
      # Charge only if this reload pushed an entry. An empty/swallowed diff
      # has nothing to bill; charging the previous entry would overwrite its
      # still-owed charge.
      if replaced.get.hunks.len > 0 and b.currentChangeId != newestEntryBefore:
        var
          chargedLines = 0
          chargedBytes = 0
        for hunk in replaced.get.hunks:
          chargedLines += hunk.delete + hunk.insert.len
          chargedBytes += hunk.deleteBytes
          for line in hunk.insert:
            chargedBytes += line.len + 1
        b.chargeReloadUndoBudget(chargedLines, chargedBytes)
        var shifts = newSeqOfCap[LineShift](replaced.get.hunks.len)
        for hunk in replaced.get.hunks:
          shifts.add LineShift(
            start: hunk.start, delete: hunk.delete, insert: hunk.insert.len
          )
        let before = b.changeList
        b.changeList = b.shiftedPositions(before, shifts)
        b.markLastEntryReloadChangeList(
          ReloadChangeList(
            shifts: shifts, before: before, after: b.changeList, adds: b.changeListAdds
          )
        )
        b.markLastEntryReload()
      b.conflictBlocks.setLen(0)
      b.applyFileStamp(stamp)
      b.lastLoadedContent = some(onDisk)
      b.markSaved()
      b.emitFileRead()
      if replaced.get.hunks.len > 0:
        # Positions held outside the buffer (selection, jumplist) need this.
        b.emitContentReplaced()
      return ok(true)
    # Edit path failed; fall back to a wholesale load.
    logWarn(
      "buffer",
      "Could not reload " & path & " as an edit: " & replaced.error &
        "; replacing the contents wholesale",
    )

  let loaded = b.loadFileWithDecoded(path, onDisk, decoded, size, some(stamp))
  if loaded.isErr:
    return err(loaded.error)
  ok(true)
