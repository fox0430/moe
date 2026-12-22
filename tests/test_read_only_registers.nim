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

## The read-only registers `.`, `:`, `%` and `/`, measured against Vim 9.2.

import std/[options, strutils, tables, unittest]

import pkg/results

import ../src/moepkg/command_handlers/result_processor
import ../src/moepkg/[buffer, types, editor, key_bindings, registers, register_listing]
import ../src/moepkg/[editor_window_layout, read_only_registers]
import ../src/moepkg/handler {.all.}
import ../src/moepkg/syntax/tokenizer
import vim_like_test_helper

proc press(e: Editor, keys: string) =
  for key in keysOf(keys):
    discard e.handleKeyCombo(key)

proc cursorAt(e: Editor): (int, int) =
  (e.activeWindow.cursor.line, e.activeWindow.cursor.column)

suite "Read-only registers: put":
  test "\".p types the last inserted text again after the cursor":
    let e = newVimLikeEditor(@["one", "two", "three"], 0, 0)
    e.press("ihello<Escape>j\".p")
    check e.lines == @["helloone", "twohello", "three"]
    check e.cursorAt == (1, 7)
    check e.state.mode == EditorMode.Normal

  test "a count types it that many times, and that is what . holds then":
    let e = newVimLikeEditor(@["one", "two", "three"], 0, 0)
    e.press("ihello<Escape>j3\".p")
    check e.lines == @["helloone", "twohellohellohello", "three"]
    check e.cursorAt == (1, 17)
    e.press("G\".p")
    check e.lines[2] == "thellohellohellohree"

  test "\".P types it before the cursor":
    let e = newVimLikeEditor(@["one", "two", "three"], 0, 0)
    e.press("ihello<Escape>j\".P")
    check e.lines == @["helloone", "twhelloo", "three"]
    check e.cursorAt == (1, 6)

  test "`.` repeats it as the Insert it was":
    let e = newVimLikeEditor(@["one", "two", "three"], 0, 0)
    e.press("ihello<Escape>j\".pj.")
    check e.lines == @["helloone", "twohello", "threehello"]

  test "keys typed in Insert type again, line breaks and all":
    let e = newVimLikeEditor(@["one", "two", "three"], 0, 0)
    e.press("ihel<Backspace>Xlo<Enter>yy<Escape>G\".p")
    check e.lines == @["heXlo", "yyone", "two", "theXlo", "yyhree"]
    check e.cursorAt == (4, 1)

  test "nothing inserted yet is E29":
    let e = newVimLikeEditor(@["one", "two", "three"], 1, 0)
    e.press("\".p")
    check e.lines == @["one", "two", "three"]
    check e.state.statusMessage == "E29: No inserted text yet"
    check e.state.mode == EditorMode.Normal

  test "\"%p puts the file name as characters, E32 without one":
    let e = newVimLikeEditor(@["one", "two", "three"], 0, 0)
    e.press("\"%p")
    check e.state.statusMessage == "E32: No file name"
    check e.lines == @["one", "two", "three"]
    e.activeBuffer.takeName("t.txt")
    e.press("\"%p")
    check e.lines[0] == "ot.txtne"
    check e.cursorAt == (0, 5)

  test "a count and gp go as for any put":
    let e = newVimLikeEditor(@["one", "two", "three"], 0, 0)
    e.activeBuffer.takeName("t.txt")
    e.press("2\"%P")
    check e.lines[0] == "t.txtt.txtone"
    let g = newVimLikeEditor(@["one", "two", "three"], 0, 0)
    g.activeBuffer.takeName("t.txt")
    g.press("\"%gp")
    check g.lines[0] == "ot.txtne"
    check g.cursorAt == (0, 6)

  test "\"/p puts the last search pattern, E35 without one":
    let e = newVimLikeEditor(@["one", "two", "three"], 0, 0)
    e.press("\"/p")
    check e.state.statusMessage == "E35: No previous regular expression"
    e.press("/tw<Enter>G\"/p")
    check e.lines == @["one", "two", "ttwhree"]

  test "\":p puts the last command line, E30 without one":
    let e = newVimLikeEditor(@["one", "two", "three"], 0, 0)
    e.press("\":p")
    check e.state.statusMessage == "E30: No previous command line"
    e.press(":noh<Enter>\":p")
    check e.lines[0] == "onohne"

  test "\": is the line run this session, not the history read from disk":
    # Vim 9.2 with viminfo: E30 until a line runs.
    let e = newVimLikeEditor(@["one"], 0, 0)
    e.state.input.commandState.history = @["wq"]
    e.press("\":p")
    check e.state.statusMessage == "E30: No previous command line"
    check e.lines == @["one"]

  test "Visual p puts it over the selection":
    let e = newVimLikeEditor(@["one", "two", "three"], 0, 0)
    e.activeBuffer.takeName("t.txt")
    e.press("vj\"%p")
    check e.lines == @["t.txtwo", "three"]
    check e.cursorAt == (0, 4)

  test "Visual \".p deletes the selection, then types the keys again there":
    let e = newVimLikeEditor(@["one two three"], 0, 0)
    e.press("Axy<Backspace>z<Escape>04lvl\".p")
    check e.lines == @["one xzo threexz"]
    check e.cursorAt == (0, 5)
    check e.state.mode == EditorMode.Normal
    check e.state.registers.getNoNamedRegister().getContent() == "tw"

  test "Visual \".p at the line's end types after the cursor":
    let e = newVimLikeEditor(@["one two three", "four"], 0, 0)
    e.press("ixz<Escape>0fhv$\".p")
    check e.lines == @["xzone two txzfour"]

  test "Visual \".P keeps the registers":
    let e = newVimLikeEditor(@["one two three"], 0, 0)
    check e.state.registers.setRegister('"', "Q", false).isOk
    e.press("ixz<Escape>06lvl\".P")
    check e.lines == @["xzone xzo three"]
    check e.state.registers.getNoNamedRegister().getContent() == "Q"

  test "Visual \".p with nothing inserted yet still deletes, then is E29":
    let e = newVimLikeEditor(@["one two three"], 0, 4)
    e.press("vl\".p")
    check e.lines == @["one o three"]
    check e.state.statusMessage == "E29: No inserted text yet"

  # Vim 9.2's nv_put deletes before it reads the register.
  for (keys, error) in [
    ("viw\"%p", "E32: No file name"),
    ("viw\":p", "E30: No previous command line"),
    ("viw\"/p", "E35: No previous regular expression"),
  ]:
    test "Visual " & keys & " holding nothing still deletes, then fails":
      let e = newVimLikeEditor(@["one two three"], 0, 4)
      e.press(keys)
      check e.lines == @["one  three"]
      check e.state.statusMessage == error
      check e.state.mode == EditorMode.Normal

  test "a macro that puts in . till the recursion limit leaves Insert":
    let e = newVimLikeEditor(@["one"], 0, 0)
    e.press("ix<Escape>")
    e.state.pendingInput.macroState.registers['a'] = @["\"", ".", "p", "@", "a"]
    e.press("@a")
    check e.state.statusMessage.startsWith("Replay recursion limit exceeded")
    check e.state.mode == EditorMode.Normal

  test "a \".p the recursion limit stops leaves what . holds, and what `.` repeats":
    let e = newVimLikeEditor(@["one"], 0, 0)
    e.press("ihello<Escape>")
    e.state.pendingInput.macroState.registers['a'] = @["\"", ".", "p", "@", "a"]
    e.press("@a")
    check e.state.statusMessage.startsWith("Replay recursion limit exceeded")
    let before = e.lines[0].len
    e.press("\".p")
    check e.lines[0].len == before + 5
    e.press(".")
    check e.lines[0].len == before + 10

  # Vim 9.2, `gv` after a register that holds nothing.
  for (lines, at, keys, start, finish) in [
    (@["one two three"], (0, 6), "vhh\"%p", (0, 4), (0, 4)),
    (@["one two"], (0, 6), "vhh\"%p", (0, 3), (0, 3)),
    (@["one", "two", "three"], (1, 1), "Vj\"%p", (0, 0), (0, 0)),
    (@["one two", "one two"], (0, 2), "<C-v>jh\"%p", (0, 1), (0, 1)),
  ]:
    test "gv after Visual " & keys & " on " & $lines & " selects where it was":
      let e = newVimLikeEditor(lines, at[0], at[1])
      e.press(keys)
      check e.state.statusMessage == "E32: No file name"
      let area = e.activeBuffer.lastVisual.get
      check (area.start.line, area.start.column) == start
      check (area.cursor.line, area.cursor.column) == finish

  # Vim 9.2: from where Visual started to where the delete left the cursor.
  for (lines, at, keys, start, finish) in [
    (@["one two three"], (0, 6), "vhh\".p", (0, 6), (0, 4)),
    (@["one two three"], (0, 4), "vll\".p", (0, 4), (0, 4)),
    (@["one two three"], (0, 4), "vll\".P", (0, 4), (0, 4)),
    (@["one two three"], (0, 4), "vll\".gp", (0, 4), (0, 4)),
    (@["one two"], (0, 6), "vhh\".p", (0, 6), (0, 3)),
    (@["one two"], (0, 4), "vll\".p", (0, 4), (0, 3)),
    (@["one two three", "four five"], (0, 4), "vj\".p", (0, 4), (0, 4)),
    (@["one two three", "four five"], (1, 3), "vk\".p", (1, 3), (0, 3)),
    (@["one two", "one two"], (0, 2), "<C-v>jh\".p", (0, 2), (0, 1)),
    (@["one two", "one two"], (0, 5), "<C-v>jl\".p", (0, 5), (0, 4)),
  ]:
    test "gv after Visual " & keys & " at " & $at & " of " & $lines:
      let e = newVimLikeEditor(lines, at[0], at[1])
      e.state.editState.lastInserted =
        some(@[TypedInput(kind: tiText, text: "hello", cursorAt: 5)])
      e.press(keys)
      check "hello" in e.lines[0]
      let area = e.activeBuffer.lastVisual.get
      check (area.start.line, area.start.column) == start
      check (area.cursor.line, area.cursor.column) == finish

  test "\".gp steps past the text, but not past the line's end":
    let e = newVimLikeEditor(@["one", "two"], 0, 0)
    e.press("ixz<Escape>j0l\".gp")
    check e.lines[1] == "twxzo"
    check e.cursorAt == (1, 4)
    let g = newVimLikeEditor(@["one", "two"], 0, 0)
    g.press("ixz<Escape>j$\".gp")
    check g.lines[1] == "twoxz"
    check g.cursorAt == (1, 4)

  test "Visual \".p is one undo":
    # Vim 9.2, the cursor too.
    let e = newVimLikeEditor(@["one two three"], 0, 0)
    e.press("Ahello<Escape>04lviw\".p")
    check e.lines == @["one hello threehello"]
    e.press("u")
    check e.lines == @["one two threehello"]
    check e.cursorAt == (0, 4)

  test "Visual \".p over lines is one undo":
    let e = newVimLikeEditor(@["one", "two", "three"], 0, 0)
    e.press("ihello<Escape>Vj\".p")
    check e.lines == @["hellothree"]
    e.press("u")
    check e.lines == @["helloone", "two", "three"]

  test "a recursive mapping with \".gp leaves Insert":
    # Long enough that the `l` of gp never beeps at the line's end.
    let e = newVimLikeEditor(@["a".repeat(200)], 0, 0)
    e.press("ix<Escape>")
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, "F2", "\" . g p F2", noremap = false
    ).len == 0
    e.press("<F2>")
    check e.state.statusMessage.startsWith("Replay recursion limit exceeded")
    check e.state.mode == EditorMode.Normal
    check not e.activeBuffer.inTransaction

suite "Read-only registers: what writes a register beeps and does nothing":
  for keys in ["\".dd", "\":yy", "\".x", "\"%X", "\"/D", "\"/Y"]:
    test keys:
      let e = newVimLikeEditor(@["one", "two", "three"], 1, 1)
      check e.state.registers.setRegister('"', "Q", false).isOk
      e.press(keys)
      check e.lines == @["one", "two", "three"]
      check e.state.mode == EditorMode.Normal
      check e.state.registers.getNoNamedRegister().getContent() == "Q"

  for keys in ["vl\".d", "vl\":y", "Vj\"/x"]:
    test "Visual " & keys:
      let e = newVimLikeEditor(@["one", "two", "three"], 1, 1)
      check e.state.registers.setRegister('"', "Q", false).isOk
      e.press(keys)
      check e.lines == @["one", "two", "three"]
      check e.state.mode == EditorMode.Normal
      check e.state.registers.getNoNamedRegister().getContent() == "Q"

  # Measured in Vim 9.2: the cursor goes where the operator would start.
  for (keys, at, want) in [
    ("vh\".d", (0, 5), (0, 4)),
    ("Vk\".d", (1, 5), (0, 5)),
    ("Vj\".y", (0, 5), (0, 0)),
    ("vj\".D", (0, 5), (0, 0)),
    ("<C-v>jh\".d", (0, 5), (0, 4)),
    ("vk\".x", (1, 5), (0, 5)),
  ]:
    test "Visual " & keys & " leaves the cursor where the operator starts":
      let e =
        newVimLikeEditor(@["one two three", "four five", "six seven"], at[0], at[1])
      e.press(keys)
      check e.lines == @["one two three", "four five", "six seven"]
      check e.state.mode == EditorMode.Normal
      check e.cursorAt == want

  test "\"%3X leaves the cursor where `3dh` would start":
    let e = newVimLikeEditor(@["hello world"], 0, 5)
    e.press("\"%3X")
    check e.lines == @["hello world"]
    check e.cursorAt == (0, 2)

  test "`.` with one beeps too, and so does the `.` after it":
    # Vim 9.2: `x` then `"%.` and `.` delete nothing more.
    let e = newVimLikeEditor(@["hello world"], 0, 0)
    e.press("x")
    check e.state.registers.getNoNamedRegister().getContent() == "h"
    let beeps = e.state.beepCount
    e.press("\"%.")
    check e.lines == @["ello world"]
    check e.state.registers.getNoNamedRegister().getContent() == "h"
    check e.state.beepCount == beeps + 1
    e.press(".")
    check e.lines == @["ello world"]
    check e.state.beepCount == beeps + 2

  test "`.` of a Visual delete with one beeps":
    let e = newVimLikeEditor(@["hello world"], 0, 0)
    e.press("vldw\"%.")
    check e.lines == @["llo world"]
    check e.state.registers.getNoNamedRegister().getContent() == "he"

  # Vim 9.2 notes the command before its register refuses it.
  for keys in ["\"%dw", "\"%x", "$\"%X", "vl\"%d", "V\"%D", "\"%dd"]:
    test "`.` after " & keys & " is refused again":
      let e = newVimLikeEditor(@["hello world"], 0, 0)
      e.press("x" & keys)
      let beeps = e.state.beepCount
      e.press(".")
      check e.lines == @["ello world"]
      check e.state.beepCount == beeps + 1

  test "\"%x on a closed fold goes to its start, as \"%dl":
    for keys in ["\"%x", "\"%dl"]:
      let e = newVimLikeEditor(@["one", "two", "three", "four"], 1, 0)
      check e.activeBuffer.foldState.addFold(1, 2)
      e.activeWindow.cursor = BufferPosition(line: 1, column: 1)
      e.press(keys)
      check e.lines == @["one", "two", "three", "four"]
      check e.cursorAt == (1, 0)

  # Vim 9.2's op_delete returns for nothing to delete before its register.
  for (lines, keys, want) in [
    (@["", "b"], "\"%x", @["", "b"]),
    (@["", "b"], "\"%dl", @["", "b"]),
    (@["", "b"], "\"%D", @["", "b"]),
    (@["ab"], "\"%X", @["ab"]),
    (@["()"], "\"%di(", @["()"]),
    (@["", "b"], "\"%sZ<Escape>", @["Z", "b"]),
    (@["()"], "\"%ci(Z<Escape>", @["(Z)"]),
  ]:
    test keys & " with nothing to take on " & $lines & " does not beep":
      let e = newVimLikeEditor(lines, 0, 0)
      let beeps = e.state.beepCount
      e.press(keys)
      check e.lines == want
      check e.state.beepCount == beeps

  # Vim 9.2, each in a macro, whose rest a beep drops.
  for (lines, line, keys, want) in [
    (@["a", ""], 1, "v\"%cfoo<Escape>", @["a", "foo"]),
    (@["a", ""], 1, "v\"%dafoo<Escape>", @["a", "foo"]),
    (@["a", ""], 1, "<C-v>\"%dafoo<Escape>", @["a", "foo"]),
    (@["", "b"], 0, "<C-v>\"%dafoo<Escape>", @["foo", "b"]),
    (@["", "b"], 0, "<C-v>\"%Xafoo<Escape>", @["foo", "b"]),
    (@["ab", "", ""], 0, "vdG\"%.afoo<Escape>", @["b", "", "foo"]),
    (@["ab", "", ""], 0, "vcx<Escape>G\"%.0afoo<Escape>", @["xb", "", "xfoo"]),
    # These get to the register.
    (@["a", ""], 1, "<C-v>\"%cfoo<Escape>", @["a", ""]),
    (@["a", ""], 1, "V\"%dafoo<Escape>", @["a", ""]),
    (@["", "b"], 0, "v\"%dafoo<Escape>", @["", "b"]),
    (@["", "b"], 0, "v\"%cfoo<Escape>", @["", "b"]),
    (@["a", "", ""], 1, "<C-v>j\"%dafoo<Escape>", @["a", "", ""]),
  ]:
    test "Visual " & keys & " on " & $lines & " goes on only past an empty region":
      let e = newVimLikeEditor(lines, line, 0)
      e.press("qa" & keys & "q")
      let m = newVimLikeEditor(lines, line, 0)
      m.state.pendingInput.macroState.registers['a'] =
        e.state.pendingInput.macroState.registers['a']
      m.press("@a")
      check m.lines == want

  test "a yank of nothing with one beeps":
    for (line, keys) in [("", "\"%yl"), ("()", "\"%yi(")]:
      let e = newVimLikeEditor(@[line, "b"], 0, 0)
      let beeps = e.state.beepCount
      e.press(keys)
      check e.state.beepCount == beeps + 1

  for (keys, want) in [
    ("\"%x", 3),
    ("\"%yl", 3),
    ("\"%dl", 3),
    ("\"%yy", 3),
    ("\"%dd", 0),
    ("\"%X", 2),
    ("v\"%d", 3),
    ("v\"%y", 3),
    ("V\"%d", 0),
  ]:
    test "$" & keys & " drops the wanted line end, as Vim's":
      let e = newVimLikeEditor(@["abcd", "a much longer line"], 0, 0)
      e.press("$" & keys & "j")
      check e.cursorAt == (1, want)

  test "setRegister refuses them and writes nothing":
    let e = newVimLikeEditor(@["one"], 0, 0)
    check e.state.registers.setRegister('0', "Q", false).isOk
    for name in ".:%/":
      check e.state.registers.setRegister(name, "x", false).isErr
    check e.state.registers.number[0].getContent() == "Q"

  test "a motion after one goes as it would":
    let e = newVimLikeEditor(@["one", "two", "three"], 0, 0)
    e.press("\".j")
    check e.cursorAt == (1, 0)

suite "Read-only registers: a change goes into Insert though nothing goes":
  # Vim 9.2's op_change goes on after op_delete refused: typing starts where
  # the operator would.
  for (keys, at, want) in [
    ("\"%cw", (0, 6), "hello XXworld"),
    ("\"%s", (0, 6), "hello XXworld"),
    ("\"%3s", (0, 6), "hello XXworld"),
    ("\"%C", (0, 6), "hello XXworld"),
    ("\"%cc", (0, 6), "XXhello world"),
    ("\"%S", (0, 6), "XXhello world"),
    ("\"%cb", (0, 8), "hello XXworld"),
    ("viw\"%c", (0, 6), "hello XXworld"),
    ("Vj\"%c", (0, 6), "XXhello world"),
    ("vj\"%R", (0, 2), "XXhello world"),
  ]:
    test keys:
      let e = newVimLikeEditor(@["hello world", "second line"], at[0], at[1])
      check e.state.registers.setRegister('"', "Q", false).isOk
      e.press(keys & "XX<Escape>")
      check e.lines == @[want, "second line"]
      check e.state.mode == EditorMode.Normal
      check e.state.registers.getNoNamedRegister().getContent() == "Q"

  const Indented = @["  foo bar", "    baz qux", "third one"]
  for (lines, at, keys, want) in [
    # Lines: where the operator left the cursor.
    (Indented, (0, 6), "\"%cc", @["  XXfoo bar", "    baz qux", "third one"]),
    (Indented, (0, 6), "\"%S", @["  XXfoo bar", "    baz qux", "third one"]),
    (Indented, (0, 6), "\"%2cc", @["  foo XXbar", "    baz qux", "third one"]),
    (Indented, (0, 6), "\"%cj", @["  foo XXbar", "    baz qux", "third one"]),
    (Indented, (1, 6), "\"%ck", @["  foo XXbar", "    baz qux", "third one"]),
    (Indented, (0, 6), "V\"%c", @["XX  foo bar", "    baz qux", "third one"]),
    (Indented, (1, 6), "Vk\"%c", @["  foo XXbar", "    baz qux", "third one"]),
    (Indented, (1, 6), "vk\"%R", @["  foo XXbar", "    baz qux", "third one"]),
    # A block: on every line of it.
    (
      @["hello world", "second line"],
      (0, 2),
      "<C-v>jl\"%c",
      @["heXXllo world", "seXXcond line"],
    ),
    (
      @["hello world", "second line"],
      (0, 2),
      "<C-v>jl\"%C",
      @["heXXllo world", "seXXcond line"],
    ),
    (
      @["hello world", "second line"],
      (0, 2),
      "<C-v>j$\"%c",
      @["heXXllo world", "seXXcond line"],
    ),
    (
      @["hello world", "second line"],
      (0, 2),
      "<C-v>jl\"%R",
      @["XXhello world", "second line"],
    ),
    (
      @["abcdef", "\tx", "a", "abcdef"],
      (0, 3),
      "<C-v>3jl\"%c",
      @["abcXXdef", "XX\tx", "a", "abcXXdef"],
    ),
    # Past the last character, where the cursor can be in Visual.
    (@["abc", "abcdef"], (1, 3), "<C-v>k\"%c", @["abcXX", "abcXXdef"]),
    (@["a", "abcdef"], (1, 3), "vk\"%c", @["aXX", "abcdef"]),
    (@["", "abcdef"], (1, 3), "<C-v>k\"%c", @["XX", "XXabcdef"]),
  ]:
    test keys & " at " & $at & " of " & $lines:
      let e = newVimLikeEditor(lines, at[0], at[1])
      e.press(keys & "XX<Escape>")
      check e.lines == want
      check e.state.mode == EditorMode.Normal

  test "`.` of a block change types on every line of the block too":
    let e = newVimLikeEditor(@["hello world", "second line", "abcd", "efgh"], 0, 2)
    e.press("<C-v>jl\"%cXX<Escape>jj0.YY<Escape>")
    check e.lines == @["heXXllo world", "seXXcond line", "YYabcd", "YYefgh"]

  test "`.` does it again, and the beep drops the typing, as in Vim":
    # Vim 9.2: the beep flushes what `.` would type, and Insert stays.
    let e = newVimLikeEditor(@["hello world"], 0, 6)
    e.press("\"%cwXX<Escape>0.")
    check e.lines[0] == "hello XXworld"
    check e.state.mode == EditorMode.Insert
    check e.cursorAt == (0, 0)

suite "Read-only registers: :registers":
  test "listed after the others, in Vim's order":
    let e = newVimLikeEditor(@["one", "two", "three"], 0, 0)
    e.activeBuffer.takeName("t.txt")
    e.press("ihello<Escape>/ne<Enter>")
    e.state.registers.named['a'] = initRegister(rkChars, @["abc"])
    check e.executeCommandOverlay(":registers a/%.") != roQuit
    check e.state.ui.tempMessages ==
      @[
        RegisterListingHeader, "  c  \"a   abc", "  c  \".   hello", "  c  \"%   t.txt",
        "  c  \"/   ne",
      ]

  test ": is the command line before :registers, as Vim's":
    let e = newVimLikeEditor(@["one", "two", "three"], 0, 0)
    e.press(":noh<Enter>:registers :<Enter>")
    check e.state.ui.tempMessages == @[RegisterListingHeader, "  c  \":   noh"]

  test "the ones holding nothing are left out":
    let e = newVimLikeEditor(@["one", "two", "three"], 0, 0)
    check e.executeCommandOverlay(":registers .%/") != roQuit
    check e.state.ui.tempMessages == @[RegisterListingHeader]

  test "an Insert that typed nothing leaves . out":
    let e = newVimLikeEditor(@["one", "two", "three"], 0, 0)
    e.press("i<Escape>")
    check e.executeCommandOverlay(":registers .") != roQuit
    check e.state.ui.tempMessages == @[RegisterListingHeader]

suite "Read-only registers: Ctrl-R":
  test "<C-r>. at the prompt is the last inserted text":
    let e = newVimLikeEditor(@["one", "two", "three"], 0, 0)
    e.press(":<C-r>.")
    check e.state.statusMessage == "E29: No inserted text yet"
    e.press("<Escape>ihello<Escape>:<C-r>.")
    check e.state.input.line.text == "hello"

  test "<C-r>. types the keys again, as Vim's cmdline_paste_str":
    let e = newVimLikeEditor(@["one", "two", "three"], 0, 0)
    e.press("ihel<Backspace>Xlo<Escape>:<C-r>.")
    check e.state.input.line.text == "heXlo"

  test "<C-r>. puts a line break in as text, and a tab, so the line stays open":
    let e = newVimLikeEditor(@["one", "two", "three"], 0, 0)
    e.press("ifoo<Enter>b<Tab>r<Escape>:<C-r>.")
    check e.state.isCommandOverlay
    check e.state.input.line.text == "foo\rb\tr"

  # An auto-pair puts `()` in whole with the cursor between, and steps over
  # the `)` typed; a completion replaces the word typed.
  for (typed, want) in [
    (
      @[
        TypedInput(kind: tiText, text: "()", cursorAt: 1),
        TypedInput(kind: tiKey, key: KeyCombo(isSpecial: false, char: "x")),
        TypedInput(kind: tiRight),
        TypedInput(kind: tiKey, key: KeyCombo(isSpecial: false, char: "y")),
      ],
      "(x)y",
    ),
    (
      @[
        TypedInput(kind: tiKey, key: KeyCombo(isSpecial: false, char: "f")),
        TypedInput(kind: tiKey, key: KeyCombo(isSpecial: false, char: "o")),
        TypedInput(kind: tiText, text: "foobar", removeBefore: 2, cursorAt: 6),
      ],
      "foobar",
    ),
  ]:
    test "<C-r>. and :registers show " & want & " as typing it again leaves":
      let e = newVimLikeEditor(@["one"], 0, 0)
      e.state.editState.lastInserted = some(typed)
      e.press(":<C-r>.")
      check e.state.input.line.text == want
      e.press("<Escape>")
      check e.executeCommandOverlay(":registers .") != roQuit
      check e.state.ui.tempMessages == @[RegisterListingHeader, "  c  \".   " & want]

  test "<C-r><C-r>. puts a Ctrl key in as its character, as Vim's register holds it":
    let e = newVimLikeEditor(@["one"], 0, 0)
    e.press("A foo<C-w>bar<Escape>:<C-r><C-r>.")
    check e.state.input.line.text == " foo\x17bar"
    e.press("<Escape>")
    check e.executeCommandOverlay(":registers .") != roQuit
    check e.state.ui.tempMessages == @[RegisterListingHeader, "  c  \".    foo^Wbar"]

  # Each typed on an empty line, then put in at an empty prompt.
  for (keys, buffer, want, literally) in [
    ("i(<Backspace>x", @["x"], "x", "x"),
    ("i(a<Backspace><Backspace>x", @["x"], "x", "x"),
    ("ia foo<C-w><Backspace>bar", @["abar"], "abar", "a foo\x17\x08bar"),
    ("iq!<A-Enter>foo", @["q!", "foo"], "q!\rfoo", "q!\rfoo"),
  ]:
    test "<C-r>. and <C-r><C-r>. after " & keys:
      let e = newVimLikeEditor(@[""], 0, 0)
      e.press(keys & "<Escape>")
      check e.lines == buffer
      e.press(":<C-r>.")
      check e.state.isCommandOverlay
      check e.state.input.line.text == want
      e.press("<C-u><C-r><C-r>.")
      check e.state.input.line.text == literally

  test "<C-r>. and :registers read a key bound to another's edit as that edit":
    let e = newVimLikeEditor(@[""], 0, 0)
    for (key, command) in [
      ("C-j", "insert-newline"), ("C-k", "insert-backspace"), ("C-l", "insert-delete")
    ]:
      check e.keyBindingRegistry.addRuntimeMapping(
        EditorMode.Insert, key, command, noremap = false
      ).len == 0
    e.press("ifoox<C-k><C-j>bar<Escape>")
    check e.lines == @["foo", "bar"]
    e.press(":<C-r>.")
    check e.state.input.line.text == "foo\rbar"
    e.press("<Escape>")
    check e.executeCommandOverlay(":registers .") != roQuit
    check e.state.ui.tempMessages == @[RegisterListingHeader, "  c  \".   foo^Jbar"]
    e.press("G$.")
    check e.lines == @["foo", "bafoo", "barr"]

  test "<C-r>% and <C-r>/ keep a line feed, which is no line break":
    let e = newVimLikeEditor(@["one"], 0, 0)
    e.activeBuffer.takeName("a\nb")
    e.state.input.search.last.pattern = "x\ny"
    for (name, want) in [("%", "a\nb"), ("/", "x\ny")]:
      for how in ["<C-r>", "<C-r><C-r>"]:
        e.press(":" & how & name)
        check e.state.input.line.text == want
        e.press("<Escape>")

  test "\"%p and \"/p put a line feed in as the NUL it stands for":
    for (name, want) in [("%", "oa\0bne"), ("/", "ox\0yne")]:
      let e = newVimLikeEditor(@["one"], 0, 0)
      e.activeBuffer.takeName("a\nb")
      e.state.input.search.last.pattern = "x\ny"
      e.press("\"" & name & "p")
      check e.lines == @[want]

  test "the ones put as text stay on one line whatever CR they hold":
    # Vim puts the CR itself, which no line of a decoded buffer holds.
    for (name, text) in [(':', "s/,/\r/g"), ('/', "s/,/\r/g"), ('%', "s/,/\r\n/g")]:
      let e = newVimLikeEditor(@["one"], 0, 0)
      e.state.input.commandState.lastRun = text
      e.state.input.search.last.pattern = text
      e.activeBuffer.takeName(text)
      e.press("\"" & name & "p")
      check e.lines == @[if name == '%': "os/,/\0/gne" else: "os/,//gne"]

  for (typed, want) in [
    ("i<Backspace>x", "axcd"), # The pair was there before
    ("i(<Backspace>x", "abxcd"), # Typed, and taken again
    ("i((<Backspace><Backspace><Backspace>x", "axcd"), # Both
  ]:
    test "<C-r>. takes only a closer " & typed & " put in":
      let e = newVimLikeEditor(@["f()"], 0, 2)
      e.state.autoCloseParen = true
      e.state.autoDeleteParen = true
      e.press(typed & "<Escape>")
      check e.lines == @["fx"] or e.lines == @["f(x)"]
      e.press(":abcd<Left><Left><C-r>.")
      check e.state.input.line.text == want

  for split in [bsmNoIndent, bsmIndent]:
    test "<C-r>. and :registers show the pair Enter split, " & $split:
      let e = newVimLikeEditor(@[""], 0, 0)
      e.state.autoCloseParen = true
      e.state.bracketSplit = split
      check e.keyBindingRegistry.addRuntimeMapping(
        EditorMode.Insert, "C-j", "insert-newline", noremap = false
      ).len == 0
      for enter in ["<Enter>", "<C-j>"]:
        e.press("cc{" & enter & "x<Escape>")
        check e.lines.len >= 3
        e.press(":<C-r>.")
        check e.state.input.line.text == "{\rx\r}"
        e.press("<Escape>")
        check e.executeCommandOverlay(":registers .") != roQuit
        check e.state.ui.tempMessages == @[RegisterListingHeader, "  c  \".   {^Jx^J}"]

  test "`.` types an Enter that split a pair again":
    let e = newVimLikeEditor(@["", ""], 0, 0)
    e.state.autoCloseParen = true
    e.state.bracketSplit = bsmNoIndent
    e.press("i{<Enter>x<Escape>G.")
    check e.lines == @["{", "x", "}", "{", "x", "}"]

  test "`.` types a Backspace that took a closer again":
    let e = newVimLikeEditor(@["", ""], 0, 0)
    e.press("i(<Backspace>x<Escape>j.")
    check e.lines == @["x", "x"]

  for prompt in [":", "/"]:
    test prompt & "<C-r>. stays open when the record starts with a Backspace":
      let e = newVimLikeEditor(@["one two"], 0, 3)
      e.press("i<Backspace>dd<Escape>")
      check e.lines == @["ondd two"]
      e.press(prompt & "<C-r>.")
      check e.state.hasOverlay
      check e.state.input.line.text == "dd"
      check e.lines == @["ondd two"]

  test "<C-r>. takes nothing before the cursor for a Delete at the line's end":
    let e = newVimLikeEditor(@["one"], 0, 0)
    e.press("i<Delete>x<Escape>:ab<C-r>.")
    check e.state.input.line.text == "abx"

  test "<C-r>. runs no key only Insert knows":
    let e = newVimLikeEditor(@["one"], 0, 0)
    e.press("ia<C-t>b<Escape>:<C-r>.")
    check e.state.input.line.text == "ab"

  test "<C-r>. keeps bytes that are not UTF-8":
    let e = newVimLikeEditor(@["one"], 0, 0)
    e.state.editState.lastInserted =
      some(@[TypedInput(kind: tiText, text: "\x83\x65", cursorAt: 2)])
    e.press(":<C-r>.")
    check e.state.input.line.text == "\x83\x65"

  test "`.` types the Enter and the Backspace pressed again, modifier and all":
    for (keys, modifier) in {"{<A-Enter>": kmAlt, "(<S-Backspace>": kmShift}:
      let e = newVimLikeEditor(@[""], 0, 0)
      e.state.autoCloseParen = true
      e.state.autoDeleteParen = true
      e.state.bracketSplit = bsmNoIndent
      e.press("i" & keys & "<Escape>")
      let last = e.state.editState.lastInserted.get[^1]
      check last.kind == tiKey
      check last.splitPair or last.tookCloser
      check last.key.modifiers == {modifier}

suite "Read-only registers: what Replace typed":
  for (keys, held, lines) in [
    ("Rbar<Escape>j0\".p", "bar", @["bardef", "gbarhijkl"]),
    ("Rbar<Backspace>z<Escape>", "baz", @["bazdef", "ghijkl"]),
    ("Rb<Enter>c<Escape>", "b\nc", @["b", "ccdef", "ghijkl"]),
    ("Rxy<Right>z<Escape>", "z", @["xyczef", "ghijkl"]),
    ("Rxy<Right><Escape>", "xy", @["xycdef", "ghijkl"]),
    ("R<Escape>", "", @["abcdef", "ghijkl"]),
    ("Rxy<Escape>j0i<C-a><Escape>", "xy", @["xycdef", "xyghijkl"]),
  ]:
    test ". after " & keys:
      let e = newVimLikeEditor(@["abcdef", "ghijkl"], 0, 0)
      e.state.editState.lastInserted =
        some(@[TypedInput(kind: tiText, text: "old", cursorAt: 3)])
      e.press(keys)
      let text = e.state.readOnlyRegisterText(e.activeBuffer, '.')
      check text == Result[string, string].ok(held)
      check e.lines == lines

  test "a bracket is not paired when typed again":
    let e = newVimLikeEditor(@["abc", ""], 0, 0)
    e.state.autoCloseParen = true
    e.press("R(<Escape>j\".p")
    check e.lines == @["(bc", "("]

  proc held(e: Editor): string =
    e.state.readOnlyRegisterText(e.activeBuffer, '.').get("")

  test "a Backspace takes back one character alone when typed again":
    let e = newVimLikeEditor(@["abc", "foo)"], 0, 0)
    e.state.autoCloseParen = true
    e.state.autoDeleteParen = true
    e.press("R(<Backspace>x<Escape>j0ea<C-a><Escape>")
    check e.lines == @["xbc", "foox)"]

  test "a Backspace takes no soft tab stop when typed again":
    let e = newVimLikeEditor(@["abcdef", ""], 0, 0, expandTab = true, shiftWidth = 4)
    e.state.softTabStop = 4
    e.press("R    <Backspace>x<Escape>j\".p")
    check e.lines == @["   xef", "   x"]

  test "a Backspace after Enter or at the start joins and erases again":
    let e = newVimLikeEditor(@["ab", "cd"], 0, 0)
    e.press("Rx<Enter><Backspace>y<Escape>j0\".P")
    check e.lines == @["xy", "xycd"]
    let s = newVimLikeEditor(@["abcd", "efgh"], 0, 2)
    s.press("R<Backspace>z<Escape>")
    check s.lines[0] == "azcd"
    s.press("j$\".P")
    check s.lines[1] == "efzh"
    # What `.` and the register hold after it was typed again is the same.
    s.press(".")
    check s.lines[1] == "ezzh"

  for (language, typed, want) in [
    (langC, "{<Enter>}", @["{", "}"]),
    (langLua, "if x then<Enter>end", @["if x then", "end"]),
    (langBash, "if x; then<Enter>fi", @["if x; then", "fi"]),
  ]:
    test "a closer is reindented again in " & $language:
      let e = newVimLikeEditor(
        @["", ""], 0, 0, autoIndent = true, expandTab = true, shiftWidth = 2
      )
      e.state.smartIndent = true
      e.activeBuffer.language = language
      e.press("R" & typed & "<Escape>G\".p")
      check e.lines[^2 ..^ 1] == want

  for (keys, want) in {
    "Rxyw<End>z<Escape>": "z", "R<Home>z<Escape>": "z", "Rxy<Home><Escape>": "xy"
  }:
    test ". after " & keys & ", where the move may stay put":
      let e = newVimLikeEditor(@["ab", "cd"], 0, 0)
      e.press(keys)
      check e.held == want

  test "Backspaces alone erase each time they are typed again":
    let e = newVimLikeEditor(@["abcdefgh", "abcdefgh"], 0, 4)
    e.press("R<Backspace><Backspace><Escape>j$\".P")
    check e.lines == @["abcdefgh", "abcdeh"]
    e.press("$.")
    check e.lines[1] == "abch"
    e.press("$\".P")
    check e.lines[1] == "ah"

  test "a click ends what . holds, and typing after it starts anew":
    let e = newVimLikeEditor(@["abcdef", "ghijkl"], 0, 0)
    e.state.showTabLine = false
    e.config.standard.mouse = true
    e.press("Rxy")
    let
      window = e.activeWindow
      x = window.viewport.x + e.gutterWidth(window) + 3
    check e.handlePointerInput(initPointerInput(window.viewport.y + 1, x))
    check e.state.mode == EditorMode.Replace
    check e.cursorAt == (1, 3)
    e.press("z<Escape>")
    check e.lines == @["xycdef", "ghizkl"]
    check e.held == "z"

  test "a paste is refused and leaves what is being typed":
    let e = newVimLikeEditor(@["abcdef"], 0, 0)
    e.press("Rxy")
    check e.handlePaste("paste")
    e.press("z<Escape>")
    check e.lines == @["xyzdef"]
    check e.held == "xyz"

  test "going to another window ends what it notes":
    let e = newVimLikeEditor(@["abcdef"], 0, 0)
    e.press(":vsplit<Enter>")
    check e.windowManager.windows.len == 2
    e.press("Rxy")
    e.focusWindow(1 - e.windowManager.activeWindowIndex)
    check e.held == "xy"
    # Replace goes on there, and what it types is noted anew.
    check e.state.mode == EditorMode.Replace
    e.press("foo<Escape>")
    check e.held == "foo"
    check e.state.mode == EditorMode.Normal

suite "Read-only registers: a read-only buffer":
  proc refused(keys: string, lines = @["abcdef", "abcdef"]): Editor =
    result = newVimLikeEditor(lines, 0, 3)
    result.press("ifoo<Escape>x")
    result.state.statusMessage = ""
    result.activeBuffer.readOnly = true
    let before = result.lines
    result.press(keys)
    check result.lines == before
    check result.state.mode == EditorMode.Normal
    check "read-only" in result.state.statusMessage.toLowerAscii

  for keys in ["\"%x", "\"%X", "v\"%d", "v\"%c", "V\"%c", "\".p", "\".P", "v\".p"]:
    test keys & " says so and leaves what `.` repeats":
      let e = refused(keys)
      check e.state.editState.lastEditCommand.get.kind == lecDeleteChar
      check e.state.editState.lastEditCommand.get.register.isNone

  test "Visual \"%c leaves the cursor on the line":
    let e = newVimLikeEditor(@["a", "abcdef"], 1, 3)
    e.activeBuffer.readOnly = true
    e.press("vk\"%c")
    check e.state.mode == EditorMode.Normal
    check e.cursorAt == (0, 0)

  test "`.` of them says so too":
    for keys in ["x", "X", "vd", "vcz<Escape>", "\".p"]:
      let e = newVimLikeEditor(@["abcdef", "abcdef"], 0, 3)
      e.press("ifoo<Escape>" & (if keys[0] == '"': keys else: "\"%" & keys))
      e.activeBuffer.readOnly = true
      let before = e.lines
      e.state.statusMessage = ""
      e.press(".")
      check e.lines == before
      check e.state.mode == EditorMode.Normal
      check e.state.statusMessage == "Buffer is read-only"

suite "Read-only registers: the message line after typing again":
  for keys in ["\".p", "."]:
    test keys & " leaves no mode message":
      let e = newVimLikeEditor(@["one"], 0, 0)
      e.press("ifoo<Escape>" & keys)
      check e.state.mode == EditorMode.Normal
      check e.state.statusMessage == ""
