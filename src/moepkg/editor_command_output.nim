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

## The window a background command writes its output into.

import std/[options, strutils]

import pkg/results

import
  types/editor_types,
  editor_buffers,
  editor_hooks,
  editor_mode,
  editor_notify,
  editor_window,
  buffer,
  highlight_config,
  modes,
  window_manager

proc focusOutputWindow(editor: Editor, target: EditorWindow) =
  ## Move the focus to the reused output window, in Normal.
  for i, window in editor.windowManager.windows:
    if window == target:
      editor.windowManager.activateWindow(i)
      # Sync first: `state.activeWindow` is cached, so `previousMode` would
      # otherwise land on the window just left.
      editor.syncActiveWindow()
      editor.setMode(EditorMode.Normal)
      editor.state.previousMode = EditorMode.Normal
      editor.setActiveWindowScreenCursor(editor.activeWindow)
      break

proc tabSlots(editor: Editor, id: BufferId): seq[(EditorWindow, int)] =
  ## The windows that list `id` among their tabs, and where.
  for window in editor.windowManager.windows:
    let i = window.bufferIds.find(id)
    if i >= 0:
      result.add (window, i)

proc refillTabSlots(slots: seq[(EditorWindow, int)], id: BufferId) =
  for (window, i) in slots:
    if id notin window.bufferIds:
      window.bufferIds.insert(id, min(i, window.bufferIds.len))

proc showCommandOutput*(
    editor: Editor, output: seq[string], keepFocus: bool
): bool {.discardable.} =
  ## Show the output of a background command (build, QuickRun, hook) and report
  ## whether the window could be opened. One window is reused for all of them,
  ## since `buildOnSave` and hooks fire as often as the user writes.
  ##
  ## `keepFocus` keeps the focus and mode on the user's window, for a command
  ## they did not start; an explicit `:QuickRun` or `:build` follows its
  ## output.
  let outputBuffer = newTextBuffer(output.join("\n"))
  outputBuffer.readOnly = true

  var
    replaced = none(BufferId)
    # Removing the stale output drops it from every window's tabs, not only
    # from the windows showing it.
    slots: seq[(EditorWindow, int)]
  let staleIdx = editor.bufferIndexById(editor.state.commandOutputBufferId)
  if staleIdx >= 0:
    let stale = editor.buffers[staleIdx]
    replaced = some(stale.id)
    slots = editor.tabSlots(stale.id)
    # A window a viewer covers is not reused: showing the output would put the
    # viewer's window in Normal. It still moves its tab below.
    var
      outputWindow: EditorWindow = nil
      covered = false
    for window in editor.windowManager.windows:
      if window.tabBufferId != stale.id:
        continue
      if window.viewerEntry.isSome:
        covered = true
      elif outputWindow.isNil:
        outputWindow = window
    discard editor.removeBufferAt(staleIdx)
    if not outputWindow.isNil or covered:
      editor.addBuffer(outputBuffer)
      applyHighlightConfig(outputBuffer, editor.config)
      refillTabSlots(slots, outputBuffer.id)
      # Covered windows only move their tab, so leaving the viewer shows the new
      # output rather than the deleted one.
      editor.redirectWindowsFromBuffer(stale, outputBuffer)
      editor.moveAlternates(stale.id, outputBuffer)
      editor.state.commandOutputBufferId = outputBuffer.id
    else:
      # The window is gone but its buffer is still listed; drop it, or every
      # close-split-then-run cycle strands another one.
      editor.state.commandOutputBufferId = BufferId(0)
    if not outputWindow.isNil:
      editor.syncActiveWindow()
      if not keepFocus:
        editor.focusOutputWindow(outputWindow)
      editor.enforceModePolicy()
      return true

  # Not a focus round trip: leaving the user's window would end their Visual.
  let splitResult = editor.hsplitWithBuffer(outputBuffer, focus = not keepFocus)
  if splitResult.isErr:
    editor.notify("Failed to open output window: " & splitResult.error, nlError)
    return false
  if replaced.isSome:
    refillTabSlots(slots, outputBuffer.id)
    editor.moveAlternates(replaced.get, outputBuffer)
  editor.state.commandOutputBufferId = outputBuffer.id
  editor.enforceModePolicy()
  true

hookOutputPresenter = proc(e: Editor, output: seq[string]) =
  # A hook fires on its own, so the user's focus and mode stay.
  e.showCommandOutput(output, keepFocus = true)
