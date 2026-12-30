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

import
  std/
    [atomics, importutils, monotimes, options, os, strutils, tables, unicode, unittest]
from std/times import initDuration

import pkg/results

import ../src/moepkg/celina_backend
import
  ../src/moepkg/[
    editor, types, config, editor_frame, editor_render_window, buffer, encoding,
    handler, key_bindings, job_lanes, color, theme, render_utils,
  ]
import ../src/moepkg/syntax/tokenizer
import ../src/moepkg/command_handlers/result_processor
import ../src/moepkg/chunk_pool
import ../src/moepkg/picker/[layout, render, session]
import ../src/moepkg/picker/preview_matches {.all.}
import ../src/moepkg/picker/preview {.all.}
import ../src/moepkg/buffer/core {.all.}
import highlight_test_helper
from vim_like_test_helper import keysOf

let dir = getTempDir() / ("moe_test_picker_preview_" & $getCurrentProcessId())

proc utf16le(s: string): string =
  for r in s.runes:
    var code = r.int
    if code >= 0x10000:
      code -= 0x10000
      for unit in [0xD800 + (code shr 10), 0xDC00 + (code and 0x3FF)]:
        result.add char(unit and 0xFF)
        result.add char(unit shr 8)
    else:
      result.add char(code and 0xFF)
      result.add char(code shr 8)

proc numbered(prefix: string, count: int): string =
  for i in 0 ..< count:
    result.add prefix & " " & $i & "\n"

proc newPreviewEditor(): Editor =
  createDir(dir)
  let config = newEditorConfig()
  config.theme.kind = tkDefault
  newEditor(config)

proc openFilePicker(e: Editor, paths: openArray[string]) =
  ## A picker over the active window listing `paths` as files to open.
  var items: seq[PickerEntry]
  for path in paths:
    let name = path.extractFilename
    items.add PickerEntry(
      key: name, display: name, target: PickerTarget(kind: ptkFile, path: path)
    )
  e.state.enterPickerOverlay(
    PickerSession(title: "Files", items: items.toPickerItems, previews: true),
    "",
    e.activeWindow,
  )
  e.state.picker.advancePicker("", fuzzy = true)

proc typeKeys(e: Editor, spec: string) =
  for k in keysOf(spec):
    check e.handleKeyCombo(k)

proc frame(e: Editor, width = 120, height = 40): Buffer =
  result = newBuffer(width, height)
  e.render(result)

proc settlePreview(e: Editor) =
  ## Let the selection rest on its item long enough to be read.
  let now = getMonoTime()
  e.advancePickerPreview(now, onScreen = true)
  e.advancePickerPreview(now + PreviewSettle, onScreen = true)

const ShiftDown = KeyCombo(isSpecial: true, special: skDown, modifiers: {kmShift})
const ShiftUp = KeyCombo(isSpecial: true, special: skUp, modifiers: {kmShift})

proc previewHeight(e: Editor): int =
  e.state.pickerScreenLayout(e.screenSize.width, e.screenSize.height).preview.height

proc halfPreview(e: Editor): int =
  e.previewHeight div 2

proc row(screen: Buffer, y, x0, x1: int): string =
  for x in x0 ..< x1:
    result.add screen[x, y].symbol

suite "picker preview: cutting the start of a large file":
  test "UTF-8 ends at its last line ending":
    check cutAtLineEnd("ab\ncd\nef", CharacterEncoding.utf8) == "ab\ncd\n"

  test "Without a line ending, a character the end cuts is left out":
    check cutAtLineEnd("a\xC3", CharacterEncoding.utf8) == "a"
    check cutAtLineEnd("ab", CharacterEncoding.utf8) == "ab"

  test "UTF-16 ends at a line ending of its own unit":
    let head = utf16le("a\nb") & "\x00"
    check cutAtLineEnd(head, CharacterEncoding.utf16Le) == utf16le("a\n")

  test "UTF-16 does not take a newline byte across two units for one":
    # U+0A41 then U+4E00 is `41 0A 00 4E`: `0A 00` at an odd offset.
    let head = utf16le("ੁ一x")
    check cutAtLineEnd(head, CharacterEncoding.utf16Le) == head

  test "A high surrogate the end parts from its low one is left out":
    let head = utf16le("a😀")[0 ..< 4]
    check cutAtLineEnd(head, CharacterEncoding.utf16Le) == utf16le("a")

  test "UTF-16 with a byte order mark follows it":
    let head = "\xFF\xFE" & utf16le("a\nb")
    check cutAtLineEnd(head, CharacterEncoding.utf16) == "\xFF\xFE" & utf16le("a\n")

  test "UTF-32 big endian ends at a line ending of its own unit":
    let head = "\0\0\0a\0\0\0\n\0\0\0b\0\0"
    check cutAtLineEnd(head, CharacterEncoding.utf32Be) == "\0\0\0a\0\0\0\n"

  test "Bytes in no known encoding are kept as they are":
    check cutAtLineEnd("a\nb", CharacterEncoding.unknown) == "a\nb"

suite "picker preview: reading a file":
  setup:
    createDir(dir)
  teardown:
    removeDir(dir)

  test "A large file with no line ending is cut at a character, not read raw":
    let path = dir / "long.nim"
    # An odd start before two-byte characters puts the limit inside one.
    writeFile(path, "let x = \"" & "é".repeat(PreviewMaxBytes div 2) & "\"")
    let read = readPreview(path, newEditorConfig())
    check read.message == ""
    check read.cut
    check read.buffer != nil
    check read.buffer.allowsTextTransforms
    check read.buffer.language == SourceLanguage.langNim
    check read.buffer.getLine(0).startsWith("let x = \"éé")

  test "A large UTF-16 file with no byte order mark is cut on a line ending":
    # `Ø` (D8 00) is a lone surrogate read big endian, so the file reads as
    # UTF-16LE only, and as no UTF-8.
    let path = dir / "wide.txt"
    let text = numbered("Ø", 100_000)
    writeFile(path, utf16le(text))
    check utf16le(text).len > PreviewMaxBytes
    let read = readPreview(path, newEditorConfig())
    check read.message == ""
    check read.cut
    check read.buffer.encoding == CharacterEncoding.utf16Le
    check read.buffer.getLine(0) == "Ø 0"
    let last = read.buffer.getLine(read.buffer.len - 1)
    check last == "Ø " & $(read.buffer.len - 1)

  test "A small file is read whole":
    let path = dir / "small.txt"
    writeFile(path, "one\ntwo\n")
    let read = readPreview(path, newEditorConfig())
    check not read.cut
    check read.buffer.len == 2
    check read.buffer.getLine(1) == "two"

  test "A file read uses up no buffer number":
    let path = dir / "small.txt"
    writeFile(path, "one\n")
    let before = newTextBuffer()
    let read = readPreview(path, newEditorConfig())
    check read.buffer.id.int < 0
    check newTextBuffer().id.int == before.id.int + 1

  test "A file of the limit's size is not cut, one a byte larger is":
    let path = dir / "limit.txt"
    writeFile(path, "x".repeat(PreviewMaxBytes - 1) & "\n")
    check not readPreview(path, newEditorConfig()).cut
    writeFile(path, "x".repeat(PreviewMaxBytes) & "\n")
    check readPreview(path, newEditorConfig()).cut

  test "The start is read as the file is now, whatever size it had":
    let path = dir / "changed.txt"
    writeFile(path, "0123456789")
    check readHead(path, 100, size = 2) == "0123456789"
    check readHead(path, 100, size = 50) == "0123456789"
    check readHead(path, 4, size = 50) == "0123"

  test "A directory, a missing file and a binary file show why":
    check readPreview(dir, newEditorConfig()).message == "A directory"
    check readPreview(dir / "none", newEditorConfig()).message == "No such file"
    writeFile(dir / "bin", "a\0b")
    let binary = readPreview(dir / "bin", newEditorConfig())
    check binary.message == "A binary file"
    check binary.buffer.isNil

  when defined(posix):
    test "A pipe is not opened, which would wait for a writer":
      let path = dir / "fifo"
      check execShellCmd("mkfifo " & quoteShell(path)) == 0
      check readPreview(path, newEditorConfig()).message == "Not a regular file"

  test "The colors are those of the file opened":
    # The reserved word needs the config applied after the load.
    let path = dir / "colors.nim"
    writeFile(path, "proc f() = discard # TODO: x\n".repeat(50))
    let e = newPreviewEditor()
    let read = readPreview(path, e.config)
    let opened = e.loadOrCreateBuffer(path).get
    for b in [read.buffer, opened]:
      var rounds = 0
      while b.advanceHighlight(10_000) > 0 and rounds < 100:
        inc rounds
    check read.buffer.drawnCells == opened.drawnCells

suite "picker preview: in the picker":
  setup:
    createDir(dir)
  teardown:
    removeDir(dir)

  test "A file is read once the selection rests on it":
    let e = newPreviewEditor()
    let a = dir / "a.txt"
    writeFile(a, numbered("a", 3))
    e.openFilePicker([a])
    let now = getMonoTime()
    e.advancePickerPreview(now, onScreen = true)
    check e.state.picker.preview.reads.len == 0
    check e.pickerPreviewView(e.previewHeight).buffer.isNil
    check e.pickerPreviewView(e.previewHeight).title == "Preview"
    e.advancePickerPreview(now + PreviewSettle, onScreen = true)
    check e.state.picker.preview.reads.len == 1
    check e.pickerPreviewView(e.previewHeight).buffer.getLine(0) == "a 0"

  test "A file read for the preview is no buffer of the editor and runs no hook":
    let e = newPreviewEditor()
    e.config.hooks.entries =
      @[HookEntry(event: heBufReadPost, command: "true", timeout: 5)]
    let a = dir / "a.txt"
    writeFile(a, "a\n")
    let buffers = e.buffers.len
    e.openFilePicker([a])
    e.settlePreview()
    check e.pickerPreviewView(e.previewHeight).buffer != nil
    check e.buffers.len == buffers
    for job in e.jobLanes.jobs:
      check " hook" notin job.label

  test "A file a buffer holds shows the buffer, edits and all":
    let e = newPreviewEditor()
    let a = dir / "a.txt"
    writeFile(a, "on disk\n")
    check e.executeCommandOverlay(":e " & a) == roContinue
    check e.activeBuffer.replaceLine(0, "edited").isOk
    e.openFilePicker([a])
    e.settlePreview()
    check e.state.picker.preview.reads.len == 0
    check e.pickerPreviewView(e.previewHeight).buffer.id == e.activeBuffer.id
    check e.pickerPreviewView(e.previewHeight).buffer.getLine(0) == "edited"

  test "A file changed on disk is read again when the selection comes back":
    let e = newPreviewEditor()
    let (a, b) = (dir / "a.txt", dir / "b.txt")
    writeFile(a, "first\n")
    writeFile(b, "b\n")
    e.openFilePicker([a, b])
    e.settlePreview()
    check e.pickerPreviewView(e.previewHeight).buffer.getLine(0) == "first"
    writeFile(a, "second, longer\n")
    e.typeKeys("<C-n>")
    e.settlePreview()
    e.typeKeys("<C-p>")
    e.settlePreview()
    check e.pickerPreviewView(e.previewHeight).buffer.getLine(0) == "second, longer"

  test "A scroll typed with the move in one input scrolls the item moved to":
    let e = newPreviewEditor()
    let (a, b) = (dir / "a.txt", dir / "b.txt")
    writeFile(a, numbered("a", 100))
    writeFile(b, numbered("b", 100))
    e.openFilePicker([a, b])
    discard e.frame()
    e.typeKeys("<C-n>")
    check e.handleKeyCombo(ShiftDown)
    e.settlePreview()
    let view = e.pickerPreviewView(e.previewHeight)
    check view.buffer.getLine(0) == "b 0"
    check e.halfPreview > 0
    check view.topLine == e.halfPreview
    check e.handleKeyCombo(ShiftUp)
    check e.pickerPreviewView(e.previewHeight).topLine == 0

  test "An item moved back to starts at the top":
    let e = newPreviewEditor()
    let (a, b) = (dir / "a.txt", dir / "b.txt")
    writeFile(a, numbered("a", 100))
    writeFile(b, numbered("b", 100))
    e.openFilePicker([a, b])
    discard e.frame()
    e.settlePreview()
    check e.handleKeyCombo(ShiftDown)
    check e.pickerPreviewView(e.previewHeight).topLine > 0
    e.typeKeys("<C-n><C-p>")
    e.settlePreview()
    check e.pickerPreviewView(e.previewHeight).topLine == 0

  test "A query that moves the selection off an item drops its scroll":
    let e = newPreviewEditor()
    let (a, b) = (dir / "a.txt", dir / "b.txt")
    writeFile(a, numbered("a", 100))
    writeFile(b, numbered("b", 100))
    e.openFilePicker([a, b])
    discard e.frame()
    e.settlePreview()
    check e.handleKeyCombo(ShiftDown)
    let scrolled = e.pickerPreviewView(e.previewHeight).topLine
    check scrolled > 0
    # A query that keeps the selection on the item keeps the scroll.
    e.typeKeys("a")
    e.state.picker.advancePicker(e.state.input.line.text, fuzzy = true)
    e.settlePreview()
    check e.pickerPreviewView(e.previewHeight).topLine == scrolled
    e.typeKeys("<Backspace>b")
    e.state.picker.advancePicker(e.state.input.line.text, fuzzy = true)
    e.settlePreview()
    check e.pickerPreviewView(e.previewHeight).buffer.getLine(0) == "b 0"
    e.typeKeys("<Backspace>")
    e.state.picker.advancePicker(e.state.input.line.text, fuzzy = true)
    e.settlePreview()
    check e.pickerPreviewView(e.previewHeight).buffer.getLine(0) == "a 0"
    check e.pickerPreviewView(e.previewHeight).topLine == 0

  test "Nothing is read while the screen has no room for the preview":
    let e = newPreviewEditor()
    let a = dir / "a.txt"
    writeFile(a, "a\n")
    e.openFilePicker([a])
    let now = getMonoTime()
    e.advancePickerPreview(now, onScreen = false)
    e.advancePickerPreview(now + PreviewSettle, onScreen = false)
    check e.state.picker.preview.reads.len == 0
    e.advancePickerPreview(now + PreviewSettle, onScreen = true)
    e.advancePickerPreview(now + PreviewSettle + PreviewSettle, onScreen = true)
    check e.state.picker.preview.reads.len == 1

  test "Shift-Up recalls the history in a picker with nothing to preview":
    let e = newPreviewEditor()
    e.state.input.pickerHistory = @["older"]
    e.typeKeys(":picker<Enter>")
    check not e.state.picker.previews
    check e.handleKeyCombo(ShiftUp)
    check e.state.input.line.text == "older"

  test "Shift-Up scrolls the preview, not the history, in a picker with one":
    let e = newPreviewEditor()
    e.state.input.pickerHistory = @["older"]
    let a = dir / "a.txt"
    writeFile(a, numbered("a", 100))
    e.openFilePicker([a])
    discard e.frame()
    e.settlePreview()
    check e.handleKeyCombo(ShiftUp)
    check e.state.input.line.text == ""

  test "Shift-Up recalls the history on a screen with no room for the preview":
    let e = newPreviewEditor()
    e.state.input.pickerHistory = @["older"]
    let a = dir / "a.txt"
    writeFile(a, numbered("a", 100))
    e.openFilePicker([a])
    discard e.frame(40, 12)
    check e.state.showsPickerPreview
    check e.halfPreview == 0
    check e.handleKeyCombo(ShiftUp)
    check e.state.input.line.text == "older"

  test "Shift-Up recalls the history with the preview under no columns":
    let e = newPreviewEditor()
    e.state.input.pickerHistory = @["older"]
    let a = dir / "a.txt"
    writeFile(a, numbered("a", 100))
    e.openFilePicker([a])
    discard e.frame(2, 20)
    let layout = e.state.pickerScreenLayout(2, 20)
    check layout.preview.height > 0
    check not layout.previewShown
    check e.handleKeyCombo(ShiftUp)
    check e.state.input.line.text == "older"

  test "In Normal mode too, on a screen with no room for the preview":
    let e = newPreviewEditor()
    e.state.input.pickerHistory = @["older"]
    let a = dir / "a.txt"
    writeFile(a, numbered("a", 100))
    e.openFilePicker([a])
    discard e.frame(40, 12)
    e.typeKeys("<Esc>")
    check e.state.picker.normal
    check e.handleKeyCombo(ShiftUp)
    check e.state.input.line.text == "older"

  test "A long line draws the cells the row shows, tabs and all":
    let e = newPreviewEditor()
    e.config.standard.indentationLines = false
    let a = dir / "long.txt"
    writeFile(a, "\tab" & "x".repeat(500_000) & "\n")
    e.openFilePicker([a])
    discard e.frame()
    e.settlePreview()
    let screen = e.frame()
    let p = e.state.pickerScreenLayout(120, 40).preview
    let shown = screen.row(p.y, p.x, p.x + p.width)
    check shown.startsWith(" ".repeat(1 + e.tabStop) & "abxxx")
    check shown.len == p.width

  test "Indentation guides start at the first column of the text":
    let e = newPreviewEditor()
    check e.showIndentationLines
    let step = e.state.effectiveShiftWidth(e.activeBuffer)
    let a = dir / "indented.txt"
    writeFile(a, " ".repeat(2 * step) & "ab\n")
    e.openFilePicker([a])
    discard e.frame()
    e.settlePreview()
    let screen = e.frame()
    let p = e.state.pickerScreenLayout(120, 40).preview
    let level = indentGuideSymbol() & " ".repeat(step - 1)
    check screen.row(p.y, p.x, p.x + p.width).startsWith(" " & level & level & "ab")

  test "Scrolling stops with the last line at the top":
    let e = newPreviewEditor()
    let a = dir / "a.txt"
    writeFile(a, numbered("a", 5))
    e.openFilePicker([a])
    discard e.frame()
    e.settlePreview()
    for _ in 0 ..< 10:
      check e.handleKeyCombo(ShiftDown)
    check e.pickerPreviewView(e.previewHeight).topLine == 4
    check e.handleKeyCombo(ShiftUp)
    check e.pickerPreviewView(e.previewHeight).topLine == max(0, 4 - e.halfPreview)

  test "The preview draws the file's lines and its title":
    let e = newPreviewEditor()
    let a = dir / "a.txt"
    writeFile(a, numbered("line", 3))
    e.openFilePicker([a])
    discard e.frame()
    e.settlePreview()
    let screen = e.frame()
    let layout = e.state.pickerScreenLayout(120, 40)
    check layout.previewBeside
    let p = layout.preview
    check screen.row(p.y, p.x, p.x + p.width).strip == "line 0"
    check screen.row(p.y + 2, p.x, p.x + p.width).strip == "line 2"
    check " Preview " in screen.row(layout.frame.y, p.x, p.x + p.width)

  test "The preview is drawn on its own background, keeping a line's own":
    let e = newPreviewEditor()
    let saved = themeColors
    var colors = saved
    # Apart even in 256 colors, which the test terminal uses.
    colors[EditorColorPairIndex.pickerPreview] = ColorPair(
      foreground: ThemeColor(rgb: color.rgb("#ff0000")),
      background: ThemeColor(rgb: color.rgb("#00005f")),
    )
    colors[EditorColorPairIndex.markdownCodeBlock].background =
      ThemeColor(rgb: color.rgb("#5f0000"))
    setThemeColors(colors)
    defer:
      setThemeColors(saved)
    let a = dir / "a.md"
    writeFile(a, "text\n```\ncode\n```\n")
    e.openFilePicker([a])
    discard e.frame()
    e.settlePreview()
    let screen = e.frame()
    let p = e.state.pickerScreenLayout(120, 40).preview
    let
      surface = getThemeStyle(EditorColorPairIndex.pickerPreview)
      editorBg = getThemeStyle(EditorColorPairIndex.default).bg
      codeBg = getThemeStyle(EditorColorPairIndex.markdownCodeBlock).bg
    check surface.bg != editorBg
    check screen.row(p.y, p.x, p.x + p.width).strip == "text"
    for x in p.x ..< p.x + p.width:
      check screen[x, p.y].style.bg == surface.bg
      # Past the file's last line.
      check screen[x, p.y + p.height - 1].style.bg == surface.bg
    # The text keeps its own color, not the preview entry's.
    check screen[p.x + 1, p.y].style.fg != surface.fg
    check screen.row(p.y + 2, p.x, p.x + p.width).strip == "code"
    check screen[p.x + 1, p.y + 2].style.bg == codeBg

  test "A closed picker keeps no file read for it, and a resume reads again":
    let e = newPreviewEditor()
    let a = dir / "a.txt"
    writeFile(a, "a\n")
    e.openFilePicker([a])
    e.settlePreview()
    check e.state.picker.preview.reads.len == 1
    e.typeKeys("<Esc><Esc>")
    check not e.state.isPickerOverlay
    check e.state.lastPicker.preview.reads.len == 0
    e.typeKeys(":picker resume<Enter>")
    check e.state.isPickerOverlay
    e.settlePreview()
    check e.pickerPreviewView(e.previewHeight).buffer.getLine(0) == "a"

  test "A closed picker keeps no long line of a file read for it":
    let e = newPreviewEditor()
    let a = dir / "a.txt"
    writeFile(a, repeat("a", max(SharedLineMinBytes, 1)) & "\n")
    e.openFilePicker([a])
    e.settlePreview()
    let shown = e.pickerPreviewView(e.previewHeight).buffer
    var first = shown.sharedLine(0)
    discard e.frame()
    # With no threshold, the lines of the window behind take the one kept too.
    if SharedLineMinBytes > 0:
      check shown.sharedLine(0) == first
    # Held, the line would stay shared.
    first = nil
    e.typeKeys("<Esc><Esc>")
    check not e.state.isPickerOverlay
    discard e.frame()
    privateAccess(SharedLongLine)
    var kept = false
    for k in keptLongs:
      kept = kept or k.buffer == shown.id
    check not kept

  test "A resume with nothing selected shows nothing of the last subject":
    let e = newPreviewEditor()
    let a = dir / "a.txt"
    writeFile(a, "a\n")
    e.openFilePicker([a])
    e.settlePreview()
    check e.pickerPreviewView(e.previewHeight).title == "Preview"
    # Closed with a query that matches nothing before a frame took it.
    e.typeKeys("zzz<C-c>")
    check not e.state.isPickerOverlay
    e.typeKeys(":picker resume<Enter>")
    check e.state.isPickerOverlay
    e.state.picker.advancePicker(e.state.input.line.text, fuzzy = true)
    check e.state.picker.selectedTarget.isNone
    e.settlePreview()
    check e.pickerPreviewView(e.previewHeight).title == ""
    check e.pickerPreviewView(e.previewHeight).buffer.isNil

  test "A frame reads the file once the selection rests, if the screen has room":
    let e = newPreviewEditor()
    let a = dir / "a.txt"
    writeFile(a, "a\n")
    e.openFilePicker([a])
    check e.state.pickerScreenLayout(80, 16).preview.height == 0
    for _ in 0 ..< 2:
      discard e.frame(80, 16)
      e.state.picker.preview.since = getMonoTime() - PreviewSettle
    check e.state.picker.preview.reads.len == 0
    discard e.frame()
    check e.state.picker.preview.reads.len == 0
    e.state.picker.preview.since = getMonoTime() - PreviewSettle
    discard e.frame()
    check e.state.picker.preview.reads.len == 1
    check e.pickerPreviewView(e.previewHeight).buffer.getLine(0) == "a"

  test "An item gone over before the selection rests is not read":
    let e = newPreviewEditor()
    let (a, b) = (dir / "a.txt", dir / "b.txt")
    writeFile(a, "a\n")
    writeFile(b, "b\n")
    e.openFilePicker([a, b])
    let start = getMonoTime()
    e.advancePickerPreview(start, onScreen = true)
    e.typeKeys("<C-n>")
    # The wait starts again on the item moved to.
    let moved = start + initDuration(milliseconds = 40)
    e.advancePickerPreview(moved, onScreen = true)
    e.advancePickerPreview(start + PreviewSettle, onScreen = true)
    check e.state.picker.preview.reads.len == 0
    e.advancePickerPreview(moved + PreviewSettle, onScreen = true)
    check e.state.picker.preview.reads.len == 1
    check e.state.picker.preview.reads[0].path == b

  test "A file a buffer came to hold while closed shows the buffer on a resume":
    let e = newPreviewEditor()
    let a = dir / "a.txt"
    writeFile(a, "on disk\n")
    e.openFilePicker([a])
    e.settlePreview()
    check e.pickerPreviewView(e.previewHeight).buffer.getLine(0) == "on disk"
    e.typeKeys("<C-c>")
    check not e.state.isPickerOverlay
    check e.executeCommandOverlay(":e " & a) == roContinue
    check e.activeBuffer.replaceLine(0, "edited").isOk
    e.typeKeys(":picker resume<Enter>")
    check e.state.isPickerOverlay
    e.settlePreview()
    require e.pickerPreviewView(e.previewHeight).buffer != nil
    check e.pickerPreviewView(e.previewHeight).buffer.id == e.activeBuffer.id
    check e.pickerPreviewView(e.previewHeight).buffer.getLine(0) == "edited"

  test "The buffers picker shows a buffer, and another once it is gone":
    let e = newPreviewEditor()
    let (a, b) = (dir / "a.txt", dir / "b.txt")
    writeFile(a, "a\n")
    writeFile(b, "b\n")
    check e.executeCommandOverlay(":e " & a) == roContinue
    let aId = e.activeBuffer.id
    check e.executeCommandOverlay(":e " & b) == roContinue
    e.typeKeys(":picker buffers<Enter>")
    check e.state.isPickerOverlay
    e.state.picker.advancePicker("", fuzzy = true)
    var row = 0
    while e.state.picker.selectedTarget.get.buffer != aId:
      e.typeKeys("<C-n>")
      inc row
      require row < e.buffers.len
    e.settlePreview()
    check e.state.picker.preview.reads.len == 0
    require e.pickerPreviewView(e.previewHeight).buffer != nil
    check e.pickerPreviewView(e.previewHeight).buffer.id == aId
    check e.pickerPreviewView(e.previewHeight).title == "Preview"
    e.typeKeys("<C-c>")
    check e.closeBuffer(aId).isOk
    e.typeKeys(":picker resume<Enter>")
    e.settlePreview()
    # Gone from the list, the selection is back on the best.
    require e.pickerPreviewView(e.previewHeight).buffer != nil
    check e.pickerPreviewView(e.previewHeight).buffer.id != aId
    check e.pickerPreviewView(e.previewHeight).buffer.id ==
      e.state.picker.selectedTarget.get.buffer

  test "A buffer closed with the picker open shows why":
    let e = newPreviewEditor()
    let (a, b) = (dir / "a.txt", dir / "b.txt")
    writeFile(a, "a\n")
    writeFile(b, "b\n")
    check e.executeCommandOverlay(":e " & a) == roContinue
    let aId = e.activeBuffer.id
    check e.executeCommandOverlay(":e " & b) == roContinue
    e.typeKeys(":picker buffers<Enter>")
    e.state.picker.advancePicker("", fuzzy = true)
    var row = 0
    while e.state.picker.selectedTarget.get.buffer != aId:
      e.typeKeys("<C-n>")
      inc row
      check row < e.buffers.len
    e.settlePreview()
    require e.pickerPreviewView(e.previewHeight).buffer != nil
    check e.closeBuffer(aId).isOk
    e.settlePreview()
    check e.state.isPickerOverlay
    check e.pickerPreviewView(e.previewHeight).buffer.isNil
    check e.pickerPreviewView(e.previewHeight).message == "Buffer no longer available"

  test "A cut file's title says so":
    let e = newPreviewEditor()
    let (a, b) = (dir / "big.txt", dir / "small.txt")
    writeFile(a, numbered("big", 150_000))
    writeFile(b, "small\n")
    check getFileSize(a) > PreviewMaxBytes
    e.openFilePicker([a, b])
    e.settlePreview()
    check e.pickerPreviewView(e.previewHeight).title == "Preview (first 1 MiB)"
    e.typeKeys("<C-n>")
    e.settlePreview()
    check e.pickerPreviewView(e.previewHeight).title == "Preview"

  test "Under the list, the preview has its title on the rule above it":
    let e = newPreviewEditor()
    let a = dir / "a.txt"
    writeFile(a, numbered("line", 3))
    e.openFilePicker([a])
    e.settlePreview()
    let screen = e.frame(80, 24)
    let layout = e.state.pickerScreenLayout(80, 24)
    check not layout.previewBeside
    let p = layout.preview
    check p.height > 0
    let rule = screen.row(p.y - 1, layout.frame.x, layout.frame.x + layout.frame.width)
    check rule.startsWith("├")
    check rule.endsWith("┤")
    check " Preview " in rule
    check screen.row(p.y, p.x, p.x + p.width).strip == "line 0"
    check screen.row(p.y + 2, p.x, p.x + p.width).strip == "line 2"

  test "A file read before is shown again without a read, the oldest dropped":
    let e = newPreviewEditor()
    var paths: seq[string]
    for i in 0 .. PreviewReadsKept:
      paths.add dir / ("f" & $i & ".txt")
      writeFile(paths[^1], "f" & $i & "\n")
    e.openFilePicker(paths)
    e.settlePreview()
    let first = e.pickerPreviewView(e.previewHeight).buffer
    e.typeKeys("<C-n>")
    e.settlePreview()
    e.typeKeys("<C-p>")
    e.settlePreview()
    check e.state.picker.preview.reads.len == 2
    check e.pickerPreviewView(e.previewHeight).buffer == first
    check e.state.picker.preview.reads[0].path == paths[0]
    for _ in 1 .. PreviewReadsKept:
      e.typeKeys("<C-n>")
      e.settlePreview()
    let reads = e.state.picker.preview.reads
    check reads.len == PreviewReadsKept
    check reads[0].path == paths[^1]
    check reads.findRead(paths[0]) < 0
    check reads.findRead(paths[1]) >= 0

  test "Why an item shows nothing is drawn in the preview":
    let e = newPreviewEditor()
    let a = dir / "bin"
    writeFile(a, "a\0b")
    e.openFilePicker([a])
    e.settlePreview()
    let screen = e.frame()
    let p = e.state.pickerScreenLayout(120, 40).preview
    check screen.row(p.y, p.x, p.x + p.width).strip == "A binary file"

  test "A scroll typed before the file is read is kept once it is":
    let e = newPreviewEditor()
    let a = dir / "a.txt"
    writeFile(a, numbered("a", 100))
    e.openFilePicker([a])
    discard e.frame()
    check e.state.picker.preview.reads.len == 0
    check e.handleKeyCombo(ShiftDown)
    check e.state.picker.preview.reads.len == 0
    e.settlePreview()
    check e.pickerPreviewView(e.previewHeight).buffer.getLine(0) == "a 0"
    check e.halfPreview > 0
    check e.pickerPreviewView(e.previewHeight).topLine == e.halfPreview

  test "The list of pickers has no preview":
    let e = newPreviewEditor()
    e.typeKeys(":picker<Enter>")
    check e.state.isPickerOverlay
    check not e.state.picker.previews
    check e.state.pickerScreenLayout(120, 40).preview.height == 0

suite "picker preview: [Picker] preview":
  test "Off, the list takes the room and nothing is read":
    let e = newPreviewEditor()
    e.config.picker.preview = false
    let a = dir / "a.txt"
    writeFile(a, "a\n")
    e.openFilePicker([a])
    check e.state.pickerScreenLayout(120, 40).preview.height == 0
    e.settlePreview()
    check e.state.picker.preview.reads.len == 0
    check e.pickerPreviewView(e.previewHeight).buffer == nil

  test "Off, Shift-Up recalls the history":
    let e = newPreviewEditor()
    e.config.picker.preview = false
    e.state.input.pickerHistory = @["older"]
    e.openFilePicker([dir / "a.txt"])
    check e.handleKeyCombo(ShiftUp)
    check e.state.input.line.text == "older"

  test "Turned on in an open picker, the preview shows":
    let e = newPreviewEditor()
    e.config.picker.preview = false
    let a = dir / "a.txt"
    writeFile(a, "a\n")
    e.openFilePicker([a])
    e.config.picker.preview = true
    check e.state.pickerScreenLayout(120, 40).preview.height > 0
    e.settlePreview()
    check e.pickerPreviewView(e.previewHeight).buffer.getLine(0) == "a"

  test "Turned off and on, a file changed meanwhile is read again":
    let e = newPreviewEditor()
    let a = dir / "a.txt"
    writeFile(a, "first\n")
    e.openFilePicker([a])
    e.settlePreview()
    check e.pickerPreviewView(e.previewHeight).buffer.getLine(0) == "first"
    e.config.picker.preview = false
    e.settlePreview()
    writeFile(a, "second, longer\n")
    e.config.picker.preview = true
    e.settlePreview()
    check e.pickerPreviewView(e.previewHeight).buffer.getLine(0) == "second, longer"

  test "Turned off, the files read are let go":
    let e = newPreviewEditor()
    let a = dir / "a.txt"
    writeFile(a, "a\n")
    e.openFilePicker([a])
    e.settlePreview()
    check e.state.picker.preview.reads.len == 1
    e.config.picker.preview = false
    e.settlePreview()
    check e.state.picker.preview.reads.len == 0

  test "Turned on with no selection, the last file is not shown":
    let e = newPreviewEditor()
    let a = dir / "a.txt"
    writeFile(a, "a\n")
    e.openFilePicker([a])
    e.settlePreview()
    check e.pickerPreviewView(e.previewHeight).buffer.getLine(0) == "a"
    e.config.picker.preview = false
    e.settlePreview()
    e.state.picker.advancePicker("zzz", fuzzy = true)
    check e.state.picker.selectedItemIndex.isNone
    e.config.picker.preview = true
    e.settlePreview()
    check e.pickerPreviewView(e.previewHeight).buffer == nil
    check e.state.picker.preview.reads.len == 0

  test "Turned off and on, the preview starts at the top":
    let e = newPreviewEditor()
    let a = dir / "a.txt"
    writeFile(a, numbered("a", 100))
    e.openFilePicker([a])
    discard e.frame()
    e.settlePreview()
    check e.handleKeyCombo(ShiftDown)
    check e.halfPreview > 0
    check e.pickerPreviewView(e.previewHeight).topLine == e.halfPreview
    e.config.picker.preview = false
    e.settlePreview()
    e.config.picker.preview = true
    e.settlePreview()
    check e.pickerPreviewView(e.previewHeight).topLine == 0

suite "picker preview: layout":
  test "Beside the list on a wide screen":
    let l = pickerLayout(120, 40, 2, preview = true)
    check l.previewBeside
    check l.preview.width > 0
    check l.list.x + l.list.width < l.preview.x
    check l.preview.x + l.preview.width == l.frame.x + l.frame.width - 1
    check l.preview.height == l.frame.height - 2

  test "Under the list on a narrow screen":
    let l = pickerLayout(80, 24, 2, preview = true)
    check not l.previewBeside
    check l.preview.height > 0
    check l.list.y + l.list.height < l.preview.y
    check l.preview.y + l.preview.height == l.frame.y + l.frame.height - 1
    check l.list.width == l.frame.width - 2

  test "Nowhere on a small screen":
    let l = pickerLayout(40, 12, 2, preview = true)
    check l.preview.height == 0
    check l.list.height == l.frame.height - 4

  test "Nowhere without something to preview":
    let l = pickerLayout(120, 40, 2)
    check l.preview.height == 0
    check l.list.width == l.frame.width - 2

proc openGrepPicker(
    e: Editor,
    path: string,
    line, column: int,
    pattern: string,
    fixed = false,
    caseMode = pscSensitive,
) =
  ## A picker over the active window with a hit at `line` and `column` of
  ## `path`, as a search for `pattern` listed it, its preview read.
  let entry = PickerEntry(
    key: "hit",
    display: "hit",
    target:
      PickerTarget(kind: ptkLocation, locPath: path, locLine: line, locColumn: column),
  )
  let spec = PickerSearchSpec(
    root: dir, pattern: pattern, fixed: fixed, caseMode: caseMode, crlf: true
  )
  e.state.enterPickerOverlay(
    PickerSession(
      title: "Grep",
      items: @[entry].toPickerItems,
      previews: true,
      run: PickerRun(kind: prkSearch, spec: spec),
    ),
    "",
    e.activeWindow,
  )
  e.state.picker.advancePicker("", fuzzy = true)
  e.settlePreview()

proc awaitMatches(e: Editor, rect: PickerRect) =
  ## Find the matches of the preview at `rect`, however long it takes.
  e.advancePreviewMatches(rect)
  while e.state.picker.preview.matches.ticket != 0:
    sleep(1)
    e.advancePreviewMatches(rect)

proc holdThread(
    held: ptr Atomic[bool], first, last: int
) {.nimcall, gcsafe, raises: [].} =
  while held[].load:
    sleep(1)

template holdingThread(body: untyped) =
  ## Run `body` with the matching thread kept busy, so no search asked for ends.
  block:
    var held: Atomic[bool]
    held.store(true)
    let holding = pool.startChunks(1, 1, holdThread, addr held)
    check holding.hasWorkers
    try:
      body
    finally:
      held.store(false)
      holding.wait()

proc drawPreview(e: Editor, width, height: int): Buffer =
  result = newBuffer(width, height)
  e.renderPickerPreview(
    result,
    PickerRect(x: 0, y: 0, width: width, height: height),
    e.pickerPreviewView(height),
  )

proc preview(e: Editor, width = 30, height = 5): Buffer =
  ## The preview drawn with its matches found.
  e.awaitMatches(PickerRect(x: 0, y: 0, width: width, height: height))
  e.drawPreview(width, height)

proc lit(screen: Buffer, y: int): string =
  ## The row's symbols in `pickerPreviewMatch`'s background, `.` for others.
  let bg = getThemeStyle(EditorColorPairIndex.pickerPreviewMatch).bg
  for x in 1 ..< screen.area.width:
    let cell = screen[x, y]
    result.add(if cell.style.bg == bg: cell.symbol else: ".")
  result = result.strip(leading = false, chars = {'.'})

suite "picker preview: a search's matches":
  setup:
    createDir(dir)
  teardown:
    removeDir(dir)

  test "Every match in the lines shown, in pickerPreviewMatch's colors":
    let e = newPreviewEditor()
    let a = dir / "a.txt"
    writeFile(a, "foo fooo bar\nbar fo\nnone\n")
    e.openGrepPicker(a, 0, 0, "fo+")
    let screen = e.preview()
    check screen.lit(0) == "foo.fooo"
    check screen.lit(1) == "....fo"
    check screen.lit(2) == ""
    let style = getThemeStyle(EditorColorPairIndex.pickerPreviewMatch)
    check style.bg == getThemeStyle(EditorColorPairIndex.searchResult).bg
    check screen[5, 1].style.fg == style.fg
    # Elsewhere in the hit's line, its own background.
    check screen[4, 0].style.bg ==
      getThemeStyle(EditorColorPairIndex.pickerPreviewLine).bg

  test "Indentation guides stay faint but on the hit's line in 16 colors":
    let (savedMode, savedColors) = (globalColorMode, themeColors)
    defer:
      setColorMode(savedMode)
      setThemeColors(savedColors)
    let e = newPreviewEditor()
    e.config.standard.indentationLines = true
    var colors = themeColors
    colors[EditorColorPairIndex.indentationLine].foreground.rgb = color.rgb("#606060")
    colors[EditorColorPairIndex.pickerPreviewLine].background.rgb = color.rgb("#606060")
    colors[EditorColorPairIndex.pickerPreviewLine].foreground.rgb = color.rgb("#ffffff")
    setColorMode(cmk16color)
    setThemeColors(colors)
    let a = dir / "a.txt"
    writeFile(a, "        foo\n        bar\n")
    e.openGrepPicker(a, 0, 8, "foo")
    let
      screen = e.preview()
      mark = getThemeStyle(EditorColorPairIndex.pickerPreviewLine)
    for y in [0, 1]:
      check screen[1, y].symbol == indentGuideSymbol()
    check screen[1, 0].style.bg == mark.bg
    check isSurelyReadable(screen[1, 0].style.fg, mark.bg, 1.8)
    check screen[1, 1].style.fg == getThemeStyle(EditorColorPairIndex.indentationLine).fg

  test "Text like an indentation guide is readable on the hit's line in 16 colors":
    let (savedMode, savedColors) = (globalColorMode, themeColors)
    defer:
      setColorMode(savedMode)
      setThemeColors(savedColors)
    let e = newPreviewEditor()
    var colors = themeColors
    let grey = color.rgb("#606060")
    colors[EditorColorPairIndex.default].foreground.rgb = grey
    colors[EditorColorPairIndex.default].background.rgb = color.rgb("#000000")
    colors[EditorColorPairIndex.indentationLine].foreground.rgb = grey
    colors[EditorColorPairIndex.pickerPreviewLine].background.rgb = grey
    colors[EditorColorPairIndex.pickerPreviewLine].foreground.rgb = color.rgb("#ffffff")
    setColorMode(cmk16color)
    setThemeColors(colors)
    let a = dir / "a.txt"
    writeFile(a, "foo " & indentGuideSymbol() & " bar\n")
    e.openGrepPicker(a, 0, 0, "foo")
    let
      screen = e.preview()
      mark = getThemeStyle(EditorColorPairIndex.pickerPreviewLine)
    check screen[5, 0].symbol == indentGuideSymbol()
    check screen[5, 0].style.bg == mark.bg
    check screen[5, 0].style.fg != mark.bg

  test "Text of the hit's line keeps its color if the line leaves it readable":
    let (savedMode, savedColors) = (globalColorMode, themeColors)
    defer:
      setColorMode(savedMode)
      setThemeColors(savedColors)
    let e = newPreviewEditor()
    var colors = themeColors
    # Red on white, hard to read on the preview's red but not on the line's green.
    colors[EditorColorPairIndex.default].foreground.rgb = color.rgb("#800000")
    colors[EditorColorPairIndex.default].background.rgb = color.rgb("#ffffff")
    colors[EditorColorPairIndex.pickerPreview].background.rgb = color.rgb("#800000")
    colors[EditorColorPairIndex.pickerPreview].foreground.rgb = color.rgb("#ffffff")
    colors[EditorColorPairIndex.pickerPreviewLine].background.rgb = color.rgb("#00ff00")
    setColorMode(cmk16color)
    setThemeColors(colors)
    let a = dir / "a.txt"
    writeFile(a, "foo bar\nbar\n")
    e.openGrepPicker(a, 0, 0, "foo")
    let
      screen = e.preview()
      red = color.rgb("#800000").toColorValue
    check screen[5, 0].style.bg ==
      getThemeStyle(EditorColorPairIndex.pickerPreviewLine).bg
    check screen[5, 0].style.fg == red
    check screen[1, 1].style.fg != red

  test "An indentation guide shows on the hit's line":
    let (savedMode, savedColors) = (globalColorMode, themeColors)
    defer:
      setColorMode(savedMode)
      setThemeColors(savedColors)
    let e = newPreviewEditor()
    e.state.showIndentationLines = true
    setColorMode(cmk24bit)
    setThemeColors(LightColors)
    let a = dir / "a.nim"
    writeFile(a, "if x:\n    if y:\n        foo\n")
    e.openGrepPicker(a, 2, 8, "foo")
    let
      screen = e.preview()
      mark = getThemeStyle(EditorColorPairIndex.pickerPreviewLine)
    var guides = 0
    for y in 0 ..< screen.area.height:
      for x in 1 ..< screen.area.width:
        let cell = screen[x, y]
        if cell.symbol == indentGuideSymbol() and cell.style.bg == mark.bg:
          inc guides
          check cell.style.fg != indentationLineStyle().fg
          check isSurelyReadable(cell.style.fg, mark.bg, 1.8)
    check guides > 0

  test "`>` for a wide character cut on the hit's line shows":
    let (savedMode, savedColors) = (globalColorMode, themeColors)
    defer:
      setColorMode(savedMode)
      setThemeColors(savedColors)
    let e = newPreviewEditor()
    setColorMode(cmk24bit)
    setThemeColors(LightColors)
    let a = dir / "a.txt"
    # One of the two lengths has a character cut by the edge.
    var cuts = 0
    for lead in ["foo ", "foo  "]:
      writeFile(a, lead & "あ".repeat(100) & "\n")
      e.openGrepPicker(a, 0, 0, "foo")
      let
        screen = e.preview()
        mark = getThemeStyle(EditorColorPairIndex.pickerPreviewLine)
      for x in 0 ..< screen.area.width:
        if screen[x, 0].symbol == ">":
          inc cuts
          check screen[x, 0].style.bg == mark.bg
          check isSurelyReadable(screen[x, 0].style.fg, mark.bg, 1.8)
    check cuts == 1

  test "Guides stay faint on a hit's line the theme does not mark":
    let (savedMode, savedColors) = (globalColorMode, themeColors)
    defer:
      setColorMode(savedMode)
      setThemeColors(savedColors)
    let e = newPreviewEditor()
    e.state.showIndentationLines = true
    setColorMode(cmk24bit)
    var colors = LightColors
    colors[EditorColorPairIndex.pickerPreviewLine].background =
      colors[EditorColorPairIndex.pickerPreview].background
    # Faint enough that a mark would change it.
    colors[EditorColorPairIndex.indentationLine].foreground =
      colors[EditorColorPairIndex.pickerPreview].background
    setThemeColors(colors)
    let a = dir / "a.nim"
    writeFile(a, "if x:\n    foo\n")
    e.openGrepPicker(a, 1, 4, "foo")
    let screen = e.preview()
    var guides = 0
    for y in 0 ..< screen.area.height:
      for x in 0 ..< screen.area.width:
        if screen[x, y].symbol == indentGuideSymbol():
          inc guides
          check screen[x, y].style.fg == indentationLineStyle().fg
    check guides > 0

  test "Smart case and a fixed string, as the search took them":
    let e = newPreviewEditor()
    let a = dir / "a.txt"
    writeFile(a, "foo Foo\naxb a.b\n")
    e.openGrepPicker(a, 0, 4, "Foo", caseMode = pscSmart)
    check e.preview().lit(0) == "....Foo"
    let b = dir / "b.txt"
    writeFile(b, "foo Foo\naxb a.b\n")
    let other = newPreviewEditor()
    other.openGrepPicker(b, 0, 0, "foo", caseMode = pscSmart)
    check other.preview().lit(0) == "foo.Foo"
    let c = dir / "c.txt"
    writeFile(c, "axb a.b\n")
    let fixed = newPreviewEditor()
    fixed.openGrepPicker(c, 0, 4, "a.b", fixed = true)
    check fixed.preview().lit(0) == "....a.b"

  test "An empty match lights nothing":
    let e = newPreviewEditor()
    let a = dir / "a.txt"
    writeFile(a, "abc\nxx\n")
    e.openGrepPicker(a, 0, 0, "x*")
    let screen = e.preview()
    check screen.lit(0) == ""
    check screen.lit(1) == "xx"

  test "A match over a tab or a wide character lights its cells":
    let e = newPreviewEditor()
    e.config.standard.tabStop = 8
    let a = dir / "a.txt"
    writeFile(a, "a\tb あい c\n")
    e.openGrepPicker(a, 0, 0, "\tb あ")
    let screen = e.preview()
    let bg = getThemeStyle(EditorColorPairIndex.pickerPreviewMatch).bg
    # The tab takes cells 1 to 7, "あ" 10 and 11; the row starts at x 1.
    for cell in 1 .. 11:
      check screen[1 + cell, 0].style.bg == bg
    check screen[1, 0].style.bg != bg
    check screen[13, 0].style.bg != bg

  test "A line scrolled sideways lights only the matches on screen":
    let e = newPreviewEditor()
    let a = dir / "a.txt"
    writeFile(a, "target " & "x".repeat(300) & " target y\n")
    e.openGrepPicker(a, 0, 308, "target")
    let screen = e.preview(width = 41)
    check screen.row(0, 1, 41).count("target") == 1
    check screen.lit(0).strip(chars = {'.'}) == "target"

  test "Not the editor's hlsearch, which files still show":
    let e = newPreviewEditor()
    e.state.input.search.hlsearch = true
    e.state.input.search.hlsearchTempDisabled = false
    e.state.input.search.last = SearchSpec(pattern: "bar")
    let a = dir / "a.txt"
    writeFile(a, "foo bar\n")
    e.openGrepPicker(a, 0, 0, "foo")
    check e.preview().lit(0) == "foo"
    let files = newPreviewEditor()
    files.state.input.search.hlsearch = true
    files.state.input.search.hlsearchTempDisabled = false
    files.state.input.search.last = SearchSpec(pattern: "bar")
    files.openFilePicker([a])
    files.settlePreview()
    check files.preview().lit(0) == "....bar"

  test "In a theme whose match has the editor's background, the preview's own":
    let e = newPreviewEditor()
    let a = dir / "a.txt"
    writeFile(a, "none\nfoo bar\n")
    let saved = themeColors
    var colors = saved
    colors[EditorColorPairIndex.pickerPreview] = ColorPair(
      foreground: ThemeColor(rgb: color.rgb("#ffffff")),
      background: ThemeColor(rgb: color.rgb("#00005f")),
    )
    colors[EditorColorPairIndex.pickerPreviewMatch] = ColorPair(
      foreground: ThemeColor(rgb: color.rgb("#ff0000")),
      background: saved[EditorColorPairIndex.default].background,
    )
    setThemeColors(colors)
    defer:
      setThemeColors(saved)
    e.openGrepPicker(a, 0, 0, "foo")
    let screen = e.preview()
    check screen[1, 1].style.fg ==
      getThemeStyle(EditorColorPairIndex.pickerPreviewMatch).fg
    check screen[1, 1].style.bg == getThemeStyle(EditorColorPairIndex.pickerPreview).bg

  test "Not the word under the editor's cursor, for any source":
    let e = newPreviewEditor()
    let a = dir / "a.txt"
    writeFile(a, "foo bar\n")
    e.state.currentWord = "foo"
    e.openGrepPicker(a, 0, 0, "foo")
    check e.preview().lit(0) == "foo"
    let files = newPreviewEditor()
    files.state.currentWord = "foo"
    files.openFilePicker([a])
    files.settlePreview()
    check files.preview()[1, 0].style.bg !=
      getThemeStyle(EditorColorPairIndex.currentWord).bg

  test "The hit after many matches in its line":
    let e = newPreviewEditor()
    let a = dir / "a.txt"
    writeFile(a, "a".repeat(20_000) & " ab\n")
    e.openGrepPicker(a, 0, 20_001, "a")
    check e.preview(width = 41).lit(0).endsWith("a.a")

  test "A match the left edge cuts shows when its rest matches":
    let e = newPreviewEditor()
    let a = dir / "a.txt"
    writeFile(a, "x".repeat(300) & " target\n" & "y".repeat(400) & "\n")
    e.openGrepPicker(a, 0, 301, "target|y+")
    let words = e.preview(width = 41)
    check words.lit(1) == "y".repeat(40)
    let other = newPreviewEditor()
    other.openGrepPicker(a, 0, 301, "target|\\<y+")
    let anchored = other.preview(width = 41)
    check anchored.lit(0).strip(chars = {'.'}) == "target"
    check anchored.lit(1) == "y".repeat(40)

  test "A line scrolled sideways lights the matches of a scan from its start":
    let e = newPreviewEditor()
    let a = dir / "a.txt"
    # The left edge is inside the second line's string of "o"s.
    writeFile(
      a,
      "x".repeat(300) & " \"hit\"\n" & "a=\"" & "o".repeat(290) & "\"; b = \"two\";" &
        "z".repeat(60) & "\n",
    )
    e.openGrepPicker(a, 0, 301, "\"[^\"]*\"")
    let screen = e.preview(width = 41)
    check screen.lit(0).strip(chars = {'.'}) == "\"hit\""
    let row = screen.row(1, 1, 41)
    check row.contains("o\"; b = \"two\";")
    check screen.lit(1) ==
      "o".repeat(row.find('"')) & "\"" & ".".repeat("; b = ".len) & "\"two\""

  test "Once over, the matches found stay, and none of another scan come":
    let text = "\"one\" \"two\" \"three\""
    var finder = newMatchFinder(PickerSearchSpec(pattern: "\"[^\"]*\"")).get
    var looks = 0
    proc never(): bool {.gcsafe, raises: [].} =
      false

    proc atOnce(): bool {.gcsafe, raises: [].} =
      true

    let afterTwo = proc(): bool {.gcsafe, raises: [].} =
      inc looks
      looks == 2
    check finder.spansIn(text, 2, text.len, never) == @[2 ..< 5, 6 ..< 11, 12 ..< 19]
    check finder.spansIn(text, 2, text.len, afterTwo) == @[2 ..< 5, 6 ..< 11]
    # The match looked for then ends left of what shows.
    check finder.spansIn(text, 7, text.len, atOnce).len == 0

  test "The hit of a pattern costly before it":
    let e = newPreviewEditor()
    let a = dir / "a.txt"
    writeFile(a, "a".repeat(17) & "b foo\n")
    e.openGrepPicker(a, 0, 19, "(a+)+$|foo")
    check e.preview(width = 41).lit(0).endsWith(".foo")

  test "A screen slow to search is drawn unlit, and again as its matches come":
    let e = newPreviewEditor()
    let a = dir / "a.txt"
    # Each match is looked for to the line's end.
    writeFile(a, "a".repeat(100_000) & "\nb a\n")
    e.openGrepPicker(a, 0, 0, "a.*b|a")
    let rect = PickerRect(x: 0, y: 0, width: 41, height: 1)
    holdingThread:
      e.advancePreviewMatches(rect)
      check e.state.picker.preview.matches.ticket != 0
      check e.drawPreview(41, 1).lit(0) == ""
    e.state.redraw.reasons = {}
    e.awaitMatches(rect)
    check rrPicker in e.state.redraw.reasons
    check e.drawPreview(41, 1).lit(0) == "a".repeat(40)

  test "A screen scrolled on from lights nothing of the one before":
    let e = newPreviewEditor()
    let a = dir / "a.txt"
    writeFile(a, "a".repeat(100_000) & "\nb a\n")
    e.openGrepPicker(a, 0, 0, "a.*b|a")
    let rect = PickerRect(x: 0, y: 0, width: 41, height: 1)
    holdingThread:
      e.advancePreviewMatches(rect)
      let before = e.state.picker.preview.matches.ticket
      check before.previewMatchesAsked
      e.scrollPickerPreview(1, getMonoTime(), 1)
      check e.drawPreview(41, 1).lit(0) == ""
      e.advancePreviewMatches(rect)
      check not before.previewMatchesAsked
    e.awaitMatches(rect)
    check e.drawPreview(41, 1).lit(0) == "..a"

  test "Closing the picker stops the search, and a resume asks again":
    let e = newPreviewEditor()
    let a = dir / "a.txt"
    writeFile(a, "a".repeat(100_000) & "\n")
    e.openGrepPicker(a, 0, 0, "a.*b|a")
    let rect = PickerRect(x: 0, y: 0, width: 41, height: 1)
    let session = e.state.picker
    holdingThread:
      e.advancePreviewMatches(rect)
      let before = session.preview.matches.ticket
      check before.previewMatchesAsked
      e.state.exitOverlay(okPicker)
      check not before.previewMatchesAsked
    e.state.enterPickerOverlay(session, "", e.activeWindow)
    e.state.picker.advancePicker("", fuzzy = true)
    e.settlePreview()
    e.awaitMatches(rect)
    check e.drawPreview(41, 1).lit(0) == "a".repeat(40)

  test "A stopped search is let go of by a frame after it ended, picker or not":
    let e = newPreviewEditor()
    var held: Atomic[bool]
    held.store(true)
    privateAccess(MatchJob)
    let j = create(MatchJob)
    j.run = pool.startChunks(1, 1, holdThread, addr held)
    left[].add j
    discard e.frame()
    check stoppedMatchesAtWork()
    held.store(false)
    j.run.wait()
    discard e.frame()
    check left[].len == 0

  test "With no thread to search on, nothing is lit until one is to be had":
    let e = newPreviewEditor()
    let a = dir / "a.txt"
    writeFile(a, "foo\nfoo\n")
    e.openGrepPicker(a, 0, 0, "foo")
    let made = pool
    pool = newChunkPool(0)
    try:
      check e.preview().lit(0) == ""
    finally:
      pool = made
    e.scrollPickerPreview(1, getMonoTime(), 5)
    check e.preview().lit(0) == "foo"

  test "A screen that got no thread is searched later with nothing moved":
    let e = newPreviewEditor()
    let a = dir / "a.txt"
    writeFile(a, "foo\n")
    e.openGrepPicker(a, 0, 0, "foo")
    let rect = PickerRect(x: 0, y: 0, width: 41, height: 1)
    let made = pool
    pool = newChunkPool(0)
    try:
      e.advancePreviewMatches(rect)
    finally:
      pool = made
    template matches(): untyped =
      e.state.picker.preview.matches

    check matches.askAgainAt.isSome
    # Not at each frame.
    matches.askAgainAt = some(getMonoTime() + initDuration(minutes = 5))
    e.advancePreviewMatches(rect)
    check matches.ticket == 0
    check matches.rows.len == 0
    matches.askAgainAt = some(getMonoTime())
    e.awaitMatches(rect)
    check matches.askAgainAt.isNone
    check e.drawPreview(41, 1).lit(0) == "foo"

  test "Matches are not waited for while input waits or with the frame's time spent":
    let e = newPreviewEditor()
    let a = dir / "a.txt"
    writeFile(a, "foo\nfoo\n")
    e.openGrepPicker(a, 0, 0, "foo")
    let rect = PickerRect(x: 0, y: 0, width: 41, height: 1)
    var looked = 0
    e.inputArrived = proc(): bool {.closure, gcsafe, raises: [].} =
      inc looked
      true
    holdingThread:
      # Returns before it looks for input.
      e.advancePreviewMatches(rect, getMonoTime())
      check looked == 0
      check e.state.picker.preview.matches.ticket != 0
    e.awaitMatches(rect)
    e.scrollPickerPreview(1, getMonoTime(), 1)
    looked = 0
    holdingThread:
      e.advancePreviewMatches(rect, getMonoTime() + initDuration(minutes = 5))
      check looked == 1
      check e.state.picker.preview.matches.ticket != 0
    e.awaitMatches(rect)
    check e.drawPreview(41, 1).lit(0) == "foo"

  test "A listed hit past the steps of a scan from the line's start is lit":
    let e = newPreviewEditor()
    let a = dir / "a.txt"
    let before = ("a".repeat(20) & "b ").repeat(2)
    writeFile(a, before & "foo a foo\n")
    proc never(): bool {.gcsafe, raises: [].} =
      false

    var finder = newMatchFinder(PickerSearchSpec(pattern: "(a+)+$|foo")).get
    # The search had more steps, from the lines before.
    check finder.spansIn(before & "foo", 0, before.len + 3, never).len == 0
    e.openGrepPicker(a, 0, before.len, "(a+)+$|foo")
    privateAccess(MatchJob)
    holdingThread:
      e.advancePreviewMatches(PickerRect(x: 0, y: 0, width: 80, height: 5))
      # The limit of steps is to end the first scan, not that of time.
      current.timeLimit = initDuration(minutes = 5)
    check e.preview(width = 80).lit(0).strip(chars = {'.'}) == "foo...foo"

  test "A whole frame lights the matches":
    let e = newPreviewEditor()
    let a = dir / "a.txt"
    writeFile(a, "needle\n")
    e.openGrepPicker(a, 0, 0, "needle")
    discard e.frame()
    let rect = e.state.pickerScreenLayout(120, 40).preview
    e.awaitMatches(rect)
    let screen = e.frame()
    check screen[rect.x + 1, rect.y].symbol == "n"
    check screen[rect.x + 1, rect.y].style.bg ==
      getThemeStyle(EditorColorPairIndex.pickerPreviewMatch).bg

  test "A greedy match in a line of more bytes than the least limit has steps":
    let e = newPreviewEditor()
    let a = dir / "a.txt"
    writeFile(a, "foo bar" & "x".repeat(200_000) & "\n")
    e.openGrepPicker(a, 0, 0, "foo.*bar")
    check e.preview(width = 41).lit(0) == "foo bar"

  test "The matches are found again only as what is shown changes":
    let e = newPreviewEditor()
    let a = dir / "a.txt"
    writeFile(a, "foo\nbar foo\n" & numbered("line", 10))
    e.openGrepPicker(a, 0, 0, "foo")
    check e.preview().lit(0) == "foo"
    # Emptied, they stay so while nothing changes.
    for row in e.state.picker.preview.matches.rows.mitems:
      row.setLen(0)
    check e.preview().lit(0) == ""
    e.scrollPickerPreview(1, getMonoTime(), 5)
    check e.preview().lit(0) == "....foo"
    e.state.picker.run =
      PickerRun(kind: prkSearch, spec: PickerSearchSpec(pattern: "bar"))
    check e.preview().lit(0) == "bar"
    let shown = e.pickerPreviewView(5).buffer
    check shown.insertText(BufferPosition(line: 1, column: 0), "x").isOk
    check e.preview().lit(0) == ".bar"

  test "A match on a color code or trailing spaces has the match's colors":
    let e = newPreviewEditor()
    e.config.highlight.colorCodeHighlight = true
    e.config.highlight.trailingSpaces = true
    let a = dir / "a.txt"
    writeFile(a, "#ff0000 #00ff00  \n")
    e.openGrepPicker(a, 0, 0, "#ff0000| +$")
    let screen = e.preview()
    let match = getThemeStyle(EditorColorPairIndex.pickerPreviewMatch)
    for x in [1, 7, 16, 17]:
      check screen[x, 0].style.bg == match.bg
    # One that is no match keeps its own.
    check screen[9, 0].style.bg notin
      [match.bg, getThemeStyle(EditorColorPairIndex.pickerPreviewLine).bg]

  test "Not a language server's uses of the word under the editor's cursor":
    let e = newPreviewEditor()
    let a = dir / "a.txt"
    writeFile(a, "foo bar\n")
    e.openFilePicker([a])
    e.settlePreview()
    let plain = e.preview()[1, 0].style
    e.state.lspCache.documentHighlightCache = DocumentHighlightCache(
      isValid: true,
      bufferId: e.pickerPreviewView(5).buffer.id,
      itemsByLine:
        {0: @[DocumentHighlightItem(startColumn: 0, endColumn: 3, kind: 1)]}.toTable,
    )
    check e.preview()[1, 0].style == plain

  test "A line too costly to search keeps the matches before, as do the others":
    let e = newPreviewEditor()
    let a = dir / "a.txt"
    let costly = "foo " & "a".repeat(25) & "b"
    writeFile(a, "foo\n" & costly & "\n")
    e.openGrepPicker(a, 0, 0, "foo|(a+)+$")
    let screen = e.preview(width = 41)
    check screen.lit(0) == "foo"
    check screen.lit(1) == "foo"
    # With no limit of time, the one of steps ends it, for that line only.
    proc never(): bool {.gcsafe, raises: [].} =
      false

    var finder = newMatchFinder(PickerSearchSpec(pattern: "foo|(a+)+$")).get
    for text in [costly, "foo"]:
      check finder.spansIn(text, 0, text.len, never) == @[0 ..< 3]

  test "The items' search, not one typed since":
    let e = newPreviewEditor()
    let a = dir / "a.txt"
    writeFile(a, "foo bar\n")
    e.openGrepPicker(a, 0, 0, "foo")
    e.state.picker.live = PickerLive(
      next: PickerRun(kind: prkSearch, spec: PickerSearchSpec(pattern: "bar"))
    )
    check e.preview().lit(0) == "foo"

  test "No search yet, or one in error, lights nothing":
    let e = newPreviewEditor()
    e.state.input.search.hlsearch = true
    e.state.input.search.hlsearchTempDisabled = false
    e.state.input.search.last = SearchSpec(pattern: "bar")
    let a = dir / "a.txt"
    writeFile(a, "foo (bar\n")
    e.openGrepPicker(a, 0, 0, "(")
    template unlit(): bool =
      let screen = e.preview()
      screen.lit(0) == "" and
        screen[6, 0].style.bg != getThemeStyle(EditorColorPairIndex.searchResult).bg

    check unlit()
    e.state.picker.live = PickerLive()
    e.state.picker.run = nil
    check unlit()
