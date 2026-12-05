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

## `:set clipboard`/`:set noclipboard` reach the registers' writes, not just
## the reads.

import std/[monotimes, options, unittest]

import pkg/celina

import ../src/moepkg/[editor, editor_config_reload, editor_frame, registers, types]
import ../src/moepkg/handler
import ../src/moepkg/command_handlers/result_processor
import clipboard_test_helper
import vim_like_test_helper

proc press(e: Editor, spec: string) =
  let frameBuffer = newBuffer(80, 24)
  for key in keysOf(spec):
    check e.handleKeyCombo(key)
    discard e.updateForFrame(frameBuffer)

proc clipboardEditor(enable: bool): Editor =
  result = newVimLikeEditor(@["first", "second"], 0, 0)
  result.config.clipboard = ClipboardConfig(enable: enable, tool: cbtXclip)
  result.state.registers.followClipboardConfig(result.config.clipboard)

suite "followClipboardConfig":
  test "Turning the clipboard off drops the tool":
    let r = initRegisters()
    r.followClipboardConfig(ClipboardConfig(enable: true, tool: cbtXclip))
    check r.clipboardTool == some(cbtXclip)
    r.followClipboardConfig(ClipboardConfig(enable: false, tool: cbtXclip))
    check r.clipboardTool.isNone

  test "Turning the clipboard on takes the configured tool":
    let r = initRegisters()
    r.followClipboardConfig(ClipboardConfig(enable: true, tool: cbtWlClipboard))
    check r.clipboardTool == some(cbtWlClipboard)

  test "Changing the tool closes the claim window":
    let r = initRegisters()
    r.followClipboardConfig(ClipboardConfig(enable: true, tool: cbtWlClipboard))
    r.restartClipboardClaimWindow()
    r.followClipboardConfig(ClipboardConfig(enable: false, tool: cbtWlClipboard))
    r.followClipboardConfig(ClipboardConfig(enable: true, tool: cbtWlClipboard))
    check r.lastClipboardWriteTime == MonoTime()

suite ":set clipboard":
  test ":set noclipboard stops yy writing the system clipboard":
    let fakeDir = installFakeClipboardTool("outside")
    if fakeDir.len == 0:
      skip()
    else:
      try:
        let e = clipboardEditor(enable = true)
        check e.executeCommandOverlay(":set noclipboard") == roContinue
        e.press("yy")
        check readFile(clipboardFilePath(fakeDir)) == "outside"
        check readFile(primaryFilePath(fakeDir)) == "outside"
        check e.state.registers.getRegisterContent('"') == "first\n"
      finally:
        removeFakeClipboardTool(fakeDir)

  test ":set clipboard lets yy write the system clipboard":
    let fakeDir = installFakeClipboardTool("outside")
    if fakeDir.len == 0:
      skip()
    else:
      try:
        let e = clipboardEditor(enable = false)
        e.press("yy")
        check readFile(clipboardFilePath(fakeDir)) == "outside"
        check readFile(primaryFilePath(fakeDir)) == "outside"
        check e.executeCommandOverlay(":set clipboard") == roContinue
        e.press("jyy")
        check readFile(clipboardFilePath(fakeDir)) == "second\n"
        check readFile(primaryFilePath(fakeDir)) == "second\n"
      finally:
        removeFakeClipboardTool(fakeDir)

  test "Reloading a config with the clipboard off stops yy writing it":
    let fakeDir = installFakeClipboardTool("outside")
    if fakeDir.len == 0:
      skip()
    else:
      try:
        let e = clipboardEditor(enable = true)
        var newConfig = e.config
        newConfig.clipboard.enable = false
        e.applyConfigSettings(newConfig)
        e.press("yy")
        check readFile(clipboardFilePath(fakeDir)) == "outside"
        check readFile(primaryFilePath(fakeDir)) == "outside"
      finally:
        removeFakeClipboardTool(fakeDir)
