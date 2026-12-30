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

import std/[options, unittest, strutils, unicode]

import pkg/celina

import ../src/moepkg/[types, editor, config, popup_limits, popup_render, config_mode]
import ../src/moepkg/[completion, hover_popup, signature_help, notification_popup]
import ../src/moepkg/[editor_codelens, editor_notify]
import ../src/moepkg/picker/[layout, render]
from ../src/moepkg/lsp/protocol/types as lspTypes import
  SignatureHelp, SignatureInformation, ParameterInformation
from ../src/moepkg/render_utils import bottomAreaHeight
import ../src/moepkg/editor_frame {.all.}

proc frame(e: Editor, width = 80, height = 40): Buffer =
  result = newBuffer(width, height)
  discard e.updateForFrame(result)
  e.draw(result)

proc box(buffer: Buffer): PopupRect =
  ## The first bordered box, by its top left corner.
  for y in 0 ..< buffer.area.height:
    for x in 0 ..< buffer.area.width:
      if buffer[x, y].symbol == "┌":
        result = PopupRect(x: x, y: y, width: 1, height: 1)
        while x + result.width < buffer.area.width and
            buffer[x + result.width, y].symbol == "─":
          inc result.width
        inc result.width
        while y + result.height < buffer.area.height and
            buffer[x, y + result.height].symbol in ["│", "◀"]:
          inc result.height
        inc result.height
        return

proc size(rect: PopupRect): (int, int) =
  (rect.width, rect.height)

proc hovering(config: EditorConfig, lines = 30): Editor =
  result = newEditor(config)
  var text: seq[string]
  for i in 0 ..< lines:
    text.add "line " & $i & " " & 'x'.repeat(60)
  result.state.lspCache.hoverPopup.show(text.join("\n"), 0, 0)

proc picking(config: EditorConfig, count = 20): Editor =
  result = newEditor(config)
  var items: seq[CodeLensItem]
  for i in 0 ..< count:
    items.add CodeLensItem(line: 0, title: "Item " & $i, command: "c")
  result.showCodeLensPicker(items)

suite "Popup limits":
  test "a popup's own size wins over the shared one, each on its own":
    let config = newEditorConfig()
    config.popupWindow =
      PopupWindowConfig(maxHeight: cellSize(5), maxWidth: percentSize(50))
    config.lsp.hover.windowMaxHeight = cellSize(8)
    check config.hoverLimits.maxHeight == cellSize(8)
    check config.hoverLimits.maxWidth == percentSize(50)
    check config.codeLensLimits.maxHeight == cellSize(5)
    check config.completionLimits == config.codeLensLimits
    check config.docPanelLimits == config.codeLensLimits
    check config.signatureHelpLimits.maxWidth == percentSize(50)

  test "hover":
    let config = newEditorConfig()
    config.popupWindow.maxHeight = cellSize(5)
    config.popupWindow.maxWidth = cellSize(30)
    let e = hovering(config)
    check e.frame.box.size == (32, 7)
    # A share of the screen, and never past the room below the cursor line.
    config.lsp.hover.windowMaxHeight = percentSize(25)
    check e.frame.box.size == (32, 12)
    config.lsp.hover.windowMaxHeight = percentSize(100)
    let full = e.frame.box
    check full.y > e.state.screenCursor.y
    check full.y + full.height <= 40 - e.state.bottomAreaHeight(80)

  test "a hover that grows keeps no blank rows":
    let config = newEditorConfig()
    config.lsp.hover.windowMaxHeight = cellSize(5)
    let
      e = hovering(config)
      mgr = e.state.lspCache.hoverPopup
    discard e.frame
    for _ in 0 ..< 30:
      mgr.scrollDown()
    check mgr.display.scrollOffset == 25
    config.lsp.hover.windowMaxHeight = cellSize(12)
    discard e.frame
    check mgr.display.scrollOffset == 18

  test "an auto hover wraps its text, again when the width changes":
    let config = newEditorConfig()
    config.lsp.hover.windowMaxWidth = cellSize(20)
    let
      e = newEditor(config)
      mgr = e.state.lspCache.hoverPopup
      text = 'a'.repeat(20) & 'b'.repeat(20) & "end"
    mgr.show(text & "\nnext", 0, 0)
    mgr.isAutoHover = true
    check e.frame.box.size == (22, 6)
    check mgr.display.lines == @['a'.repeat(20), 'b'.repeat(20), "end", "next"]
    check not mgr.canScrollRight
    config.lsp.hover.windowMaxWidth = cellSize(60)
    check e.frame.box.size == (47, 4)
    check mgr.display.lines == @[text, "next"]

  test "a hover asked for keeps its lines whole":
    let config = newEditorConfig()
    config.lsp.hover.windowMaxWidth = cellSize(20)
    let e = hovering(config, lines = 2)
    check e.frame.box.size == (22, 4)
    check e.state.lspCache.hoverPopup.canScrollRight

  test "a hover scrolls wide characters by columns":
    let config = newEditorConfig()
    config.lsp.hover.windowMaxWidth = cellSize(20)
    let
      e = newEditor(config)
      mgr = e.state.lspCache.hoverPopup
    mgr.show("あ".repeat(29) & "終", 0, 0)

    proc row(): string =
      let
        buffer = e.frame
        box = buffer.box
      for x in box.x + 1 ..< box.x + box.width - 1:
        result.add buffer[x, box.y + 1].symbol

    discard e.frame
    for _ in 0 ..< 20:
      mgr.scrollRight()
    check mgr.display.horizontalOffset == 40
    check row().strip == "あ".repeat(9) & "終"
    # Half a character in, its second column is blank.
    mgr.scrollLeft(1)
    check row().startsWith(" あ")

  test "a scrolled hover keeps the marks of skipped characters off its border":
    let config = newEditorConfig()
    config.lsp.hover.windowMaxWidth = cellSize(20)
    let
      e = newEditor(config)
      mgr = e.state.lspCache.hoverPopup
    mgr.show("abce\u0301fgh" & 'x'.repeat(40), 0, 0)
    discard e.frame
    mgr.scrollRight(4)
    let
      buffer = e.frame
      box = buffer.box
    check mgr.display.horizontalOffset == 4
    check buffer[box.x, box.y + 1].symbol in ["│", "◀"]
    check buffer[box.x + 1, box.y + 1].symbol == "f"

  test "signature help":
    proc width(limits: PopupLimits, screen = 100): int =
      calculateSignatureHelpPosition(0, 10, screen, 40, 50, 2, limits).width

    check width(PopupLimits()) == 54
    check width(PopupLimits(own: PopupSizes(maxWidth: cellSize(30)))) == 32
    check width(PopupLimits(own: PopupSizes(minWidth: percentSize(70)))) == 72
    check width(PopupLimits(), screen = 40) == 40

  test "a narrow signature help keeps the active parameter in sight":
    proc row(signature: string, param: string, width: int): string =
      let start = signature[0 ..< signature.find(param)].runeLen
      var buffer = newBuffer(100, 5)
      buffer.renderSignatureHelpPopup(
        SignatureHelpDisplay(
          signature: signature,
          activeParamStart: start,
          activeParamEnd: start + param.runeLen,
        ),
        SignatureHelpPopupPosition(x: 0, y: 0, width: width + 2, height: 3),
      )
      check buffer[width + 1, 1].symbol == "│"
      for x in 1 .. width:
        result.add buffer[x, 1].symbol

    const Text = "f(first: int, second: int, third: int)"
    check row(Text, "first: int", 40).strip == Text
    check row(Text, "first: int", 20) == "f(first: int, secon…"
    check row(Text, "second: int", 20) == "…: int, second: int…"
    check row(Text, "third: int", 20) == "…d: int, third: int)"
    # No room for all of it: from its start.
    check row(Text, "second: int", 8) == "…second…"
    check "引数二" in row("f(引数一, 引数二, 引数三)", "引数二", 12)

  test "signature help from the server fits and follows wide characters":
    const Label = "f(引数一, 引数二, 引数三)"
    let config = newEditorConfig()
    config.lsp.signatureHelp.windowMinWidth = cellSize(1)
    let
      e = newEditor(config)
      mgr = e.handlerManager.insertHandler.signatureHelpManager
    e.state.mode = EditorMode.Insert
    mgr.show(
      SignatureHelp(
        signatures: @[
          SignatureInformation(
            label: Label,
            parameters: some(
              @[
                ParameterInformation(label: "引数一"),
                ParameterInformation(label: "引数二"),
                ParameterInformation(label: "引数三"),
              ]
            ),
          )
        ],
        activeParameter: some(1),
      ),
      0,
      0,
    )
    # 25 columns, the padding and the border.
    check e.frame.box.width == 29

    config.lsp.signatureHelp.windowMaxWidth = cellSize(12)
    let
      buffer = e.frame
      box = buffer.box
    check box.width == 14
    var row = ""
    for x in box.x + 1 ..< box.x + box.width - 1:
      row.add buffer[x, box.y + 1].symbol
    check "引数二" in row

  test "the Code Lens list shows fewer items and follows the selection":
    let config = newEditorConfig()
    config.popupWindow.maxHeight = cellSize(4)
    config.lsp.codeLens.windowMinWidth = cellSize(40)
    let e = picking(config)
    check e.frame.box.size == (42, 6)
    for _ in 0 ..< 6:
      e.codeLensPickerSelectNext()
    discard e.frame
    let picker = e.state.lspCache.codeLensPicker
    check (picker.maxVisibleItems, picker.scrollOffset) == (4, 3)

  test "a Code Lens list of one column keeps to its box":
    let config = newEditorConfig()
    config.lsp.codeLens.windowMaxWidth = cellSize(1)
    let
      buffer = picking(config, 3).frame
      box = buffer.box
    check box.width == 3
    for y in box.y ..< box.y + box.height:
      check buffer[box.x + box.width, y].symbol == " "

  test "documentation panel":
    var panel = DocPanel(visible: true)
    for i in 0 ..< 30:
      panel.lines.add 'd'.repeat(70)
    let menu = PopupPosition(x: 0, y: 1, width: 20, height: 12)
    panel.fitDocPanel(
      menu,
      initScreen(120, 40, 2),
      cursorY = 0,
      limits =
        PopupLimits(own: PopupSizes(maxHeight: cellSize(15), maxWidth: cellSize(80))),
    )
    check (panel.position.width, panel.position.height) == (74, 17)
    panel.fitDocPanel(
      menu,
      initScreen(120, 40, 2),
      cursorY = 0,
      limits =
        PopupLimits(own: PopupSizes(maxHeight: cellSize(3), maxWidth: cellSize(10))),
    )
    check (panel.position.width, panel.position.height) == (12, 5)

  test "notifications wrap to the width, and again when it changes":
    let config = newEditorConfig()
    config.notification.popupNotifications = true
    config.notification.popupBorder = true
    let e = newEditor(config)
    let mgr = e.state.notificationPopup
    e.notifyPopup('m'.repeat(100))
    discard e.frame
    check mgr.maxWidth == 60
    check mgr.queue[0].lines.len == 2

    config.notification.popupMaxWidth = percentSize(25)
    config.notification.popupMaxHeight = cellSize(3)
    discard e.frame
    check mgr.maxWidth == 20
    check mgr.queue[0].lines.len == 6
    check mgr.calculateNotificationPositions(80, 40, 2)[0].height == 5

    config.notification.popupMaxWidth = percentSize(1)
    discard e.frame
    check mgr.maxWidth == 10

    config.notification.popupMaxWidth = cellSize(75)
    config.notification.popupMinWidth = cellSize(70)
    mgr.queue.setLen(0)
    e.notifyPopup("Saved")
    discard e.frame
    check mgr.calculateNotificationPositions(80, 40, 2)[0].width == 70
    # The maximum wins over the minimum.
    config.notification.popupMaxWidth = cellSize(42)
    discard e.frame
    check mgr.calculateNotificationPositions(80, 40, 2)[0].width == 42

  test "notifications leave the shared sizes alone":
    let config = newEditorConfig()
    config.notification.popupNotifications = true
    config.popupWindow = PopupWindowConfig(
      maxHeight: cellSize(1), minWidth: cellSize(30), maxWidth: cellSize(30)
    )
    let e = newEditor(config)
    let mgr = e.state.notificationPopup
    e.notifyPopup("Saved\nsecond line")
    discard e.frame
    check mgr.maxWidth == 60
    let rect = mgr.calculateNotificationPositions(80, 40, 2)[0]
    check (rect.width, rect.height) == (13, 2)

  test "a reload sizes the notifications by the new config":
    let e = newEditor(newEditorConfig())
    let config = newEditorConfig()
    config.notification.popupMaxWidth = cellSize(42)
    e.applyConfigSettings(config)
    check e.state.notificationPopup.maxWidth == 42

  test "a popup's own minimum raises the shared maximum":
    let config = newEditorConfig()
    config.popupWindow.maxWidth = cellSize(40)
    config.lsp.hover.windowMinWidth = cellSize(60)
    let e = hovering(config)
    check e.frame.box.width == 62
    # Its own maximum still wins.
    config.lsp.hover.windowMaxWidth = cellSize(30)
    check e.frame.box.width == 32

  test "a notification of one row shows the start of its message":
    let config = newEditorConfig()
    config.notification.popupNotifications = true
    config.notification.popupMaxHeight = cellSize(1)
    let e = newEditor(config)
    e.notifyPopup("Failed: " & 'm'.repeat(100))
    let buffer = e.frame
    let rect = e.state.notificationPopup.calculateNotificationPositions(
      80, 40, e.state.bottomAreaHeight(80)
    )[0]
    var row = ""
    for x in rect.x ..< rect.x + rect.width:
      row.add buffer[x, rect.y].symbol
    check rect.height == 1
    check row.strip.startsWith("Failed: mmm")
    check row.strip.endsWith("m... (:messages)")
    check rect.width == 60

  test "a narrow notification of one row keeps to the message":
    let config = newEditorConfig()
    config.notification.popupNotifications = true
    config.notification.popupMaxHeight = cellSize(1)
    config.notification.popupMaxWidth = cellSize(16)
    let e = newEditor(config)
    e.notifyPopup("Failed: " & 'm'.repeat(100))
    let buffer = e.frame
    let rect = e.state.notificationPopup.calculateNotificationPositions(
      80, 40, e.state.bottomAreaHeight(80)
    )[0]
    var row = ""
    for x in rect.x ..< rect.x + rect.width:
      row.add buffer[x, rect.y].symbol
    check row.strip == "Failed: mmmmm…"

  test "a notification of one row names the log after a short first line":
    let config = newEditorConfig()
    config.notification.popupNotifications = true
    config.notification.popupMaxHeight = cellSize(1)
    let e = newEditor(config)
    e.notifyPopup("Saved\nsecond line")
    let buffer = e.frame
    let rect = e.state.notificationPopup.calculateNotificationPositions(
      80, 40, e.state.bottomAreaHeight(80)
    )[0]
    var row = ""
    for x in rect.x ..< rect.x + rect.width:
      row.add buffer[x, rect.y].symbol
    check row == " Saved... (:messages) "

  test "a report takes the configured height past the default":
    let config = newEditorConfig()
    config.notification.popupNotifications = true
    let e = newEditor(config)
    discard e.frame
    var msgs: seq[string]
    for i in 1 .. 15:
      msgs.add "error " & $i
    e.notifyAll(msgs, nlError)
    check e.state.notificationPopup.queue[^1].lines.len == MaxNotifiedLines
    config.notification.popupMaxHeight = cellSize(20)
    discard e.frame
    check e.state.notificationPopup.queue[^1].lines == msgs

  test "a report from before the first frame grows to the real screen":
    let config = newEditorConfig()
    config.notification.popupNotifications = true
    config.notification.popupMaxHeight = percentSize(25)
    let e = newEditor(config)
    var msgs: seq[string]
    for i in 1 .. 12:
      msgs.add "error " & $i
    e.notifyAll(msgs, nlError)
    discard e.frame(height = 60)
    check e.state.notificationPopup.queue[^1].lines == msgs
    discard e.frame(height = 20)
    check e.state.notificationPopup.queue[^1].lines ==
      @["error 1", "error 2", "error 3", "error 4", "... and 8 more (:messages)"]

  test "a report counts what a low popup leaves out":
    let config = newEditorConfig()
    config.notification.popupNotifications = true
    config.notification.popupMaxHeight = cellSize(4)
    let e = newEditor(config)
    discard e.frame
    var msgs: seq[string]
    for i in 1 .. 12:
      msgs.add "error " & $i
    e.notifyAll(msgs, nlError)
    check e.state.notificationPopup.queue[^1].lines ==
      @["error 1", "error 2", "error 3", "... and 9 more (:messages)"]

  test "a report as tall as the screen keeps the count of what it leaves out":
    for border in [false, true]:
      let config = newEditorConfig()
      config.notification.popupNotifications = true
      config.notification.popupBorder = border
      config.notification.popupMaxHeight = percentSize(100)
      let e = newEditor(config)
      var msgs: seq[string]
      for i in 1 .. 40:
        msgs.add "error " & $i
      e.notifyAll(msgs, nlError)
      discard e.frame(height = 24)
      let
        mgr = e.state.notificationPopup
        rect =
          mgr.calculateNotificationPositions(80, 24, e.state.bottomAreaHeight(80))[0]
        lines = mgr.queue[0].lines
      check rect.clampedRow == ""
      check lines[^1] == "... and " & $(41 - lines.len) & " more (:messages)"
      check rect.y == 0

  test "a small minimum lets the documentation into a narrow space":
    var panel = DocPanel(visible: true, lines: @["int"])
    let menu = PopupPosition(x: 0, y: 1, width: 65, height: 12)
    panel.fitDocPanel(
      menu,
      initScreen(80, 40, 2),
      cursorY = 0,
      limits = PopupLimits(own: PopupSizes(minWidth: cellSize(8))),
    )
    check (panel.position.x, panel.position.width) == (65, 10)

  test "a small minimum squeezes no long documentation beside the menu":
    var panel = DocPanel(visible: true, lines: @['d'.repeat(200)])
    panel.fitDocPanel(
      PopupPosition(x: 0, y: 1, width: 70, height: 12),
      initScreen(80, 40, 2),
      cursorY = 0,
      limits = PopupLimits(shared: PopupSizes(minWidth: cellSize(5))),
    )
    check (panel.position.y, panel.position.width) == (13, 62)

  test "documentation narrower than its minimum only without other room":
    let limits = PopupLimits(own: PopupSizes(minWidth: cellSize(60)))
    var panel = DocPanel(visible: true, lines: @["int"])
    panel.fitDocPanel(
      PopupPosition(x: 0, y: 1, width: 55, height: 12),
      initScreen(80, 40, 2),
      cursorY = 0,
      limits = limits,
    )
    check (panel.position.y, panel.position.width) == (13, 62)
    panel.fitDocPanel(
      PopupPosition(x: 0, y: 1, width: 55, height: 12),
      initScreen(80, 15, 2),
      cursorY = 0,
      limits = limits,
    )
    check (panel.position.x, panel.position.width) == (55, 25)

  test "a huge size is as large as the screen":
    let config = newEditorConfig()
    let huge = cellSize(high(int))
    config.popupWindow =
      PopupWindowConfig(maxHeight: huge, minWidth: huge, maxWidth: huge)
    config.notification.popupMaxWidth = huge
    let e = hovering(config)
    discard e.frame
    check e.state.notificationPopup.maxWidth == 80
    let limits =
      PopupLimits(own: PopupSizes(maxHeight: huge, minWidth: huge, maxWidth: huge))
    check pickerLayout(120, 40, 2, boxWidth = huge, boxHeight = huge).frame.width == 120
    var panel = DocPanel(visible: true, lines: @["int"], scrollOffset: 1)
    panel.fitDocPanel(
      PopupPosition(x: 0, y: 1, width: 20, height: 5),
      initScreen(80, 40, 2),
      cursorY = 0,
      limits = limits,
    )

  test "the picker takes its own size":
    let sized =
      pickerLayout(120, 40, 2, boxWidth = percentSize(50), boxHeight = cellSize(20))
    check (sized.frame.width, sized.frame.height) == (62, 22)
    let largest = pickerLayout(
      120, 40, 2, boxWidth = percentSize(100), boxHeight = percentSize(100)
    )
    check (largest.frame.width, largest.frame.height) == (120, 38)
    # Too narrow a box for the preview beside has it under the list.
    check pickerLayout(120, 40, 2, preview = true).previewBeside
    let narrow = pickerLayout(120, 40, 2, preview = true, boxWidth = cellSize(60))
    check not narrow.previewBeside
    check narrow.previewShown
    # As small as it gets.
    let least =
      pickerLayout(120, 40, 2, boxWidth = cellSize(1), boxHeight = cellSize(1))
    check (least.frame.width, least.frame.height) == (24, 6)

  test "the picker leaves the shared sizes alone":
    let config = newEditorConfig()
    config.popupWindow =
      PopupWindowConfig(maxHeight: cellSize(8), maxWidth: cellSize(30))
    let e = newEditor(config)
    check e.state.pickerScreenLayout(120, 40).frame.width == 96
    config.picker.windowWidth = cellSize(60)
    check e.state.pickerScreenLayout(120, 40).frame.width == 62

  test "the values in Config mode scroll within the height":
    let
      config = newEditorConfig()
      e = newEditor(config)
      state = newConfigModeState(config)
    var index = -1
    for i, item in state.items:
      if item.kind == cvkEnum and item.enumOptions.len >= 4:
        index = i
        break
    require index >= 0
    e.activeWindow.modeState = ModeState(kind: mskConfig, config: state)
    e.state.mode = EditorMode.Config
    state.selectedIndex = index
    state.openEnumPopup()
    config.popupWindow.maxHeight = cellSize(2)
    config.popupWindow.minWidth = cellSize(30)
    state.enumPopupIndex = 3
    let
      buffer = e.frame
      box = buffer.box
    check box.size == (32, 4)
    check buffer[box.x + 31, box.y].symbol == "▲"
    var row = ""
    for x in box.x + 1 ..< box.x + 31:
      row.add buffer[x, box.y + 2].symbol
    check row.strip == state.items[index].enumOptions[3]
    # Back up, the list stays until the selection leaves it.
    check state.enumPopupScroll == 2
    state.enumPopupMoveUp()
    discard e.frame
    check (state.enumPopupIndex, state.enumPopupScroll) == (2, 2)
    state.enumPopupMoveUp()
    discard e.frame
    check (state.enumPopupIndex, state.enumPopupScroll) == (1, 1)
