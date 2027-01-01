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

import std/[options, unittest]

import ../src/moepkg/modes

suite "Modes - overlayLabel":
  test "okCommand returns COMMAND":
    check overlayLabel(okCommand) == "COMMAND"

  test "okSearch returns SEARCH":
    check overlayLabel(okSearch) == "SEARCH"

  test "okRename returns RENAME":
    check overlayLabel(okRename) == "RENAME"

suite "Modes - modeLabel":
  test "Normal mode":
    check modeLabel(EditorMode.Normal) == "NORMAL"

  test "Insert mode":
    check modeLabel(EditorMode.Insert) == "INSERT"

  test "Visual mode":
    check modeLabel(EditorMode.Visual) == "VISUAL"

  test "VisualBlock mode":
    check modeLabel(EditorMode.VisualBlock) == "VISUAL BLOCK"

  test "VisualLine mode":
    check modeLabel(EditorMode.VisualLine) == "VISUAL LINE"

  test "modes that return to Insert after Ctrl-o are marked, as Vim shows them":
    check modeLabel(EditorMode.Normal, resumes = some(EditorMode.Insert)) ==
      "(insert) NORMAL"
    check modeLabel(EditorMode.Visual, resumes = some(EditorMode.Insert)) ==
      "(insert) VISUAL"
    check modeLabel(EditorMode.VisualLine, resumes = some(EditorMode.Insert)) ==
      "(insert) VISUAL LINE"
    check modeLabel(EditorMode.VisualBlock, resumes = some(EditorMode.Insert)) ==
      "(insert) VISUAL BLOCK"
    check modeLabel(EditorMode.Insert, resumes = some(EditorMode.Insert)) == "INSERT"

  test "Replace mode":
    check modeLabel(EditorMode.Replace) == "REPLACE"

  test "Filer mode":
    check modeLabel(EditorMode.Filer) == "FILER"

  test "a listing in Normal mode is named by the listing, but not in Visual":
    check modeLabel(StatusMode(view: mskHelp)) == "HELP"
    check modeLabel(StatusMode(view: mskHelp), resumes = some(EditorMode.Insert)) ==
      "HELP"
    check modeLabel(StatusMode(mode: EditorMode.Visual, view: mskHelp)) == "VISUAL"

  test "RecentFile mode":
    check modeLabel(EditorMode.RecentFile) == "RECENT"

  test "Debug mode":
    check modeLabel(EditorMode.Debug) == "DEBUG"

  test "Config mode":
    check modeLabel(EditorMode.Config) == "CONFIG"

  test "References mode":
    check modeLabel(EditorMode.References) == "REFERENCES"

  test "DocumentSymbol mode":
    check modeLabel(EditorMode.DocumentSymbol) == "SYMBOLS"

  test "CallHierarchy mode":
    check modeLabel(EditorMode.CallHierarchy) == "CALL HIERARCHY"

  test "Normal mode with Insert to resume":
    check modeLabel(EditorMode.Normal, some(EditorMode.Insert)) == "(insert) NORMAL"

  test "Visual modes with Replace to resume":
    check modeLabel(EditorMode.Normal, some(EditorMode.Replace)) == "(replace) NORMAL"
    check modeLabel(EditorMode.VisualBlock, some(EditorMode.Replace)) ==
      "(replace) VISUAL BLOCK"

  test "Normal mode with nothing to resume":
    check modeLabel(EditorMode.Normal, none(EditorMode)) == "NORMAL"

  test "Insert mode ignores what resumes":
    check modeLabel(EditorMode.Insert, some(EditorMode.Insert)) == "INSERT"

suite "Modes - isFileEditMode":
  test "Normal is file edit mode":
    check isFileEditMode(EditorMode.Normal) == true

  test "Insert is file edit mode":
    check isFileEditMode(EditorMode.Insert) == true

  test "Visual is file edit mode":
    check isFileEditMode(EditorMode.Visual) == true

  test "VisualBlock is file edit mode":
    check isFileEditMode(EditorMode.VisualBlock) == true

  test "VisualLine is file edit mode":
    check isFileEditMode(EditorMode.VisualLine) == true

  test "Replace is file edit mode":
    check isFileEditMode(EditorMode.Replace) == true

  test "Filer is not file edit mode":
    check isFileEditMode(EditorMode.Filer) == false

  test "RecentFile is not file edit mode":
    check isFileEditMode(EditorMode.RecentFile) == false

  test "Debug is not file edit mode":
    check isFileEditMode(EditorMode.Debug) == false

  test "Config is not file edit mode":
    check isFileEditMode(EditorMode.Config) == false

  test "References is not file edit mode":
    check isFileEditMode(EditorMode.References) == false

  test "DocumentSymbol is not file edit mode":
    check isFileEditMode(EditorMode.DocumentSymbol) == false

  test "CallHierarchy is not file edit mode":
    check isFileEditMode(EditorMode.CallHierarchy) == false

suite "Modes - OverlayKind enumeration":
  test "All overlay kinds are defined":
    # Verify all overlay kinds exist
    check okCommand in {okCommand, okSearch, okRename}
    check okSearch in {okCommand, okSearch, okRename}
    check okRename in {okCommand, okSearch, okRename}
