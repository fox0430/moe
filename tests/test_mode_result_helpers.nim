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

## isHandled / hasError / getModeTransition / getOverlayTransition of the
## per-mode result types, checked once for every kind of each type.

import std/[unittest, options]

import ../src/moepkg/types/editor_types
import ../src/moepkg/command_handlers/[insert_handler, normal_handler, replace_handler]

template resultHelperTests(T: typedesc, handled, error: untyped) =
  suite $T & " - Result Helpers":
    test "isHandled is true only for the handled kind":
      for k in typeof(handled):
        checkpoint $k
        check T(kind: k).isHandled == (k == handled)

    test "hasError is true only for the error kind":
      for k in typeof(handled):
        checkpoint $k
        check T(kind: k).hasError == (k == error)

    test "getModeTransition returns the handled result's transition":
      check T(kind: handled, modeTransition: some(EditorMode.Visual)).getModeTransition ==
        some(EditorMode.Visual)
      check T(kind: handled, modeTransition: none(EditorMode)).getModeTransition.isNone

    test "getModeTransition is none for every other kind":
      for k in typeof(handled):
        if k != handled:
          checkpoint $k
          check T(kind: k).getModeTransition.isNone

template overlayHelperTests(T: typedesc, handled: untyped) =
  suite $T & " - Overlay Transition":
    test "getOverlayTransition returns the handled result's overlay":
      check T(kind: handled, overlayTransition: some(okCommand)).getOverlayTransition ==
        some(okCommand)
      check T(kind: handled, overlayTransition: none(OverlayKind)).getOverlayTransition.isNone

    test "getOverlayTransition is none for every other kind":
      for k in typeof(handled):
        if k != handled:
          checkpoint $k
          check T(kind: k).getOverlayTransition.isNone

resultHelperTests(InsertModeResult, imrHandled, imrError)
resultHelperTests(NormalModeResult, nmrHandled, nmrError)
resultHelperTests(ReplaceModeResult, rmrHandled, rmrError)

overlayHelperTests(InsertModeResult, imrHandled)
overlayHelperTests(NormalModeResult, nmrHandled)
