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

## Debug-viewer side effects for hrDebug, split out of result_processor.nim so
## opening and closing the debug viewer live in one place.

import pkg/results

import ../[debug_viewer, editor, types, viewer_mode]

import handler_result

proc processDebugResult*(e: Editor, r: HandlerResult): bool =
  ## Open or focus the debug viewer. Returns true to continue.
  case r.kind
  of hrDebug:
    if e.focusExistingViewerWindow(mskDebug):
      return true
    let enterResult = e.enterViewerMode(
      mskDebug,
      ModeState(kind: mskDebug),
      e.debugInfo().createDebugTextBuffer(),
      vpVSplit,
    )
    if enterResult.isErr:
      e.state.failCommand("Failed to open debug: " & enterResult.error)
    else:
      e.state.statusMessage = "Debug info (auto-refresh)"
      # Listed before the viewer had the focus, so the next key or tick lists
      # it again, with the viewer's own window.
      e.state.timing.debugListedInFocus = false
      if e.state.timing.debugUpdateInterval == 0:
        e.state.timing.debugUpdateInterval = 500
    return true
  of hrDebugViewerQuit:
    e.leaveViewerMode(mskDebug)
    return true
  else:
    return true # Not the debug kind; caller misrouted (defensive)
