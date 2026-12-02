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

## Configuration mode command handler
##
## This module handles commands specific to Configuration mode.
## Allows users to view and edit configuration settings.

import std/options

import ../[types, config_mode, key_bindings]
import handler_types
export handler_types

type
  ConfigModeResultKind* = enum
    cmrHandled # Command was handled successfully
    cmrEnterCommand # Enter command mode
    cmrEnterSearch # Enter search mode (forward)
    cmrEnterSearchBackward # Enter search mode (backward)
    cmrRepeatSearch # Jumped to next/prev match (re-enable highlight)
    cmrSearchNotFound # Repeated a search that found nothing (re-enable highlight)
    cmrClearSearchHighlight # Clear search highlight (double-Escape)
    cmrSaveConfig # Save configuration to file
    cmrUnhandled # Command was not handled
    cmrError # Error occurred

  ConfigModeResult* = object
    case kind*: ConfigModeResultKind
    of cmrError, cmrSearchNotFound:
      errorMessage*: string
    else:
      discard

proc handleEditModeKey(
    configState: ConfigModeState, editorState: EditorState, keyCombo: KeyCombo
): ConfigModeResult =
  ## Handle key press while in edit mode (editing Int or String value)
  if keyCombo.isEscOrCtrlC:
    configState.cancelEdit()
    return ConfigModeResult(kind: cmrHandled)
  if keyCombo.isSpecial:
    case keyCombo.special
    of skEnter:
      # Confirm edit
      discard configState.confirmEdit(editorState)
      return ConfigModeResult(kind: cmrHandled)
    of skBackspace:
      configState.editBackspace()
      return ConfigModeResult(kind: cmrHandled)
    of skDelete:
      configState.editDelete()
      return ConfigModeResult(kind: cmrHandled)
    of skLeft:
      configState.editMoveCursorLeft()
      return ConfigModeResult(kind: cmrHandled)
    of skRight:
      configState.editMoveCursorRight()
      return ConfigModeResult(kind: cmrHandled)
    of skHome:
      configState.editMoveCursorHome()
      return ConfigModeResult(kind: cmrHandled)
    of skEnd:
      configState.editMoveCursorEnd()
      return ConfigModeResult(kind: cmrHandled)
    else:
      return ConfigModeResult(kind: cmrHandled) # Ignore other special keys
  else:
    # Insert character
    if keyCombo.char.len > 0 and keyCombo.modifiers == {}:
      configState.editInsertChar(keyCombo.char)
    return ConfigModeResult(kind: cmrHandled)

proc handleEnumPopupKey(
    configState: ConfigModeState, editorState: EditorState, keyCombo: KeyCombo
): ConfigModeResult =
  ## Handle key press while enum popup is open
  if keyCombo.isEscOrCtrlC:
    configState.closeEnumPopup()
    return ConfigModeResult(kind: cmrHandled)
  if keyCombo.isSpecial:
    case keyCombo.special
    of skEnter:
      configState.enumPopupConfirm(editorState)
      return ConfigModeResult(kind: cmrHandled)
    of skUp:
      configState.enumPopupMoveUp()
      return ConfigModeResult(kind: cmrHandled)
    of skDown:
      configState.enumPopupMoveDown()
      return ConfigModeResult(kind: cmrHandled)
    of skTab:
      configState.enumPopupMoveDown()
      return ConfigModeResult(kind: cmrHandled)
    of skBackTab:
      configState.enumPopupMoveUp()
      return ConfigModeResult(kind: cmrHandled)
    else:
      return ConfigModeResult(kind: cmrHandled)
  else:
    # Modified letters fall through so caller-level bindings (e.g.
    # `C-q = quit-force`) still work.
    if not keyCombo.isPlainKey:
      return ConfigModeResult(kind: cmrUnhandled)

    case keyCombo.char
    of "j":
      configState.enumPopupMoveDown()
      return ConfigModeResult(kind: cmrHandled)
    of "k":
      configState.enumPopupMoveUp()
      return ConfigModeResult(kind: cmrHandled)
    of " ", "l":
      configState.enumPopupConfirm(editorState)
      return ConfigModeResult(kind: cmrHandled)
    of "h":
      configState.closeEnumPopup()
      return ConfigModeResult(kind: cmrHandled)
    else:
      return ConfigModeResult(kind: cmrHandled)

proc handleConfigModeKey*(
    configState: ConfigModeState,
    editorState: EditorState,
    viewportHeight: int,
    keyCombo: KeyCombo,
): ConfigModeResult =
  ## Handle a key press in Configuration mode
  ##
  ## Returns a ConfigModeResult indicating what action should be taken

  # Refresh rows first: a macro may have changed values without an intervening
  # frame. Swallow the key if its edit lost its row (already reported).
  if configState.refreshItems(editorState):
    return ConfigModeResult(kind: cmrHandled)

  # If in edit mode, handle separately
  if configState.isEditing():
    return handleEditModeKey(configState, editorState, keyCombo)

  let keyCombo = keyCombo.withVimCtrlAlias

  # If enum popup is open, handle separately
  if configState.isEnumPopupOpen():
    return handleEnumPopupKey(configState, editorState, keyCombo)

  # Handle 'gg' command (two g presses)
  if configState.waitingForG:
    configState.waitingForG = false
    if keyCombo.isPlainChar("g"):
      configState.moveToFirst()
      return ConfigModeResult(kind: cmrHandled)
    # If not 'g', fall through to normal handling

  # Handle Escape key for double-Escape search highlight clear
  if keyCombo.isSpecial and keyCombo.special == skEscape:
    if configState.lastKeyWasEscape:
      # Second Escape press - clear search highlight.
      # Display is gated by the global hlsearch flags (set by the dispatcher),
      # so searchQuery is kept as the match target (like buffer lastText).
      configState.lastKeyWasEscape = false
      return ConfigModeResult(kind: cmrClearSearchHighlight)
    else:
      # First Escape press - just mark it
      configState.lastKeyWasEscape = true
      return ConfigModeResult(kind: cmrHandled)

  # Any non-Escape key resets the Escape counter
  configState.lastKeyWasEscape = false

  # Check for special keys first
  if keyCombo.isSpecial:
    case keyCombo.special
    of skEnter:
      # Edit the value
      let item = configState.getSelectedItem()
      if item.isSome:
        case item.get.kind
        of cvkSection:
          discard # Section headers are not interactive
        of cvkBool:
          configState.toggleBoolValue(editorState)
        of cvkEnum:
          configState.openEnumPopup()
        of cvkInt, cvkFloat, cvkString, cvkColor:
          # Start edit mode for Int, Float, String and Color
          configState.startEdit()
      return ConfigModeResult(kind: cmrHandled)
    of skUp:
      configState.moveUp()
      return ConfigModeResult(kind: cmrHandled)
    of skDown:
      configState.moveDown()
      return ConfigModeResult(kind: cmrHandled)
    of skLeft:
      # Cycle enum backward or decrement int/float
      let item = configState.getSelectedItem()
      if item.isSome:
        case item.get.kind
        of cvkEnum:
          configState.cycleEnumValue(editorState, false)
        of cvkInt:
          configState.decrementIntValue(editorState)
        of cvkFloat:
          configState.decrementFloatValue(editorState)
        else:
          discard
      return ConfigModeResult(kind: cmrHandled)
    of skRight:
      # Cycle enum forward or increment int/float
      let item = configState.getSelectedItem()
      if item.isSome:
        case item.get.kind
        of cvkEnum:
          configState.cycleEnumValue(editorState, true)
        of cvkInt:
          configState.incrementIntValue(editorState)
        of cvkFloat:
          configState.incrementFloatValue(editorState)
        of cvkBool:
          configState.toggleBoolValue(editorState)
        else:
          discard
      return ConfigModeResult(kind: cmrHandled)
    else:
      discard
  else:
    # Character keys
    # Check for Ctrl+d (half page down)
    if keyCombo.isCtrl('d'):
      let halfPage = max(1, viewportHeight div 2)
      for i in 0 ..< halfPage:
        configState.moveDown()
      return ConfigModeResult(kind: cmrHandled)

    # Check for Ctrl+u (half page up)
    if keyCombo.isCtrl('u'):
      let halfPage = max(1, viewportHeight div 2)
      for i in 0 ..< halfPage:
        configState.moveUp()
      return ConfigModeResult(kind: cmrHandled)

    # Any other modifier combination falls through so caller-level bindings
    # (e.g. `C-q = quit-force`) still reach the router.
    if not keyCombo.isPlainKey:
      return ConfigModeResult(kind: cmrUnhandled)

    case keyCombo.char
    of ":":
      return ConfigModeResult(kind: cmrEnterCommand)
    of "/":
      return ConfigModeResult(kind: cmrEnterSearch)
    of "?":
      return ConfigModeResult(kind: cmrEnterSearchBackward)
    of "n", "N":
      # Jump to the match the way the search went, N the other way.
      let found = configState.repeatSearch(reverse = keyCombo.char == "N")
      # Re-enable highlight whether found or not, like Vim's n; an empty query
      # must not touch the gate.
      if found.isSome:
        return ConfigModeResult(kind: cmrRepeatSearch)
      if configState.hasSearchQuery:
        return ConfigModeResult(
          kind: cmrSearchNotFound,
          errorMessage: "Pattern not found: " & configState.searchQuery,
        )
      return ConfigModeResult(kind: cmrHandled)
    of "j":
      configState.moveDown()
      return ConfigModeResult(kind: cmrHandled)
    of "k":
      configState.moveUp()
      return ConfigModeResult(kind: cmrHandled)
    of "g":
      # Start waiting for second 'g'
      configState.waitingForG = true
      return ConfigModeResult(kind: cmrHandled)
    of "G":
      configState.moveToLast()
      return ConfigModeResult(kind: cmrHandled)
    of "l", " ":
      # Edit/toggle value
      let item = configState.getSelectedItem()
      if item.isSome:
        case item.get.kind
        of cvkSection:
          discard # Section headers are not interactive
        of cvkBool:
          configState.toggleBoolValue(editorState)
        of cvkEnum:
          configState.openEnumPopup()
        of cvkInt, cvkFloat, cvkString, cvkColor:
          # Start edit mode for Int, Float, String and Color
          configState.startEdit()
      return ConfigModeResult(kind: cmrHandled)
    of "h":
      # Cycle backward / decrement
      let item = configState.getSelectedItem()
      if item.isSome:
        case item.get.kind
        of cvkEnum:
          configState.cycleEnumValue(editorState, false)
        of cvkInt:
          configState.decrementIntValue(editorState)
        of cvkFloat:
          configState.decrementFloatValue(editorState)
        else:
          discard
      return ConfigModeResult(kind: cmrHandled)
    else:
      discard

  return ConfigModeResult(kind: cmrUnhandled)
