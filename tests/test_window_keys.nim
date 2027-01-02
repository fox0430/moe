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

## `C-w s`, `C-w v`, `C-w o` and `C-w q` from Normal, Visual and viewer modes,
## and the other `C-w` keys in Visual.

import std/[unittest, os]

import
  ../src/moepkg/[
    editor, editor_window_state, modes, types, window_manager, editor_window_layout,
    render_utils,
  ]
import ../src/moepkg/command_handlers/[editor_ops, handler_result, result_processor]
import ../src/moepkg/handler
import vim_like_test_helper

proc newEditor(): Editor =
  newVimLikeEditor(@["one", "two", "three"], 0, 0)

proc typeKeys(e: Editor, spec: string): bool =
  ## False when a key ended the editor.
  for key in keysOf(spec):
    if not e.handleKeyCombo(key):
      return false
  true

proc windowCount(e: Editor): int =
  e.windowManager.windows.len

suite "C-w split keys":
  for keys in ["<C-w>s", "<C-w><C-s>", "<C-w>S"]:
    test keys & " splits the window horizontally on the same buffer":
      let e = newEditor()
      let buffer = e.activeBuffer
      check e.typeKeys(keys)
      check e.windowCount == 2
      check e.activeBuffer == buffer
      check e.windowManager.windows[0].viewport.x ==
        e.windowManager.windows[1].viewport.x

  for keys in ["<C-w>v", "<C-w><C-v>"]:
    test keys & " splits the window vertically on the same buffer":
      let e = newEditor()
      let buffer = e.activeBuffer
      check e.typeKeys(keys)
      check e.windowCount == 2
      check e.activeBuffer == buffer
      check e.windowManager.windows[0].viewport.y ==
        e.windowManager.windows[1].viewport.y

suite "C-w o":
  for keys in ["<C-w>o", "<C-w><C-o>"]:
    test keys & " closes every other window":
      let e = newEditor()
      check e.typeKeys("<C-w>s<C-w>v")
      require e.windowCount == 3
      let active = e.activeWindow
      check e.typeKeys(keys)
      check e.windowCount == 1
      check e.activeWindow == active

suite "C-w o in the FileTree sidebar":
  proc sidebarBeside(e: Editor): EditorWindow =
    ## Focus on the sidebar, opened beside the window last focused.
    discard e.processResult(HandlerResult(kind: hrEnterFileTree), e.activeBuffer())
    for i, win in e.windowManager.windows:
      if win.isSidebar:
        e.focusWindow(i)
    require e.activeWindow.isSidebar
    e.activeWindow

  proc resize(e: Editor, width, height: int) =
    e.windowManager.resizeWindows(
      windowArea(width, height, e.showTabLine), e.windowStatus
    )
    e.screenSize.width = width
    e.screenSize.height = height

  for keys in ["<C-w>o", ":only<Enter>"]:
    test keys & " keeps the sidebar full width, also after a resize":
      let e = newEditor()
      check e.typeKeys("<C-w>v")
      let tree = e.sidebarBeside()

      check e.typeKeys(keys)

      check e.windowCount == 1
      check e.activeWindow == tree
      check tree.isSidebar
      check e.state.mode == EditorMode.FileTree
      check tree.viewport.width == e.screenSize.width

      for width in [e.screenSize.width + 20, e.screenSize.width - 10]:
        e.resize(width, e.screenSize.height)
        check tree.viewport.x == 0
        check tree.viewport.width == width

suite "C-w c and :close":
  for keys in ["<C-w>c", ":close<Enter>", ":clo<Enter>", ":close!<Enter>"]:
    test keys & " closes the window, hiding its changes":
      let e = newEditor()
      check e.typeKeys("<C-w>nix<Esc>")
      require e.windowCount == 2
      let changed = e.activeBuffer
      check e.typeKeys(keys)
      check e.windowCount == 1
      check e.activeBuffer != changed
      check changed in e.buffers
      check changed.isModified

    test keys & " is refused on the last window, changed or not":
      let e = newEditor()
      for typed in ["", "ix<Esc>"]:
        check e.typeKeys(typed)
        e.state.statusMessage = ""
        check e.typeKeys(keys)
        check e.windowCount == 1
        check e.state.statusMessage == "E444: Cannot close last window"

  test "a forced close that is not a :quit hides the changes too":
    let e = newEditor()
    check e.typeKeys("<C-w>nix<Esc>")
    require e.windowCount == 2
    let changed = e.activeBuffer
    check e.processResult(HandlerResult(kind: hrCloseWindow, forceClose: true), changed)
    check e.windowCount == 1
    check changed in e.buffers
    check changed.isModified

  test "in Config :close leaves the viewer":
    let e = newEditor()
    discard e.processResult(HandlerResult(kind: hrConfig), e.activeBuffer())
    require e.state.mode == EditorMode.Config
    check e.typeKeys("<C-w>o")
    check e.typeKeys(":close<Enter>")
    check e.state.mode == EditorMode.Normal
    check e.activeWindow.modeState.kind == mskNone

  for (typed, message) in [
    ("close 2", "A window number is not supported"),
    ("close2", "A window number is not supported"),
    ("clo2", "A window number is not supported"),
    ("close a.txt", "E488: Trailing characters: a.txt"),
  ]:
    test ":" & typed & " closes nothing":
      let e = newEditor()
      check e.typeKeys("<C-w>v")
      check e.typeKeys(":" & typed & "<Enter>")
      check e.windowCount == 2
      check e.state.statusMessage == message

suite "C-w q":
  for keys in ["<C-w>q", "<C-w><C-q>"]:
    test keys & " closes the window when others remain":
      let e = newEditor()
      check e.typeKeys("<C-w>v")
      require e.windowCount == 2
      check e.typeKeys(keys)
      check e.windowCount == 1

  test "on the last window it ends the session":
    let e = newEditor()
    check not e.typeKeys("<C-w>q")

  test "it keeps the last window holding unsaved changes, as :q":
    let e = newEditor()
    check e.typeKeys("<C-w>nix<Esc>")
    require e.windowCount == 2
    check e.typeKeys("<C-w>q")
    check e.windowCount == 2
    check e.state.statusMessage == "No write since last change (add ! to override)"

  test "in Config it leaves the viewer, as :q there":
    let e = newEditor()
    discard e.processResult(HandlerResult(kind: hrConfig), e.activeBuffer())
    require e.state.mode == EditorMode.Config
    check e.typeKeys("<C-w>o")
    require e.windowCount == 1
    check e.typeKeys("<C-w>q")
    check e.state.mode == EditorMode.Normal
    check e.activeWindow.modeState.kind == mskNone

  test "in Config <C-w>c leaves the viewer, as :close there":
    let e = newEditor()
    discard e.processResult(HandlerResult(kind: hrConfig), e.activeBuffer())
    require e.state.mode == EditorMode.Config
    check e.typeKeys("<C-w>o")
    require e.windowCount == 1
    check e.typeKeys("<C-w>c")
    check e.state.mode == EditorMode.Normal
    check e.activeWindow.modeState.kind == mskNone

  for keys in ["<C-w>q", "<C-w>c"]:
    test "in Config the host sees " & keys & " as the viewer's quit":
      let e = newEditor()
      discard e.processResult(HandlerResult(kind: hrConfig), e.activeBuffer())
      require e.state.mode == EditorMode.Config
      var seen: seq[HandlerResultKind]
      e.hostResultFilter = proc(host: Editor, r: HandlerResult): bool =
        seen.add r.kind
        r.kind in {hrConfigQuit, hrCloseWindow}
      check e.typeKeys(keys)
      check seen == @[hrConfigQuit]

  test "it closes a window whose changes another window still shows":
    let e = newEditor()
    check e.typeKeys("ix<Esc><C-w>s")
    require e.windowCount == 2
    check e.typeKeys("<C-w>q")
    check e.windowCount == 1

suite "C-w window keys in Visual modes":
  for start in ["v", "V", "<C-v>"]:
    test start & " then <C-w>s ends Visual and splits":
      let e = newEditor()
      check e.typeKeys(start & "j<C-w>s")
      check e.windowCount == 2
      check e.state.mode == EditorMode.Normal

    test start & " then <C-w>o ends Visual and closes the others":
      let e = newEditor()
      check e.typeKeys("<C-w>v")
      require e.windowCount == 2
      check e.typeKeys(start & "<C-w>o")
      check e.windowCount == 1
      check e.state.mode == EditorMode.Normal

  test "v then <C-w>v ends Visual and splits vertically":
    let e = newEditor()
    check e.typeKeys("v<C-w>v")
    check e.windowCount == 2
    check e.state.mode == EditorMode.Normal

  test "v then <C-w>q closes the window":
    let e = newEditor()
    check e.typeKeys("<C-w>s")
    require e.windowCount == 2
    check e.typeKeys("v<C-w>q")
    check e.windowCount == 1
    check e.state.mode == EditorMode.Normal

  test "v then a refused <C-w>q still ends Visual, as Vim":
    let e = newEditor()
    check e.typeKeys("<C-w>nix<Esc>")
    require e.windowCount == 2
    check e.typeKeys("ix<Esc>vj<C-w>q")
    check e.windowCount == 2
    check e.state.statusMessage == "No write since last change (add ! to override)"
    check e.state.mode == EditorMode.Normal

  for keys in ["<C-w>s", "<C-w>v"]:
    test "v$ then " & keys & " puts the new window's cursor on the last char":
      let e = newEditor()
      check e.typeKeys("v$" & keys)
      require e.windowCount == 2
      check e.state.mode == EditorMode.Normal
      check e.activeWindow.cursor.column == 2

  for keys in ["<C-w>l", "<C-w>j", "<C-w>w", "<C-w>p"]:
    test "v then " & keys & " with no window to go to keeps the selection":
      let e = newEditor()
      check e.typeKeys("vj" & keys)
      check e.state.mode == EditorMode.Visual

  test "v then <C-w>w ends Visual in the window left":
    let e = newEditor()
    check e.typeKeys("<C-w>s")
    require e.windowCount == 2
    let first = e.activeWindow
    check e.typeKeys("vj<C-w>w")
    check e.activeWindow != first
    check first.mode == EditorMode.Normal
    check e.state.mode == EditorMode.Normal

  for keys in ["<C-w>s", "<C-w>q"]:
    test "v then " & keys & " taken by the host ends Visual":
      let e = newEditor()
      check e.typeKeys("<C-w>s")
      require e.windowCount == 2
      e.hostResultFilter = proc(host: Editor, r: HandlerResult): bool =
        r.kind in {hrHSplit, hrCloseWindow}
      check e.typeKeys("vj" & keys)
      check e.hostResultRequestCount == 1
      check e.windowCount == 2
      check e.state.mode == EditorMode.Normal

  test "v then <C-w>n ends Visual in both windows":
    let e = newEditor()
    let first = e.activeWindow
    check e.typeKeys("v<C-w>n")
    check e.windowCount == 2
    check e.state.mode == EditorMode.Normal
    check first.mode == EditorMode.Normal

  test "v then <C-w>+ keeps the selection, as before":
    let e = newEditor()
    check e.typeKeys("<C-w>s")
    require e.windowCount == 2
    let height = e.activeWindow.viewport.height
    check e.typeKeys("v<C-w>+")
    check e.activeWindow.viewport.height > height
    check e.state.mode == EditorMode.Visual

suite "C-w window keys in a viewer":
  test "<C-w>o in the filer closes the other windows":
    let e = newEditor()
    check e.typeKeys("<C-w>v")
    require e.windowCount == 2
    e.enterFilerInActiveWindow(getCurrentDir())
    require e.activeWindow.mode == EditorMode.Normal
    check e.typeKeys("<C-w>o")
    check e.windowCount == 1
    check e.activeWindow.mode == EditorMode.Normal

  test "<C-w>q in the filer closes its window":
    let e = newEditor()
    check e.typeKeys("<C-w>v")
    require e.windowCount == 2
    e.enterFilerInActiveWindow(getCurrentDir())
    check e.typeKeys("<C-w>q")
    check e.windowCount == 1
    check e.activeWindow.mode == EditorMode.Normal

  test "<C-w>s in the filer splits the window":
    let e = newEditor()
    e.enterFilerInActiveWindow(getCurrentDir())
    check e.typeKeys("<C-w>s")
    check e.windowCount == 2

suite "C-w keys that pick a window by count":
  for keys in ["2<C-w>q", "2<C-w>o", "2<C-w>c", "2<C-w>w", "2<C-w>x"]:
    test keys & " is refused instead of running on the current window":
      let e = newEditor()
      check e.typeKeys("<C-w>s<C-w>v")
      require e.windowCount == 3
      check e.typeKeys(keys)
      check e.windowCount == 3
      check e.state.statusMessage == "A window number is not supported"

    test "v then " & keys & " is refused":
      let e = newEditor()
      check e.typeKeys("<C-w>s<C-w>v")
      require e.windowCount == 3
      check e.typeKeys("v" & keys)
      check e.windowCount == 3
      check e.state.statusMessage == "A window number is not supported"

suite "C-w split keys with a count":
  for keys in ["5<C-w>s", "5<C-w>v", "5<C-w>n"]:
    test keys & " is refused instead of splitting at the default size":
      let e = newEditor()
      check e.typeKeys(keys)
      check e.windowCount == 1
      check e.state.statusMessage == "A window size count is not supported"

    test "v then " & keys & " is refused and keeps the selection":
      let e = newEditor()
      check e.typeKeys("v" & keys)
      check e.windowCount == 1
      check e.state.statusMessage == "A window size count is not supported"
      check e.state.mode == EditorMode.Visual

suite "C-w move and resize keys with a count":
  for (keys, message) in [
    ("2<C-w>j", "A window move count is not supported"),
    ("2<C-w>l", "A window move count is not supported"),
    ("5<C-w>+", "A window resize count is not supported"),
    ("5<C-w>>", "A window resize count is not supported"),
    ("10<C-w>_", "A window resize count is not supported"),
  ]:
    test keys & " is refused instead of ignoring the count":
      let e = newEditor()
      check e.typeKeys("<C-w>s<C-w>v")
      require e.windowCount == 3
      let active = e.activeWindow
      let height = active.viewport.height
      check e.typeKeys(keys)
      check e.activeWindow == active
      check active.viewport.height == height
      check e.state.statusMessage == message

    test "v then " & keys & " is refused and keeps the selection":
      let e = newEditor()
      check e.typeKeys("<C-w>s<C-w>v")
      check e.typeKeys("v" & keys)
      check e.state.statusMessage == message
      check e.state.mode == EditorMode.Visual
