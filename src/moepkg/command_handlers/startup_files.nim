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

## Opens what moe was started on: the files of the command line and the text
## piped into it.

import std/[options, os, sequtils]

import pkg/results

import
  ../[
    buffer, editor, editor_buffers, editor_file, editor_mode, editor_notify,
    message_log, path_key, piped_stdin,
  ]
import editor_ops

proc reportRefusals(e: Editor, refusals: seq[string]) =
  ## One line on the status line; the log has every message.
  if refusals.len == 1:
    e.appendStatus(refusals[0])
  elif refusals.len > 1:
    for refusal in refusals:
      addMessageLog(refusal)
    e.showBelowStatus(
      refusals[0] & " (and " & $(refusals.len - 1) & " more, see :messages)"
    )

proc reportNotices(e: Editor, pipedBuffer: TextBuffer) =
  ## Report the notices of the buffers shown now, below the other startup
  ## messages: the first frame would replace those. A read error is told though
  ## the piped text is hidden, while the command can still be run again.
  var bufs = e.shownWithNotices
  if not pipedBuffer.isNil and pipedBuffer notin bufs and
      pipedBuffer.pendingNotices.anyIt(it.kind == bnReadError):
    bufs.add pipedBuffer
  e.drainNotices(bufs, belowStatus = true)

proc openStartupFiles*(
    e: Editor,
    filePaths: openArray[string],
    pipedText: sink Option[PipedText],
    pipedTextFirst, readonly: bool,
): Result[(), string] =
  ## Show the first file and open the rest, or with `pipedTextFirst` show the
  ## piped text and only list the files. `pipedText` is none when nothing was
  ## piped in, and empty when the command printed nothing. An error means
  ## there is nothing to show: the piped text cannot be read again, so a first
  ## file that fails to load gives way to it.
  var
    piped = pipedText
    showPiped = piped.isSome and (pipedTextFirst or filePaths.len == 0)
  # With some text read, the error is a notice of its buffer instead.
  let readError = if piped.isSome and piped.get.text.len == 0: piped.get.error else: ""
  # Before any file is opened: a crash preserves only what is in a buffer.
  # Nothing piped leaves the empty buffer moe starts with, which is no work to
  # save.
  let pipedBuffer =
    if piped.isSome and piped.get.text.len > 0:
      e.openPipedText(move piped.get, show = showPiped, readonly)
    else:
      nil

  if not showPiped:
    if filePaths.len == 0:
      return ok(())
    if filePaths.len == 1 and dirExists(filePaths[0]):
      e.enterFilerInActiveWindow(absoluteName(filePaths[0]))
    else:
      let loaded = e.loadFile(filePaths[0])
      if loaded.isErr:
        if pipedBuffer.isNil:
          return err(
            if readError.len > 0:
              loaded.error & "\nCannot read stdin: " & readError
            else:
              loaded.error
          )
        let empty = e.activeBuffer
        e.switchToBufferByIndex(e.bufferIndexById(pipedBuffer.id))
        discard e.replaceEmptyTab(empty, pipedBuffer, alternate = BufferId(0))
        e.enforceModePolicy()
        showPiped = true
      else:
        if readonly:
          e.activeBuffer.readOnly = true
          e.enforceModePolicy()
        if filePaths.len > 1:
          e.openAdditionalStartupFiles(filePaths, readonly)
  if showPiped:
    e.reportRefusals(e.listStartupFiles(filePaths, readonly))
    if pipedBuffer.isNil and readonly:
      e.activeBuffer.readOnly = true
      e.enforceModePolicy()
  if filePaths.len > 0:
    # Before the notices, which name their files.
    try:
      e.shortenNames(getCurrentDir(), force = false)
    except OSError:
      discard
  if readError.len > 0:
    e.appendStatus("Cannot read stdin: " & readError)
  e.reportNotices(pipedBuffer)
  ok(())
