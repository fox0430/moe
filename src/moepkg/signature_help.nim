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

## LSP Signature Help display
##
## This module provides signature help functionality for Insert mode.
## It displays function signatures and parameter information
## when typing function calls.

import std/[options, unicode, json]

import celina_backend as celina

import lsp_integration, popup_render, unicode_utils, color
import lsp/protocol/types as lspTypes
import types/popup_size

type
  SignatureHelpState* = enum
    shsIdle ## No signature help active
    shsActive ## Signature help is being displayed

  SignatureHelpDisplay* = object ## Signature help popup state
    signature*: string ## The function signature to display
    activeParamStart*: int ## First character of active parameter (-1 if none)
    activeParamEnd*: int ## Character past the active parameter (-1 if none)
    documentation*: string ## Optional documentation

  SignatureHelpManager* = ref object ## Manages signature help state
    state*: SignatureHelpState
    display*: SignatureHelpDisplay
    triggerLine*: int ## Line where signature help was triggered
    triggerCol*: int ## Column where signature help was triggered
    parenDepth*: int ## Current parenthesis depth

# Trigger characters for signature help
const
  SignatureHelpTriggerChars* = ['(', ',']
  SignatureHelpRetriggerChars* = [',']
  SignatureHelpCloseChars* = [')']
  MinPopupWidth* = 20
  MaxPopupWidth* = 80
  PopupPadding* = 2

proc newSignatureHelpManager*(): SignatureHelpManager =
  ## Create a new signature help manager
  SignatureHelpManager(
    state: shsIdle,
    display: SignatureHelpDisplay(
      signature: "", activeParamStart: -1, activeParamEnd: -1, documentation: ""
    ),
    triggerLine: 0,
    triggerCol: 0,
    parenDepth: 0,
  )

proc isActive*(mgr: SignatureHelpManager): bool =
  ## Check if signature help is active
  mgr.state == shsActive

proc isTriggerChar*(c: char): bool =
  ## Check if character triggers signature help
  c in SignatureHelpTriggerChars

proc isRetriggerChar*(c: char): bool =
  ## Check if character retriggers signature help
  c in SignatureHelpRetriggerChars

proc isCloseChar*(c: char): bool =
  ## Check if character closes signature help
  c in SignatureHelpCloseChars

proc updateFromSignatureHelp*(mgr: SignatureHelpManager, sigHelp: SignatureHelp) =
  ## Update display from LSP SignatureHelp response
  let paramInfo = getParameterInfo(sigHelp)
  mgr.display.signature = paramInfo.label
  mgr.display.activeParamStart = paramInfo.start
  mgr.display.activeParamEnd = paramInfo.stop

  # Extract documentation if available
  if sigHelp.signatures.len > 0:
    let activeIdx = sigHelp.activeSignature.get(0)
    if activeIdx >= 0 and activeIdx < sigHelp.signatures.len:
      let sig = sigHelp.signatures[activeIdx]
      if sig.documentation.isSome:
        let doc = sig.documentation.get
        case doc.kind
        of JString:
          mgr.display.documentation = doc.getStr
        of JObject:
          if doc.hasKey("value"):
            mgr.display.documentation = doc["value"].getStr
        else:
          mgr.display.documentation = ""
      else:
        mgr.display.documentation = ""

proc show*(mgr: SignatureHelpManager, sigHelp: SignatureHelp, line, col: int) =
  ## Show signature help
  if sigHelp.signatures.len == 0:
    mgr.state = shsIdle
    return

  mgr.updateFromSignatureHelp(sigHelp)
  mgr.triggerLine = line
  mgr.triggerCol = col
  mgr.state = shsActive

proc hide*(mgr: SignatureHelpManager) =
  ## Hide signature help
  mgr.state = shsIdle
  mgr.display.signature = ""
  mgr.display.activeParamStart = -1
  mgr.display.activeParamEnd = -1
  mgr.display.documentation = ""
  mgr.parenDepth = 0

proc incrementParenDepth*(mgr: SignatureHelpManager) =
  ## Increment paren depth (called when '(' is typed)
  inc mgr.parenDepth

proc decrementParenDepth*(mgr: SignatureHelpManager) =
  ## Decrement paren depth (called when ')' is typed)
  if mgr.parenDepth > 0:
    dec mgr.parenDepth
  if mgr.parenDepth == 0:
    mgr.hide()

# Popup rendering

type SignatureHelpPopupPosition* = object
  x*, y*: int
  width*, height*: int

# Styles are derived from the current theme on each call so that theme changes
# (and the theme being loaded after this module is initialized) are reflected.
proc signatureHelpNormalStyle*(): Style =
  getThemeStyle(EditorColorPairIndex.popupWindow)

proc signatureHelpHighlightStyle*(): Style =
  ## Active parameter emphasis.
  getThemeStyle(EditorColorPairIndex.popupWindowActiveParameter, {StyleModifier.Bold})

proc signatureHelpBorderStyle*(): Style =
  getThemeStyle(EditorColorPairIndex.popupWindowBorder)

proc calculateSignatureHelpAnchorX*(
    screenCursorX: int,
    triggerLine, triggerCol: int,
    cursorLine, cursorCol: int,
    triggerCellX, cursorCellX: int,
): int =
  ## Popup X anchor. Pins at the trigger column so typing arguments does not
  ## drag the popup with the caret. Falls back to `screenCursorX` when the
  ## caret has left the trigger line or moved before the trigger column.
  if triggerLine != cursorLine or triggerCol < 0 or triggerCol > cursorCol:
    return screenCursorX
  max(0, screenCursorX - (cursorCellX - triggerCellX))

proc calculateSignatureHelpPosition*(
    cursorX, cursorY: int,
    termWidth, termHeight: int,
    signatureLen: int,
    bottomReserve: int = 2,
    limits: PopupLimits = PopupLimits(),
): SignatureHelpPopupPosition =
  ## Signature help appears above the cursor line. `signatureLen` is in columns.
  ## `bottomReserve` = rows at the bottom the popup must not cross.
  let widthLimits = menuWidthLimits(
    limits,
    MenuWidthLimits(min: MinPopupWidth, max: MaxPopupWidth),
    termWidth,
    borderSize = 2,
  )
  let contentWidth =
    clamp(signatureLen + PopupPadding, widthLimits.min, widthLimits.max)
  let popupWidth = contentWidth + 2
  let popupHeight = 3

  let rect = placeAboveCursor(
    cursorX,
    cursorY,
    popupWidth,
    popupHeight,
    initScreen(termWidth, termHeight, bottomReserve),
  )
  SignatureHelpPopupPosition(
    x: rect.x, y: rect.y, width: rect.width, height: rect.height
  )

proc cursorGap*(mgr: SignatureHelpManager, cursorY: int, screen: Screen): CursorGap =
  ## The rows next to the cursor line the popup takes while it shows.
  if not mgr.isActive or mgr.display.signature.len == 0:
    return
  let pos = calculateSignatureHelpPosition(
    0, cursorY, screen.width, screen.height, mgr.display.signature.displayWidth,
    screen.bottomReserve,
  )
  # A short screen can push the popup over the cursor line, onto both sides.
  CursorGap(
    above: max(0, cursorY - pos.y), below: max(0, pos.y + pos.height - cursorY - 1)
  )

proc firstShownChar(display: SignatureHelpDisplay, width: int): int =
  ## The character a popup of `width` columns starts the signature from, so that
  ## it shows the active parameter, from its start when that is all it can.
  ## A cut end takes a column for its ellipsis.
  if display.activeParamStart < 0:
    return 0
  let
    total = display.signature.displayWidth
    paramStart = display.signature.displayWidthUpTo(display.activeParamStart)
    paramEnd = display.signature.displayWidthUpTo(display.activeParamEnd)
    room =
      if paramEnd < total:
        width - 1
      else:
        width
  if total <= width or paramEnd <= room:
    return 0
  display.signature.charStartAtWidth(min(paramStart, paramEnd - room + 1))[0]

proc renderSignatureHelpPopup*(
    termBuffer: var Buffer,
    display: SignatureHelpDisplay,
    pos: SignatureHelpPopupPosition,
    showBorder: bool = true,
) =
  ## Render signature help popup to terminal buffer
  if display.signature.len == 0:
    return

  # Calculate content area (inside border)
  let contentX =
    if showBorder:
      pos.x + 1
    else:
      pos.x
  let contentY =
    if showBorder:
      pos.y + 1
    else:
      pos.y
  let contentWidth =
    if showBorder:
      pos.width - 2
    else:
      pos.width

  # Top border
  if showBorder:
    if pos.y >= 0 and pos.y < termBuffer.area.height:
      if pos.x >= 0 and pos.x < termBuffer.area.width:
        termBuffer[pos.x, pos.y] = cell("┌", signatureHelpBorderStyle())
      for x in pos.x + 1 ..< min(pos.x + pos.width - 1, termBuffer.area.width):
        if x >= 0:
          termBuffer[x, pos.y] = cell("─", signatureHelpBorderStyle())
      if pos.x + pos.width - 1 >= 0 and pos.x + pos.width - 1 < termBuffer.area.width:
        termBuffer[pos.x + pos.width - 1, pos.y] =
          cell("┐", signatureHelpBorderStyle())

  # Side borders and content (content always rendered)
  if contentY >= 0 and contentY < termBuffer.area.height:
    # Left border
    if showBorder and pos.x >= 0 and pos.x < termBuffer.area.width:
      termBuffer[pos.x, contentY] = cell("│", signatureHelpBorderStyle())

    # Content - signature with highlighted active parameter
    let
      firstChar = display.firstShownChar(contentWidth)
      contentEnd = contentX + contentWidth
      ellipsis = "…".runeAt(0)
    var
      x = contentX
      charIdx = 0
      # Columns of the signature not drawn yet
      rest =
        display.signature.displayWidth - display.signature.displayWidthUpTo(firstChar)
    if firstChar > 0 and x < termBuffer.area.width:
      x += setRuneCell(termBuffer, x, contentY, ellipsis, signatureHelpNormalStyle())
    for r in display.signature.runes:
      if charIdx < firstChar:
        inc charIdx
        continue
      if x >= contentEnd or x >= termBuffer.area.width:
        break
      if x + rest > contentEnd and x + runeWidth(r) >= contentEnd:
        x += setRuneCell(termBuffer, x, contentY, ellipsis, signatureHelpNormalStyle())
        break

      # Determine style based on whether this character is in the active parameter
      let style =
        if display.activeParamStart >= 0 and charIdx >= display.activeParamStart and
            charIdx < display.activeParamEnd:
          signatureHelpHighlightStyle()
        else:
          signatureHelpNormalStyle()

      x += setRuneCell(termBuffer, x, contentY, r, style)
      rest -= runeWidth(r)
      inc charIdx

    # Fill remaining space with background
    while x < contentX + contentWidth and x < termBuffer.area.width:
      termBuffer[x, contentY] = cell(" ", signatureHelpNormalStyle())
      inc x

    # Right border
    if showBorder and pos.x + pos.width - 1 >= 0 and
        pos.x + pos.width - 1 < termBuffer.area.width:
      termBuffer[pos.x + pos.width - 1, contentY] =
        cell("│", signatureHelpBorderStyle())

  # Bottom border
  if showBorder:
    let bottomY = contentY + 1
    if bottomY >= 0 and bottomY < termBuffer.area.height:
      if pos.x >= 0 and pos.x < termBuffer.area.width:
        termBuffer[pos.x, bottomY] = cell("└", signatureHelpBorderStyle())
      for x in pos.x + 1 ..< min(pos.x + pos.width - 1, termBuffer.area.width):
        if x >= 0:
          termBuffer[x, bottomY] = cell("─", signatureHelpBorderStyle())
      if pos.x + pos.width - 1 >= 0 and pos.x + pos.width - 1 < termBuffer.area.width:
        termBuffer[pos.x + pos.width - 1, bottomY] =
          cell("┘", signatureHelpBorderStyle())
