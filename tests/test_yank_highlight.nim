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

import std/[monotimes, options, strutils, times, unittest]

import pkg/celina

import
  ../src/moepkg/[
    buffer, color, config, editor, editor_frame, theme_one_dark, editor_redraw,
    editor_window, handler, render_utils, types, yank_highlight,
  ]

import ../src/moepkg/key_bindings
import ../src/moepkg/key_bindings/registry
import ../src/moepkg/types/redraw_types

const
  Width = 40
  Height = 12

proc keys(e: Editor, spec: string) =
  for key in spec.split(' '):
    discard e.handleKeyCombo(parseKeyCombo(key).get)

proc yankEditor(text: string, lit = true): Editor =
  var config = newEditorConfig()
  config.theme.kind = tkDefault
  config.highlight.yank = lit
  config.highlight.yankTimeout = 10000
  config.clipboard.enable = false
  config.standard.number = false
  config.standard.sidebar = false
  result = newEditor(config)
  setThemeColors(OneDarkColors)
  discard result.activeBuffer.insertText(BufferPosition(), text)
  result.state.cursor = BufferPosition()

proc litRows(e: Editor, rows: int): seq[string] =
  ## `#` for each cell drawn in the yank's colors, from each row's start.
  var b = newBuffer(Width, Height)
  e.render(b)
  let view = e.activeWindow.viewport
  for y in view.y ..< view.y + rows:
    var row = ""
    for x in 0 ..< Width:
      row.add(if b[x, y].style == yankHighlightStyle(): '#' else: '.')
    result.add row.strip(leading = false, chars = {'.'})

suite "Yank highlight":
  test "Off by default":
    check not newEditorConfig().highlight.yank
    let e = yankEditor("hello world", lit = false)
    e.keys("y i w")
    check e.state.yankHighlight.isNone

  test "A characterwise yank":
    let e = yankEditor("hello world")
    e.keys("w y i w")
    check e.litRows(1) == @["......#####"]

  test "A characterwise yank over lines takes the line break":
    let e = yankEditor("abc\ndef")
    e.keys("l v j y")
    check e.litRows(2) == @[".###", "##"]

  test "A linewise yank shows on an empty line too":
    let e = yankEditor("abc\n\ndef")
    e.keys("2 y y")
    check e.litRows(3) == @["####", "#", ""]

  test "A block yank":
    let e = yankEditor("abcd\nefgh\nijkl")
    e.keys("l C-v j l y")
    check e.litRows(3) == @[".##", ".##", ""]

  test "A block yank to the lines' ends":
    let e = yankEditor("abcd\nef\nijkl")
    e.keys("l C-v j $ y")
    check e.litRows(3) == @[".###", ".#", ""]

  test "A block yank lights no cell past a line's end":
    let empty = yankEditor("")
    empty.keys("C-v y")
    check empty.litRows(1) == @[""]
    let e = yankEditor("ab\n\ncd")
    e.keys("C-v j y")
    check e.litRows(3) == @["#", "", ""]

  test "A tab's cells outside the block keep the trailing space color":
    let e = yankEditor("abcdef\nab\t\nabcdef")
    e.config.highlight.trailingSpaces = true
    e.state.tabStop = 8
    # Cells 1 to 3, of which the tab takes the last two.
    e.keys("l C-v j j l l y")
    check e.litRows(3) == @[".###", ".###", ".###"]
    var b = newBuffer(Width, Height)
    e.render(b)
    for x in 4 ..< 8:
      check b[x, e.activeWindow.viewport.y + 1].style.bg == trailingSpacesStyle().bg

  test "Visual Y lights whole lines":
    let e = yankEditor("abc\ndef")
    e.keys("l v Y")
    check e.litRows(2) == @["####", ""]

  test "A yank of nothing, a delete and the black hole register light nothing":
    let empty = yankEditor("")
    empty.keys("y l")
    check empty.state.yankHighlight.isNone
    let e = yankEditor("hello world")
    e.keys("\" _ y i w")
    check e.state.yankHighlight.isNone
    e.keys("\" _ y y")
    check e.state.yankHighlight.isNone
    e.keys("d w")
    check e.state.yankHighlight.isNone

  test "A macro's yank lights nothing":
    let e = yankEditor("hello world")
    e.keys("q a y y q")
    check e.state.yankHighlight.isSome
    e.state.yankHighlight = none(YankHighlight)
    e.keys("@ a")
    check e.state.yankHighlight.isNone
    # The keys typed after it light again.
    e.keys("y y")
    check e.state.yankHighlight.isSome

  test "A mapping's yank lights":
    let e = yankEditor("hello world")
    check e.keyBindingRegistry.addRuntimeMapping(EditorMode.Normal, "Y", "y i w") == ""
    e.keys("Y")
    check e.litRows(1) == @["#####"]

  test "Color codes and blanks take the yank's colors":
    let e = yankEditor("a #ff0000 \u3000b  ")
    e.keys("y y")
    check e.litRows(1) == @['#'.repeat(16)]

  test "The last line has no line break to light":
    let e = yankEditor("abc")
    e.keys("v $ y")
    check e.litRows(1) == @["###"]
    let empty = yankEditor("")
    empty.keys("v y")
    check empty.state.yankHighlight.isNone

  test "The next yank takes the light over":
    let e = yankEditor("abc def")
    e.keys("y i w w y i w")
    check e.litRows(1) == @["....###"]

  test "A yank of nothing puts the light out":
    let e = yankEditor("abc ()")
    e.keys("y i w")
    check e.state.yankHighlight.isSome
    # The black hole register keeps nothing, so the last yank stays.
    e.keys("$ \" _ y i (")
    check e.state.yankHighlight.isSome
    e.keys("y i (")
    check e.state.yankHighlight.isNone

  test "A closed fold lights when the yank takes all of it":
    let e = yankEditor("abc\nfold\nend\nxyz")
    e.keys("j V j z f")
    let text = "+-- 2 lines: fold"
    check e.litRows(3) == @["", "", ""]
    e.keys("y y")
    check e.litRows(3) == @["", '#'.repeat(text.len), ""]
    e.keys("g g 3 y y")
    check e.litRows(3) == @["####", '#'.repeat(text.len), "####"]
    e.keys("y y")
    check e.litRows(3) == @["####", "", ""]
    e.keys("l v j j y")
    check e.litRows(3) == @[".###", '#'.repeat(text.len), "##"]
    e.keys("g g C-v j j y")
    check e.litRows(3)[1] == ""

  test "A yank shows over a search match":
    let e = yankEditor("abc def abc")
    e.keys("*")
    check e.litRows(1) == @[""]
    e.keys("g g y i w")
    check e.litRows(1) == @["###"]

  test "An edit and a selection hide it":
    let e = yankEditor("abc def")
    e.keys("y i w v")
    check "#" notin e.litRows(1)[0]
    e.keys("Escape")
    check e.litRows(1) == @["###"]
    e.keys("x")
    check e.litRows(1) == @[""]

  test "Turning the option off hides it":
    let e = yankEditor("abc def")
    e.keys("y i w")
    check e.litRows(1) == @["###"]
    e.config.highlight.yank = false
    check e.litRows(1) == @[""]

  test "Only the window that yanked shows it":
    let e = yankEditor("abc def")
    let first = e.activeWindow
    discard e.vsplit()
    let second = e.activeWindow
    check first != second
    e.keys("y i w")
    check e.state.yankShownIn(second).isSome
    check e.state.yankShownIn(first).isNone

  test "Its time starts once a frame has shown it":
    let e = yankEditor("abc def")
    let late = getMonoTime() + initDuration(seconds = 60)
    e.keys("y i w")
    e.state.tickYankHighlight(late)
    check e.state.yankHighlight.get.until.isNone
    e.noteDrawn()
    e.state.tickYankHighlight(late)
    check e.state.yankHighlight.get.until == some(late + initDuration(seconds = 10))
    # The next yank waits for a frame of its own.
    e.keys("y y")
    e.state.tickYankHighlight(late)
    check e.state.yankHighlight.get.until.isNone

  test "It ends with its time, which draws a frame":
    let e = yankEditor("abc def")
    e.keys("y i w")
    check e.litRows(1) == @["###"]
    e.noteDrawn()
    e.state.tickYankHighlight()
    let until = e.state.yankHighlight.get.until.get
    e.state.tickYankHighlight(until - initDuration(milliseconds = 1))
    check e.state.yankHighlight.isSome
    check fkYankHighlight notin e.redrawCause.parts
    e.state.yankHighlight.get.until = some(getMonoTime())
    e.stepFrame(newBuffer(Width, Height).area)
    check e.state.yankHighlight.isNone
    check fkYankHighlight in e.redrawCause.parts
    check e.litRows(1) == @[""]
