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

## Editor type definitions
## This module contains the core Editor type and related types used across editor modules.

import std/[options, sequtils, tables]

import
  ../[
    types, motion, commands, command_registry, modes, quick_run_utils, job_lanes,
    visual_selection,
  ]
import ../key_bindings except Command
import ../command_handlers/handler_types
from ../completion import followWords, forgetWords
import ../command_handlers/handler_result as handler_result_types
import ../buffer/core as buffer_core
import ../command_line/types as command_line_types
import ../key_router/types as key_router_types
import
  background_process_types, persist_types, virtual_text_types, command_config_types,
  config_types, window_manager_types, lsp_integration_types
import ../path_key
import ../fold_open
from ../color import EditorColorPairIndex

export
  types, motion, commands, command_registry, modes, handler_types,
  background_process_types, persist_types, virtual_text_types, command_line_types,
  command_config_types, key_router_types, config_types, buffer_core,
  window_manager_types, lsp_integration_types

type
  ScreenSize* = object
    width*, height*: int

  HostCommandFilter* = proc(e: Editor, command: ParsedCommand): bool {.closure.}
    ## Return true to let the host handle a parsed `:` command instead of Moe.

  HostResultFilter* =
    proc(e: Editor, r: handler_result_types.HandlerResult): bool {.closure.}
    ## Return true to queue a dispatched result for the host instead of applying
    ## Moe's side effects. Covers commands, mappings, and viewer/window keys.

  Breakcheck* = enum
    ## What a look at the input during a long replay found.
    bcNone
    bcInterrupt ## A Ctrl-C came.
    bcLeave
      ## What the event loop is to answer came: a deadly signal, or the end of
      ## the input, after which no Ctrl-C can. `finish` then drops the input
      ## taken, as after a Ctrl-C.

  BlockingWait* = object
    ## The frontend's part while the editor waits in place for a command, as a
    ## `BufWritePre` hook is waited for: the event loop does not run, so the
    ## screen is drawn and the input read here. Nil members do nothing.
    render*: proc(): bool {.closure, gcsafe, raises: [].}
      ## Draw a frame now; false when it could not.
    interrupted*: proc(): bool {.closure, gcsafe, raises: [].}
      ## Take the input that arrived; true once Ctrl-C was among it, or once
      ## a deadly signal came, which the event loop is to answer.
    breakcheck*: proc(): Breakcheck {.closure, gcsafe, raises: [].}
      ## Called from inside key handling while a replay runs long, as Vim's
      ## ui_breakcheck: take the input that arrived without waiting, keep all
      ## but a Ctrl-C for `finish`, draw nothing and call back into
      ## nothing. Nil when no input can be read meanwhile: replays then stop
      ## at a depth. Unused without `finish`, which gives the input back.
    finish*: proc() {.closure, gcsafe, raises: [].}
      ## The wait or the replay is over: give back the input taken by
      ## `interrupted` and `breakcheck`, for the editor to read next, or drop it
      ## after a Ctrl-C or what the event loop is to answer, as Vim flushes its
      ## typeahead. The end of the input is still given back, for the event loop
      ## to see. A wait in the middle of a replay calls it too: what it gives
      ## back is taken again by the next `breakcheck`.

  BufferUse* = object
    ## When a window last started showing each buffer this session, as Vim's
    ## b_last_used. A deleted buffer leaves its stamp under its file.
    clock*: int
    shown*: Table[BufferId, int] ## Per buffer still in `buffers`.
    closed*: Table[FullName, int] ## Per full name of a deleted buffer.

  Editor* = ref object
    state*: EditorState
    screenSize*: ScreenSize
    motionController*: MotionController
    commandRegistry*: CommandRegistry
    keyBindingRegistry*: KeyBindingRegistry
    keyRouter*: KeyRouter
      ## Single entry point for key-dispatch decisions. Borrows the
      ## accumulator state from `keyBindingRegistry`; a future phase may
      ## move that physical storage into the router itself.
    commandLineParser*: CommandLineParser
    commandConfig*: CommandConfig
    handlerManager*: HandlerManager
    tabPages*: seq[EditorWindowManager]
      ## Vim's tab pages, left to right: each its own windows, current window
      ## and Ctrl-w p target. Never empty.
    currentTabPage*: EditorWindowManager
      ## The tab page on the screen, one of `tabPages`, as Vim's curtab.
    lastTabPage*: EditorWindowManager
      ## The tab page last gone from, the target of `g<Tab>`; nil when there is
      ## none or it closed.
    buffers*: seq[TextBuffer]
    bufferIdIndex*: Table[BufferId, TextBuffer]
      ## O(1) lookup table from BufferId to TextBuffer, kept in sync with
      ## `buffers` via `addBuffer` / `deleteBufferAt`. Treat as derived state —
      ## never mutate directly.
    config*: EditorConfig
    lsp*: LspIntegration
    persistedCursorPositions*: PersistedRecords[CursorPositionEntry]
    persistedBookmarks*: PersistedRecords[seq[int]]
    bufferUse*: BufferUse ## The per-file records are saved in this order.
    recovery*: Option[RecoveryIndex]
      ## What a crash preserved, as this editor last read it. Only `main` sets
      ## it, so an editor a test builds never reads the user's cache.
    runningBackgroundProcesses*: seq[RunningCommand]
      ## External commands started outside `jobLanes` that the editor can
      ## still stop, named and timed for `:jobs`.
    jobLanes*: JobLanes ## Builds and syntax checks, listed and stopped through here.
    runningQuickRunProcesses*: seq[QuickRunProcess]
      ## In-flight QuickRun processes, tracked separately from
      ## `runningBackgroundProcesses` because they own temporary files (temp
      ## source + build artifacts) that must be removed on editor exit/crash.
      ## Cleaned up via `cleanupQuickRunProcesses` on shutdown/emergency.
    onBufferFileRead*: proc(e: Editor, buf: TextBuffer) {.closure.}
      ## Run whenever a registered buffer reads or writes its file, and once
      ## as it is registered, since it may have been loaded first.
    onBufferContentReplaced*: proc(e: Editor, buf: TextBuffer) {.closure.}
      ## Run when any registered buffer's contents are replaced wholesale
      ## (reload, `:e!`, a backup restore). Installed on every buffer by
      ## `addBuffer` and set once during editor construction; a nil hook does
      ## nothing, keeping buffers usable outside a full editor.
    xHostPopupMenus: bool
    hostCommandFilter*: HostCommandFilter
      ## An abbreviated name arrives with `action == claUnknown`, so a filter
      ## that goes by action also has to read `abbreviatedAction`.
    hostResultFilter*: HostResultFilter
    blockingWait*: BlockingWait
    inputArrived*: proc(): bool {.closure, gcsafe, raises: [].}
      ## Whether input waits for the frontend to read, asked by work that
      ## goes on into a frame's spare time while none does. Nil: never asked,
      ## and that work keeps to its share of a frame.
    waitingInPlace*: bool
      ## A command is waited for where it runs, as `BufWritePre` is: frames
      ## drawn meanwhile only draw, so no background work lands mid-write.
    outsideEdit: bool
      ## An edit from outside the commands is being applied: the current
      ## window follows its rows too, as Neovim's `by_api`.
    xHostCommandRequests: seq[ParsedCommand]
    xHostResultRequests: seq[handler_result_types.HandlerResult]
    xHostResultRequestCount: int
    commandDepth: int # Commands running, counting those run inside others
    commandRanIn: EditorWindow
      # The window the innermost command, or its rest after one run inside it,
      # began in.
    when not defined(moe.embedded):
      terminalStates*: Table[BufferId, TerminalState]
        ## Live Terminal sessions keyed by their buffer id. The window's
        ## `modeState` is rebuilt from this table on tab switches so a
        ## terminal can be backgrounded by moving to another tab and resumed
        ## later.

  RenderContext* = object
    ## Context for rendering operations to reduce parameter passing
    cursorLine*: int
    lineFromCursor*: int
      ## Lines from the cursor's row to the row being drawn, a closed fold
      ## counting as one, for relative line numbers
    cursorCol*: int
    cursorDisplayCol*: int ## Screen column of cursor (accounting for tabs/wide chars)
    selection*: VisualSelection ## The rendered window's own selection
    blockArea*: BlockArea ## The cells `selection` covers when it is a block
    windowMode*: EditorMode ## Mode of the window being rendered
    listing*: bool ## The window shows a listing, not a buffer's text
    windowRightEdge*: int
      ## Absolute screen X of the right edge of the window's text, left of the
      ## scrollbar
    isActiveWindow*: bool ## Whether the window being rendered is the active one
    virtualTextProviders*: seq[VirtualTextProvider]
      ## Feature-agnostic suppliers of virtual text (inlay hints, etc.)
    search*: SearchSpec
      ## What the hlsearch highlight draws in the window; no pattern for none
    searchLines*: Option[Slice[int]]
      ## The lines of the window's buffer the hlsearch highlight draws on;
      ## none for all
    searchColor*: EditorColorPairIndex = EditorColorPairIndex.searchResult
      ## What the search's matches are drawn in
    searchOnTop*: bool ## Its matches are drawn over color codes and trailing spaces too
    hasNoCursor*: bool
      ## Shows no cursor, so nothing found from the editor's is highlighted: the
      ## word under it, a language server's uses of it

  IndentInfo* = object
    ## Cached indentation analysis for a line to avoid O(n²) performance
    leadingWhitespaceEnd*: int
    width*: int
      ## Cells the leading whitespace takes, 0 on a line of nothing else, which
      ## has no indent to guide

# Basic accessor procedures
proc windowManager*(e: Editor): EditorWindowManager =
  ## The current tab page.
  e.currentTabPage

proc tabPageIndex*(e: Editor): int =
  ## Where the current tab page stands among `tabPages`, from 0.
  e.tabPages.find(e.currentTabPage)

iterator allWindows*(e: Editor): EditorWindow =
  ## Every window of every tab page, nearest first as Vim's check_changed_any
  ## goes: the current window, the rest of the current tab page, then the
  ## other tab pages from the left.
  let current = e.currentTabPage
  let first =
    if current.activeWindowIndex in 0 ..< current.windows.len:
      current.activeWindowIndex
    else:
      0
  for k in -1 .. e.tabPages.high:
    let page =
      if k < 0:
        current
      else:
        e.tabPages[k]
    if k < 0 or page != current:
      for j in 0 ..< page.windows.len:
        let i =
          if k >= 0 or j > first:
            j
          elif j == 0:
            first
          else:
            j - 1
        yield page.windows[i]

proc tabPageOf*(e: Editor, window: EditorWindow): EditorWindowManager =
  ## The tab page `window` is in; nil when it is in none.
  for page in e.tabPages:
    if window in page.windows:
      return page

proc activeWindow*(e: Editor): EditorWindow {.inline.} =
  ## Get the currently active window
  e.windowManager.windows[e.windowManager.activeWindowIndex]

proc activeBuffer*(e: Editor): TextBuffer {.inline.} =
  ## The active window's buffer. Window-derived (we always have at least one
  ## window) so there is no separate cached field that could drift out of sync
  ## after a window switch/split.
  e.activeWindow.buffer

proc viewport*(e: Editor): ViewPort {.inline.} =
  ## The active window's viewport. Window-derived, like `activeBuffer`. Because
  ## `ViewPort` is a `ref object`, the returned handle aliases the active
  ## window's viewport, so mutating fields through it (e.g.
  ## `e.viewport.topLine = 0`) updates the window in place — there is no
  ## separate cached field to keep in sync via `syncActiveWindow`.
  e.activeWindow.viewport

proc bufferById*(e: Editor, id: BufferId): Option[TextBuffer] =
  ## Look up a buffer by its BufferId. O(1) via `bufferIdIndex`.
  if e.bufferIdIndex.hasKey(id):
    some(e.bufferIdIndex[id])
  else:
    none(TextBuffer)

proc tabBuffer*(e: Editor, win: EditorWindow): TextBuffer =
  ## The buffer `win` is parked on. Use this, not `win.buffer`, wherever the
  ## tab matters (tab line, `:bd`, `:bnext`, terminal teardown): a mode may
  ## have swapped an unregistered view in. Falls back to the view if the tab
  ## is gone.
  e.bufferById(win.tabBufferId).get(win.buffer)

proc bufferIndexById*(e: Editor, id: BufferId): int =
  ## Get the index of the buffer with the given BufferId in e.buffers.
  ## Returns -1 if not found.
  ## O(1) on miss (early-out via `bufferIdIndex`), O(n) on hit — positions in
  ## `e.buffers` are unstable across deletes so we don't cache them; callers
  ## that only need the buffer ref should use `bufferById` instead.
  if not e.bufferIdIndex.hasKey(id):
    return -1
  for i, buf in e.buffers:
    if buf.id == id:
      return i
  return -1

proc commandWindow(e: Editor): EditorWindow =
  # Asked at every input and edit: an index out of range must not raise.
  if e.windowManager.activeWindowIndex in 0 ..< e.windowManager.windows.len:
    e.activeWindow
  else:
    nil

iterator windowsFollowing(e: Editor, b: TextBuffer): EditorWindow =
  ## The windows whose cursor and top line follow the text of `b`: all on it
  ## but the current one, whose cursor the command places. An edit from
  ## outside the commands moves the current one too.
  let current = e.commandWindow
  for window in e.allWindows:
    if window.buffer == b and (e.outsideEdit or window != current):
      yield window

iterator viewersOver(e: Editor, b: TextBuffer): EditorWindow =
  ## The windows a viewer covers and puts back on `b`. Not a command's to
  ## place, so they follow its text in the current window too.
  for window in e.allWindows:
    if window.viewerEntry.isSome and window.viewerEntry.get.returnTab == b.id:
      yield window

proc moveRowsFollowing(e: Editor, b: TextBuffer, move: RowMove) =
  ## Move what the editor keeps by row in `b` across `move`.
  # Every window's jumps, as Vim's mark_adjust.
  for window in e.allWindows:
    window.jumps.moveAcross(b.id, move)
  e.state.tabLines.moveAcross(b.id, move)
  for window in e.windowsFollowing(b):
    window.moveAcross(move)
  for window in e.viewersOver(b):
    window.viewerEntry.get.moveAcross(move)

proc enterOutsideEdit(e: Editor): bool =
  result = e.outsideEdit
  e.outsideEdit = true

proc leaveOutsideEdit(e: Editor, was: bool) =
  e.outsideEdit = was

template asOutsideEdit*(e: Editor, body: untyped) =
  ## Run `body`, edits from outside the commands, as Neovim applies an API
  ## edit: the current window's cursor and top line follow the rows as well.
  ## Its cursor may be left past a line's end.
  bind enterOutsideEdit, leaveOutsideEdit
  let wasOutside = enterOutsideEdit(e)
  try:
    body
  finally:
    leaveOutsideEdit(e, wasOutside)

proc saveRowsFollowing(e: Editor, b: TextBuffer): BufferRowsRestore =
  ## Save what `moveRowsFollowing` moves for `b`, to put it back as it is now.
  type Spot = tuple[window: EditorWindow, cursor: BufferPosition, top, wrapOffset: int]
  var windows, origins: seq[Spot]
  for window in e.windowsFollowing(b):
    if window.viewport.isNil:
      windows.add (window, window.cursor, -1, 0)
    else:
      windows.add (
        window, window.cursor, window.viewport.topLine, window.viewport.topWrapOffset
      )
  for window in e.viewersOver(b):
    let entry = window.viewerEntry.get
    origins.add (
      window, entry.originCursor, entry.originTopLine, entry.originTopWrapOffset
    )
  var jumps: seq[tuple[window: EditorWindow, jumps: JumpListState]]
  for window in e.allWindows:
    jumps.add (window, window.jumps)
  let
    editor = e
    tabLines = e.state.tabLines
  proc() =
    for saved in jumps:
      saved.window.jumps = saved.jumps
    editor.state.tabLines = tabLines
    for spot in windows:
      spot.window.moveCursorKeepingWanted(spot.cursor)
      if spot.top >= 0 and not spot.window.viewport.isNil:
        spot.window.viewport.topLine = spot.top
        spot.window.viewport.topWrapOffset = spot.wrapOffset
    for spot in origins:
      if spot.window.viewerEntry.isSome:
        spot.window.viewerEntry.get.originCursor = spot.cursor
        spot.window.viewerEntry.get.originTopLine = spot.top
        spot.window.viewerEntry.get.originTopWrapOffset = spot.wrapOffset

proc addBuffer*(e: Editor, buf: TextBuffer) =
  ## Append `buf` to `e.buffers` and register it in `bufferIdIndex`, and
  ## subscribe the editor to the buffer's wholesale content replacements, row
  ## moves and changes. Use this instead of `e.buffers.add` so the lookup table stays
  ## in sync. A buffer with no folds yet takes the configured 'foldenable', and
  ## 'foldmethod' too unless no file holds its text and it cannot be edited, as
  ## a command's output.
  e.buffers.add(buf)
  if buf.foldState.folds.len == 0:
    buf.foldEnable = e.config.standard.foldEnable
    if buf.fullPath.isSome or not buf.readOnly:
      buf.foldMethod = e.config.standard.foldMethod
      e.state.syncIndentFolds(buf)
  e.bufferIdIndex[buf.id] = buf
  let editor = e
  buf.setRowsMovedHook(
    proc(b: TextBuffer, move: RowMove) =
      editor.moveRowsFollowing(b, move),
    proc(b: TextBuffer): BufferRowsRestore =
      editor.saveRowsFollowing(b),
  )
  buf.setChangeMadeHook(
    proc(b: TextBuffer, change: BufferChange) =
      # Nil while the editor is built, before any key can be typed.
      if editor.handlerManager != nil:
        editor.handlerManager.insertHandler.completionManager.followWords(b, change)
  )
  if e.onBufferContentReplaced != nil:
    buf.setContentReplacedHook(
      proc(b: TextBuffer) =
        editor.onBufferContentReplaced(editor, b)
    )
  if e.onBufferFileRead != nil:
    buf.setFileReadHook(
      proc(b: TextBuffer) =
        editor.onBufferFileRead(editor, b)
    )
    if buf.lastLoadedContent.isSome:
      e.onBufferFileRead(e, buf)

proc deleteBufferAtNoLsp*(e: Editor, idx: int) =
  ## Remove the buffer at `idx` from `e.buffers` and drop it from
  ## `bufferIdIndex`. Use `deleteBufferAt` (in editor_buffers) instead, which
  ## also sends LSP didClose. This raw form is exposed only so the LSP-aware
  ## wrapper can call it without duplicating index/table bookkeeping.
  let buf = e.buffers[idx]
  let id = buf.id
  let used = e.bufferUse.shown.getOrDefault(id)
  if used > 0:
    e.bufferUse.shown.del(id)
    if buf.fullPath.isSome:
      let key = buf.fullPath.get
      e.bufferUse.closed[key] = max(e.bufferUse.closed.getOrDefault(key), used)
  e.buffers.delete(idx)
  e.bufferIdIndex.del(id)
  # Unsubscribe: an untracked buffer must not keep reaching back into the
  # editor, which the hook also keeps alive.
  buf.setRowsMovedHook(nil, nil)
  buf.setChangeMadeHook(nil)
  if e.handlerManager != nil:
    e.handlerManager.insertHandler.completionManager.forgetWords(id)
  e.state.tabLines.keepItIf(it.bufferId != id)
  # From every window, as Neovim's mark_forget_file.
  for window in e.allWindows:
    window.jumps.dropJumpsTo(id)
  buf.setContentReplacedHook(nil)
  buf.setFileReadHook(nil)
  forgetSyncReport(id)

proc unregisterBufferNoLsp*(e: Editor, buf: TextBuffer) =
  ## Undo an `addBuffer` for a buffer that never became usable, e.g. one whose
  ## load failed. Does nothing when `buf` is not registered.
  let idx = e.bufferIndexById(buf.id)
  if idx >= 0:
    e.deleteBufferAtNoLsp(idx)

proc currentMode*(e: Editor): EditorMode {.inline.} =
  ## Get the current mode from the active window
  e.activeWindow.mode

proc cursor*(e: Editor): BufferPosition {.inline.} =
  ## Get the cursor position from the active window
  e.activeWindow.cursor

proc `cursor=`*(e: Editor, pos: BufferPosition) {.inline.} =
  ## Set the cursor position in the active window
  e.activeWindow.cursor = pos

proc showModeMessage*(e: Editor, mode: EditorMode) =
  ## Show the mode's name on entering Replace or a Visual mode, and clear it on
  ## leaving them. Any other message stays. Insert sets its own message elsewhere.
  ## `mode` is the mode we want to switch to.
  func formattedMessage(m: EditorMode): string =
    "-- " & m.modeLabel & " --"

  const NamedModes = {
    EditorMode.Replace, EditorMode.Visual, EditorMode.VisualLine, EditorMode.VisualBlock
  }

  if mode in NamedModes:
    e.state.statusMessage = mode.formattedMessage
  else:
    for m in NamedModes:
      if e.state.statusMessage == m.formattedMessage:
        e.state.statusMessage = ""
        break

proc setMode*(e: Editor, mode: EditorMode) {.inline.} =
  ## Set the current mode in the active window
  e.activeWindow.setMode(mode)

proc startCommandPart(e: Editor) =
  e.commandRanIn = e.commandWindow
  for win in e.allWindows:
    win.noteCommandStart()

proc settleCommandPart(e: Editor) =
  ## Only the window the command ran in and the one it ended in are its own:
  ## edits from other windows keep theirs, as in Vim.
  let endedIn = e.commandWindow
  if not e.commandRanIn.isNil:
    e.commandRanIn.settleWantedColumn(ranIn = true)
  if not endedIn.isNil and endedIn != e.commandRanIn:
    endedIn.settleWantedColumn(ranIn = false)
    endedIn.noteEntered()

proc beginCommand(e: Editor) =
  # A command run inside another, such as a macro's key, ends the part of the
  # other before it.
  if e.commandDepth > 0:
    e.settleCommandPart()
  inc e.commandDepth
  e.startCommandPart()

proc endCommand(e: Editor, covers: bool) =
  e.settleCommandPart()
  dec e.commandDepth
  if covers and not e.state.quitDecided and not e.commandWindow.isNil:
    e.state.coverClosedFolds()
  if e.commandDepth > 0:
    e.startCommandPart()

template asCommand*(e: Editor, body: untyped) =
  ## Run `body` as one command for the column vertical moves want: see
  ## `settleWantedColumn`. Commands run inside it judge their own moves, and it
  ## judges only the rest. Each public input entry point runs its input as one.
  ## As each ends, a Visual selection covers a closed fold either end is in,
  ## unless `body` raised. `body` must not await.
  e.beginCommand()
  var covers = true
  try:
    body
  except Exception:
    covers = false
    raise
  finally:
    e.endCommand(covers)

# Editor-based config pull-type accessors. State-based ones live in types.nim.

template flag2(name: untyped, T: typedesc, s1, f: untyped) =
  proc name*(e: Editor): T =
    e.state.name

  proc `name=`*(e: Editor, v: T) =
    e.config.s1.f = v

flag2(showTabLine, bool, tabLine, enable)
flag2(showStatusLine, bool, standard, statusLine)
flag2(multiStatusLine, bool, statusLine, multipleStatusLine)
flag2(showLineNumbers, bool, standard, number)
flag2(relativeLineNumbers, bool, standard, relativeNumber)
flag2(showCursorLine, bool, highlight, currentLine)
flag2(showCursorColumn, bool, highlight, currentColumn)
flag2(showSyntax, bool, standard, syntax)
flag2(showIndentationLines, bool, standard, indentationLines)
flag2(showSidebar, bool, standard, sidebar)
flag2(scrollbar, bool, standard, scrollbar)
flag2(scrollbarWidth, int, standard, scrollbarWidth)
flag2(showModifiedLines, bool, standard, showModifiedLines)
flag2(showGitDiff, bool, git, showChangedLine)
flag2(showSyntaxChecker, bool, syntaxChecker, enable)
flag2(lineWrap, bool, standard, lineWrap)

# tabStop / shiftWidth / softTabStop / expandTab: delegate to EditorState, which
# says what wins over the global config.
proc tabStop*(e: Editor): int =
  e.state.tabStop

proc `tabStop=`*(e: Editor, v: int) =
  e.state.tabStop = v

proc shiftWidth*(e: Editor): int =
  e.state.shiftWidth

proc `shiftWidth=`*(e: Editor, v: int) =
  e.state.shiftWidth = v

proc softTabStop*(e: Editor): int =
  e.state.softTabStop

proc `softTabStop=`*(e: Editor, v: int) =
  e.state.softTabStop = v

proc expandTab*(e: Editor): bool =
  e.state.expandTab

proc `expandTab=`*(e: Editor, v: bool) =
  e.state.expandTab = v

proc hostPopupMenus*(e: Editor): bool =
  e.xHostPopupMenus

proc `hostPopupMenus=`*(e: Editor, enabled: bool) =
  e.xHostPopupMenus = enabled

proc hostTakesCommand*(e: Editor, command: ParsedCommand): bool =
  ## Whether the host's filter elects to handle `command`.
  not e.hostCommandFilter.isNil and e.hostCommandFilter(e, command)

proc interceptHostCommand*(e: Editor, command: ParsedCommand): bool =
  ## Queue a command for the host when its filter elects to handle it.
  if e.hostTakesCommand(command):
    e.xHostCommandRequests.add(command)
    return true

proc takeHostCommandRequest*(e: Editor): Option[ParsedCommand] =
  ## Take the oldest host-handled command, or none when the queue is empty.
  if e.xHostCommandRequests.len > 0:
    result = some(e.xHostCommandRequests[0])
    e.xHostCommandRequests.delete(0)

proc hostTakesResult*(e: Editor, r: handler_result_types.HandlerResult): bool =
  ## Whether the host elects to own the side effects of `r`.
  not e.hostResultFilter.isNil and e.hostResultFilter(e, r)

proc interceptHostResult*(e: Editor, r: handler_result_types.HandlerResult): bool =
  ## Queue a result when the host elects to own its side effects.
  if e.hostTakesResult(r):
    e.xHostResultRequests.add(r)
    inc e.xHostResultRequestCount
    return true

proc hostResultRequestCount*(e: Editor): int =
  ## Total results queued for the host, including requests already consumed.
  e.xHostResultRequestCount

proc takeHostResultRequest*(e: Editor): Option[handler_result_types.HandlerResult] =
  ## Consume the oldest host-handled result, or none when the queue is empty.
  if e.xHostResultRequests.len > 0:
    result = some(e.xHostResultRequests[0])
    e.xHostResultRequests.delete(0)

flag2(autoIndent, bool, standard, autoIndent)
flag2(smartIndent, bool, standard, smartIndent)
flag2(autoCloseParen, bool, standard, autoCloseParen)
flag2(autoDeleteParen, bool, standard, autoDeleteParen)
flag2(bracketSplit, BracketSplitMode, standard, bracketSplit)
