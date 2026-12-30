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
  std/[unittest, options, sequtils, strutils, monotimes, times, json, os, sets, random]

import pkg/celina

import ../src/moepkg/[buffer, completion, unicode_utils, color, popup_render]
import ../src/moepkg/syntax/tokenizer
import ../src/moepkg/types/popup_size
import ../src/moepkg/lsp/protocol/types as lspTypes

proc fitThreeRows(mgr: CompletionManager) =
  ## The fit of a frame whose menu shows three entries.
  mgr.fitCompletionMenu(
    PopupLimits(own: PopupSizes(maxHeight: cellSize(3))),
    0,
    0,
    initScreen(80, 40, 2),
    showBorder = true,
  )

proc fitted(
    lines: seq[string],
    menu: PopupPosition,
    width, height: int,
    selectedRow = 0,
    cursorY = -1,
    gap = CursorGap(),
    scrollOffset = 0,
): DocPanel =
  ## A shown documentation panel with `lines`, laid out by `menu`.
  result = DocPanel(lines: lines, scrollOffset: scrollOffset, visible: true)
  result.fitDocPanel(menu, initScreen(width, height, 2), selectedRow, cursorY, gap)

suite "Completion - extractWords":
  test "Extract words from simple line":
    let words = extractWords("hello world foo")
    check words == @["hello", "world", "foo"]

  test "Extract words with underscores":
    let words = extractWords("my_var another_name")
    check words == @["my_var", "another_name"]

  test "Extract words with numbers":
    let words = extractWords("var1 test123 foo99bar")
    check words == @["var1", "test123", "foo99bar"]

  test "Extract words ignores short words":
    let words = extractWords("a b c hello d")
    check words == @["hello"]

  test "Extract words with punctuation":
    let words = extractWords("hello, world! foo.bar")
    check words == @["hello", "world", "foo", "bar"]

  test "Extract words from empty line":
    let words = extractWords("")
    check words.len == 0

  test "Extract words preserves word at end":
    let words = extractWords("one two three")
    check words == @["one", "two", "three"]

suite "Completion - extractWordAtPosition":
  test "Extract word at start":
    let word = extractWordAtPosition("hello world", 0)
    check word == "hello"

  test "Extract word in middle":
    let word = extractWordAtPosition("hello world", 3)
    check word == "hello"

  test "Extract word at boundary":
    let word = extractWordAtPosition("hello world", 5)
    check word == "hello"

  test "Extract second word":
    let word = extractWordAtPosition("hello world", 7)
    check word == "world"

  test "Extract from empty line":
    let word = extractWordAtPosition("", 0)
    check word == ""

  test "Extract with underscore":
    let word = extractWordAtPosition("my_variable = 5", 5)
    check word == "my_variable"

suite "Completion - extractPrefixBeforeCursor":
  test "Extract prefix at word end":
    let prefix = extractPrefixBeforeCursor("hello world", 5)
    check prefix == "hello"

  test "Extract partial prefix":
    let prefix = extractPrefixBeforeCursor("hello world", 3)
    check prefix == "hel"

  test "Extract prefix after space":
    let prefix = extractPrefixBeforeCursor("hello world", 8)
    check prefix == "wo"

  test "Extract empty prefix at start":
    let prefix = extractPrefixBeforeCursor("hello", 0)
    check prefix == ""

  test "Extract empty prefix after space":
    let prefix = extractPrefixBeforeCursor("hello ", 6)
    check prefix == ""

  test "Extract from empty line":
    let prefix = extractPrefixBeforeCursor("", 0)
    check prefix == ""

suite "Completion - word extraction by column":
  # Columns count characters, so a wide character before the cursor is one
  # column however many bytes it takes.
  test "Words with wide characters":
    check extractWordAtPosition("aé日 xyz", 1) == "aé日"
    check extractWordAtPosition("aé日 xyz", 3) == "aé日"
    check extractWordAtPosition("aé日 xyz", 5) == "xyz"
    check extractPrefixBeforeCursor("aé日 xyz", 3) == "aé日"
    check extractPrefixBeforeCursor("aé日 xyz", 6) == "xy"
    check extractPathPrefixBeforeCursor("é /日/x", 6) == "/日/x"

  test "A column at the end of the line":
    check extractWordAtPosition("日本", 2) == "日本"
    check extractPrefixBeforeCursor("日本", 2) == "日本"
    check extractPathPrefixBeforeCursor("/日", 2) == "/日"

  test "A column past the end of the line":
    check extractWordAtPosition("日本", 3) == ""
    check extractPrefixBeforeCursor("日本", 3) == ""
    check extractPathPrefixBeforeCursor("/日", 3) == ""

  test "Words are cut at wide characters that are not word characters":
    check extractWords("ab、cd。ef") == @["ab", "cd", "ef"]
    check extractWords("日本語") == @["日本語"]

suite "Completion - CompletionManager":
  test "newCompletionManager creates idle manager":
    let mgr = newCompletionManager()
    check mgr.state == csIdle
    check mgr.menu.entries.len == 0
    check mgr.menu.selectedIndex == 0
    check mgr.isActive == false

  test "selectNext cycles through entries":
    let mgr = newCompletionManager()
    mgr.menu.entries = @[
      CompletionEntry(word: "apple", matchScore: 100, source: csBuffer),
      CompletionEntry(word: "banana", matchScore: 90, source: csBuffer),
      CompletionEntry(word: "cherry", matchScore: 80, source: csBuffer),
    ]

    check mgr.menu.selectedIndex == 0
    mgr.selectNext()
    check mgr.menu.selectedIndex == 1
    mgr.selectNext()
    check mgr.menu.selectedIndex == 2
    mgr.selectNext()
    check mgr.menu.selectedIndex == 0 # Wrap around

  test "selectPrevious cycles through entries":
    let mgr = newCompletionManager()
    mgr.menu.entries = @[
      CompletionEntry(word: "apple", matchScore: 100, source: csBuffer),
      CompletionEntry(word: "banana", matchScore: 90, source: csBuffer),
      CompletionEntry(word: "cherry", matchScore: 80, source: csBuffer),
    ]

    check mgr.menu.selectedIndex == 0
    mgr.selectPrevious()
    check mgr.menu.selectedIndex == 2 # Wrap to end
    mgr.selectPrevious()
    check mgr.menu.selectedIndex == 1
    mgr.selectPrevious()
    check mgr.menu.selectedIndex == 0

  test "getSelectedWord returns correct word":
    let mgr = newCompletionManager()
    mgr.menu.entries = @[
      CompletionEntry(word: "apple", matchScore: 100, source: csBuffer),
      CompletionEntry(word: "banana", matchScore: 90, source: csBuffer),
    ]

    check mgr.getSelectedWord() == "apple"
    mgr.selectNext()
    check mgr.getSelectedWord() == "banana"

  test "getSelectedWord returns empty for empty menu":
    let mgr = newCompletionManager()
    check mgr.getSelectedWord() == ""

  test "cancelCompletion resets state":
    let mgr = newCompletionManager()
    mgr.state = csActive
    mgr.menu.entries =
      @[CompletionEntry(word: "test", matchScore: 100, source: csBuffer)]
    mgr.menu.selectedIndex = 5
    mgr.menu.prefix = "tes"

    mgr.cancelCompletion()

    check mgr.state == csIdle
    check mgr.menu.entries.len == 0
    check mgr.menu.selectedIndex == 0
    check mgr.menu.prefix == ""

suite "Completion - collectBufferWords":
  test "Collect words from buffer":
    let buf = newTextBuffer()
    discard
      buf.insertText(BufferPosition(line: 0, column: 0), "hello world\nfoo bar baz")

    # Position at "baz" excludes only "baz"
    let words = collectBufferWords(buf, BufferPosition(line: 1, column: 8))

    check "hello" in words
    check "world" in words
    check "foo" in words
    check "bar" in words
    check "baz" notin words # Excluded (cursor position)

  test "Excludes word at cursor position":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world")

    let words = collectBufferWords(buf, BufferPosition(line: 0, column: 3))

    check "hello" notin words # Excluded
    check "world" in words

  test "Returns unique words":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world hello foo")

    let words = collectBufferWords(buf, BufferPosition(line: 0, column: 100))

    # Deduplicated; order is unspecified (callers rank by match score).
    check words.len == 3
    check "hello" in words
    check "world" in words
    check "foo" in words

suite "Completion - word cache invalidation":
  # The buffer-word scan is cached against each source buffer's monotonic
  # contentVersion. These guard the cases a changeSeq-based key would miss:
  # undo+re-edit and reload both reuse old changeSeq values for new content.

  test "Empty-prefix completion lists words alphabetically":
    let mgr = newCompletionManager()
    let buf = newTextBuffer()
    discard
      buf.insertText(BufferPosition(line: 0, column: 0), "delta alpha charlie bravo\n")

    # Cursor on the empty trailing line -> empty prefix -> every word offered.
    mgr.triggerCompletion(buf, 1, 0)

    check mgr.menu.prefix == ""
    var words: seq[string] = @[]
    for e in mgr.menu.entries:
      words.add(e.word)
    check words == @["alpha", "bravo", "charlie", "delta"]

  test "Undo then a new edit does not serve stale cached words":
    let mgr = newCompletionManager()
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "alpha\n")

    mgr.triggerCompletion(buf, 1, 0)
    check "alpha" in mgr.allWords
    let cachedSeq = buf.changeSeq

    # Roll the edit back, then make a different edit. insertText of an equal-shape
    # string from the same start lands changeSeq on the cached value (the ABA a
    # changeSeq key cannot tell apart); contentVersion still advances.
    discard buf.undo(100)
    discard buf.insertText(BufferPosition(line: 0, column: 0), "gamma\n")
    check buf.changeSeq == cachedSeq # same changeSeq, different content

    mgr.triggerCompletion(buf, 1, 0)
    check "gamma" in mgr.allWords
    check "alpha" notin mgr.allWords

  test "Reloading a file does not serve stale cached words":
    let mgr = newCompletionManager()
    let path = getTempDir() / "moe_test_completion_reload.txt"
    writeFile(path, "alpha beta\n")
    defer:
      removeFile(path)

    let buf = newTextBuffer()
    check buf.loadFile(path).isOk
    let seqAfterLoad = buf.changeSeq
    mgr.triggerCompletion(buf, 1, 0)
    check "alpha" in mgr.allWords

    # Replace the file and reload into the SAME buffer: loadFile resets changeSeq
    # back to its post-load value, so a changeSeq key would collide.
    writeFile(path, "gamma delta\n")
    check buf.reloadFile().isOk
    check buf.changeSeq == seqAfterLoad # both loads reset changeSeq identically

    mgr.triggerCompletion(buf, 1, 0)
    check "gamma" in mgr.allWords
    check "alpha" notin mgr.allWords

  test "Editing an other-buffer is reflected on the next trigger":
    let mgr = newCompletionManager()
    let active = newTextBuffer()
    discard active.insertText(BufferPosition(line: 0, column: 0), "mainword\n")
    let other = newTextBuffer()
    discard other.insertText(BufferPosition(line: 0, column: 0), "firstother")
    mgr.otherBuffers = @[other]

    mgr.triggerCompletion(active, 1, 0)
    check "firstother" in mgr.allWords
    check "secondother" notin mgr.allWords

    discard other.insertText(BufferPosition(line: 0, column: 10), " secondother")
    mgr.triggerCompletion(active, 1, 0)
    check "secondother" in mgr.allWords

  test "Same buffer in two windows is scanned once":
    let mgr = newCompletionManager()
    let active = newTextBuffer()
    discard active.insertText(BufferPosition(line: 0, column: 0), "mainword\n")
    let other = newTextBuffer()
    discard other.insertText(BufferPosition(line: 0, column: 0), "otherword")
    # The same buffer object listed twice (split windows) must not break the scan.
    mgr.otherBuffers = @[other, other]

    mgr.triggerCompletion(active, 1, 0)
    check "otherword" in mgr.allWords
    check "mainword" in mgr.allWords

suite "Completion - counting the words each change makes":
  # A buffer's words are counted once, then follow each change made to it
  # from the change's record; only text that moved some other way (undo,
  # edits that keep no undo, reload) is read whole again.

  proc typeAt(buf: TextBuffer, line, col: int, text: string) =
    discard buf.insertText(BufferPosition(line: line, column: col), text)

  proc follow(mgr: CompletionManager, buf: TextBuffer) =
    ## Hand the changes made to `buf` to `mgr`, as the editor does for every
    ## buffer it registers.
    buf.setChangeMadeHook(
      proc(b: TextBuffer, change: BufferChange) =
        mgr.followWords(b, change)
    )

  proc counting(text: string, backend = GapBuffer): (CompletionManager, TextBuffer) =
    let mgr = newCompletionManager()
    let buf = newTextBuffer(backend = backend)
    mgr.follow(buf)
    buf.typeAt(0, 0, text)
    mgr.triggerCompletion(buf, 0, 0)
    (mgr, buf)

  proc offersAsScanned(mgr: CompletionManager, buf: TextBuffer): bool =
    ## The words offered at the start of the buffer are those a scan finds.
    mgr.triggerCompletion(buf, 0, 0)
    let scanned = collectBufferWords(buf, BufferPosition(line: 0, column: 0))
    result = mgr.allWords.toHashSet == scanned.toHashSet
    if not result:
      checkpoint "text: " & buf.lines.toSeq.join("\\n").escape
      checkpoint "offered: " & $mgr.allWords.toHashSet
      checkpoint "scanned: " & $scanned.toHashSet

  test "A typed word is offered and the half-typed one is not":
    let (mgr, buf) = counting("alpha\n")
    for i, c in "gamma de":
      buf.typeAt(1, i, $c)
      mgr.triggerCompletion(buf, 1, i + 1)
    check "gamma" in mgr.allWords
    check "gam" notin mgr.allWords
    check "de" notin mgr.allWords # the word under the cursor
    check mgr.wordScans == 1 # only the first trigger read the buffer

  test "A word deleted again is not offered":
    let (mgr, buf) = counting("alpha\n")
    buf.typeAt(1, 0, "recieve ")
    mgr.triggerCompletion(buf, 1, 8)
    check "recieve" in mgr.allWords
    for col in countdown(7, 0):
      check buf.deleteChar(BufferPosition(line: 1, column: col)).isOk
    buf.typeAt(1, 0, "receive x")
    mgr.triggerCompletion(buf, 1, 9)
    check "receive" in mgr.allWords
    check "recieve" notin mgr.allWords
    check mgr.wordScans == 1

  test "A word that is still elsewhere stays when one of it goes":
    let (mgr, buf) = counting("alpha\nalpha\n")
    check buf.replaceLine(1, "").isOk
    mgr.triggerCompletion(buf, 2, 0)
    check "alpha" in mgr.allWords

  test "Typing in front of a word splits it":
    let (mgr, buf) = counting("world\n")
    for i, c in "hello ":
      buf.typeAt(0, i, $c)
    mgr.triggerCompletion(buf, 1, 0)
    check "hello" in mgr.allWords
    check "world" in mgr.allWords
    check "helloworld" notin mgr.allWords
    check "hworld" notin mgr.allWords

  test "Breaking and joining lines":
    let (mgr, buf) = counting("foobar\n")
    check buf.splitLine(BufferPosition(line: 0, column: 3)).isOk
    mgr.triggerCompletion(buf, 2, 0)
    check "foo" in mgr.allWords
    check "bar" in mgr.allWords
    check "foobar" notin mgr.allWords

    check buf.joinWithNextLine(0).isOk
    mgr.triggerCompletion(buf, 1, 0)
    check "foobar" in mgr.allWords
    check "foo" notin mgr.allWords
    check mgr.wordScans == 1

  test "A paste of several lines is counted":
    let (mgr, buf) = counting("alpha\n")
    buf.typeAt(1, 0, "one two\nthree\nfour")
    mgr.triggerCompletion(buf, 0, 0)
    for word in ["one", "two", "three", "four"]:
      check word in mgr.allWords
    check mgr.wordScans == 1

  test "An edit far from the cursor is counted":
    let (mgr, buf) = counting("alpha\nbeta\ngamma\ndelta\nomega\n")
    # An auto-import at the top, as a completion's additionalTextEdits.
    check buf.replaceLine(0, "zeta").isOk
    buf.typeAt(4, 5, "s")
    mgr.triggerCompletion(buf, 5, 0)
    check "zeta" in mgr.allWords
    check "alpha" notin mgr.allWords
    check "omegas" in mgr.allWords
    check "omega" notin mgr.allWords
    check mgr.wordScans == 1

  test "Raw bytes that decode differently after the edit":
    # A lone \xC3 before a space; once the space and X go it joins \xA9.
    let (mgr, buf) = counting("abc\xC3 X\xA9def\n")
    for _ in 0 ..< 2:
      check buf.deleteChar(BufferPosition(line: 0, column: 4)).isOk
    mgr.triggerCompletion(buf, 1, 0)
    check buf.getLine(0) == "abc\xC3\xA9def"
    check "abc" notin mgr.allWords
    check "def" notin mgr.allWords
    check "abc\xC3\xA9def" in mgr.allWords
    check mgr.wordScans == 1

  test "An undo reads the buffer again":
    let (mgr, buf) = counting("alpha\n")
    check buf.replaceLine(0, "omega").isOk
    check mgr.offersAsScanned(buf)
    check buf.undo().isOk
    check mgr.offersAsScanned(buf)
    mgr.triggerCompletion(buf, 1, 0)
    check "alpha" in mgr.allWords
    check "omega" notin mgr.allWords
    check mgr.wordScans == 2

  test "An edit that keeps no undo reads the buffer again":
    let (mgr, buf) = counting("alpha\n")
    discard buf.replaceLinesNoUndo(0, 1, ["omega"])
    check mgr.offersAsScanned(buf)
    mgr.triggerCompletion(buf, 1, 0)
    check "omega" in mgr.allWords
    check mgr.wordScans == 2

  test "A word too long to find the edges of reads the buffer again":
    let long = repeat('x', 200_000)
    let (mgr, buf) = counting(long & "\n")
    buf.typeAt(0, 100_000, "y")
    check not mgr.keepsWordsOf(buf.id)
    check mgr.offersAsScanned(buf)
    check mgr.wordScans == 2

  test "Following stops once it reads more than reading the buffer did":
    let (mgr, buf) = counting("alpha\n")
    let row = repeat("word ", 2_000)
    for _ in 0 ..< 10:
      check buf.insert(1, row).isOk
    check not mgr.keepsWordsOf(buf.id)
    check mgr.offersAsScanned(buf)
    check mgr.wordScans == 2

  test "Using the counts lets following go on":
    let (mgr, buf) = counting("alpha\n")
    let row = repeat("word ", 2_000)
    for _ in 0 ..< 10:
      check buf.insert(1, row).isOk
      mgr.triggerCompletion(buf, 0, 0)
    check mgr.keepsWordsOf(buf.id)
    check mgr.offersAsScanned(buf)
    check mgr.wordScans == 1

  test "Words several buffers have are offered once":
    let (mgr, buf) = counting("alpha shared\n")
    var others: seq[TextBuffer]
    for text in ["beta shared\n", "gamma shared beta\n"]:
      let other = newTextBuffer()
      other.typeAt(0, 0, text)
      others.add(other)
    mgr.otherBuffers = others
    mgr.triggerCompletion(buf, 1, 0)
    check mgr.allWords.filterIt(it == "shared").len == 1
    check mgr.allWords.filterIt(it == "beta").len == 1
    for word in ["alpha", "gamma"]:
      check word in mgr.allWords

  test "An edit in another buffer is counted":
    let (mgr, buf) = counting("alpha\n")
    let other = newTextBuffer()
    mgr.follow(other)
    other.typeAt(0, 0, "beta\n")
    mgr.otherBuffers = @[other]
    mgr.triggerCompletion(buf, 0, 0)
    check other.replaceLine(0, "gamma").isOk
    mgr.triggerCompletion(buf, 0, 0)
    check "gamma" in mgr.allWords
    check "beta" notin mgr.allWords
    check mgr.wordScans == 2 # each buffer once

  test "Random edits keep the words a scan finds":
    const Pieces = ["ab", "cd", " ", "\n", "_x", "\xC3", "\xA9", "é", "-", "ef"]
    proc piece(r: var Rand, n: int, newlines = true): string =
      for _ in 0 ..< r.rand(1 .. n):
        let p = Pieces[r.rand(Pieces.high)]
        if newlines or p != "\n":
          result.add p

    for backend in BufferBackend:
      var r = initRand(3517)
      let (mgr, buf) = counting("alpha beta\ngamma\n", backend)
      for step in 0 ..< 300:
        let
          line = r.rand(buf.len - 1)
          chars = buf.getLine(line).charLen
          col = r.rand(chars)
          at = BufferPosition(line: line, column: col)
        case r.rand(8)
        of 0, 1:
          buf.typeAt(line, col, r.piece(4))
        of 2:
          discard buf.deleteChar(at)
        of 3:
          let endLine = min(buf.len - 1, line + r.rand(1))
          let endCol = r.rand(buf.getLine(endLine).charLen)
          discard buf.deleteRange(at, BufferPosition(line: endLine, column: endCol))
        of 4:
          discard buf.replaceLine(line, r.piece(3, newlines = false))
        of 5:
          discard buf.insert(r.rand(buf.len), r.piece(3, newlines = false))
        of 6:
          if buf.len > 1:
            discard buf.deleteLine(line)
        of 7:
          let delete = r.rand(min(2, buf.len - line))
          discard buf.replaceLines(
            line, delete, [r.piece(2, newlines = false), r.piece(2, newlines = false)]
          )
        else:
          if col == chars and line < buf.len - 1:
            discard buf.joinWithNextLine(line)
          else:
            discard buf.splitLine(at)
        if r.rand(2) == 0:
          check mgr.offersAsScanned(buf)
      check mgr.offersAsScanned(buf)
      # Every change was counted from its record.
      check mgr.wordScans == 1

suite "Completion - triggerCompletion":
  test "Trigger completion with prefix":
    let mgr = newCompletionManager()
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello hel")

    mgr.triggerCompletion(buf, 0, 9)

    check mgr.state == csActive
    check mgr.menu.prefix == "hel"
    check mgr.menu.entries.len > 0

  test "Trigger completion without matches stays idle":
    let mgr = newCompletionManager()
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "abc def")

    mgr.triggerCompletion(buf, 0, 3)

    # No matches for "abc" against other words
    check mgr.state == csIdle or mgr.menu.entries.len == 0

suite "Completion - calculatePopupPosition":
  test "Popup below cursor":
    let entries = @[CompletionEntry(word: "test", matchScore: 100, source: csBuffer)]
    let pos = calculatePopupPosition(10, 5, 80, 24, entries)

    check pos.y == 6 # Below cursor
    check pos.x == 10

  test "Popup adjusts for right edge":
    let entries = @[CompletionEntry(word: "test", matchScore: 100, source: csBuffer)]
    let pos = calculatePopupPosition(75, 5, 80, 24, entries)

    check pos.x < 75 # Adjusted to fit

  test "Popup goes above if no space below":
    let entries = @[CompletionEntry(word: "test", matchScore: 100, source: csBuffer)]
    let pos = calculatePopupPosition(10, 20, 80, 24, entries)

    check pos.y < 20 # Above cursor

  test "Grown bottom reserve flips the popup above the cursor":
    let entries = @[CompletionEntry(word: "test", matchScore: 100, source: csBuffer)]
    # Cursor at y=15: fits below with the steady reserve (2) ...
    let steady = calculatePopupPosition(10, 15, 80, 24, entries)
    check steady.y == 16
    # ... but a grown bottom area (e.g. 5-line message + status + padding)
    # leaves no room below, so the popup must flip above the cursor
    let grown = calculatePopupPosition(10, 15, 80, 24, entries, bottomReserve = 7)
    check grown.y < 15

suite "Completion - calculateMaxWordWidth":
  test "Calculate max width":
    let entries = @[
      CompletionEntry(word: "short", matchScore: 100, source: csBuffer),
      CompletionEntry(word: "verylongword", matchScore: 90, source: csBuffer),
      CompletionEntry(word: "medium", matchScore: 80, source: csBuffer),
    ]

    let width = calculateMaxWordWidth(entries)
    check width == 12 # "verylongword".len

  test "Empty entries returns zero":
    let entries: seq[CompletionEntry] = @[]
    let width = calculateMaxWordWidth(entries)
    check width == 0

suite "Completion - LSP support":
  test "setLspRequestPending records the request":
    let mgr = newCompletionManager()
    mgr.setLspRequestPending(42, BufferId(1))

    check mgr.isPendingLsp == true
    check mgr.getLspRequestId().get() == 42
    check mgr.lspRequestBufferId == BufferId(1)

  test "Forgetting a request tells the server, answering it does not":
    var cancelled: seq[int]
    let mgr = newCompletionManager()
    mgr.cancelLspRequest = proc(requestId: int) =
      cancelled.add requestId
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "./")

    mgr.setLspRequestPending(1, BufferId(1))
    mgr.clearLspRequestPending()
    mgr.setLspRequestPending(2, BufferId(1))
    mgr.cancelCompletion()
    mgr.setLspRequestPending(3, BufferId(1))
    mgr.triggerPathCompletion(buf, 0, 2)
    mgr.setLspRequestPending(4, BufferId(1))
    mgr.setLspItems(@[])

    check cancelled == @[1, 2, 3]

  test "clearLspRequestPending retires a request nothing will replace":
    # Retired request stops polling; its answer is stale.
    let mgr = newCompletionManager()
    mgr.setLspRequestPending(42, BufferId(1))

    mgr.clearLspRequestPending()

    check mgr.getLspRequestId().isNone
    check mgr.isPendingLsp == false
    check mgr.state == csIdle

  test "isActive returns true when pending LSP":
    let mgr = newCompletionManager()
    check mgr.isActive == false

    mgr.state = csActive
    check mgr.isActive == true

    mgr.state = csIdle
    mgr.setLspRequestPending(1, BufferId(1))
    check mgr.isActive == true

  test "a list that comes back empty keeps it waiting for the answer":
    # Buffer words are refreshed while the request is in flight.
    let mgr = newCompletionManager()
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "z")
    mgr.triggerCompletion(buf, 0, 1)
    mgr.setLspRequestPending(1, buf.id)
    discard buf.insertText(BufferPosition(line: 0, column: 1), "q")

    mgr.triggerCompletion(buf, 0, 2)

    check mgr.menu.entries.len == 0
    check mgr.isPendingLsp
    check mgr.isActive

  test "setLspItems updates menu":
    let mgr = newCompletionManager()
    mgr.menu.prefix = "tes"
    mgr.setLspRequestPending(1, BufferId(1))

    let items = @[
      CompletionItem(label: "test", kind: some(cikFunction)),
      CompletionItem(label: "testing", kind: some(cikVariable)),
    ]
    mgr.setLspItems(items)

    check mgr.state == csActive
    check mgr.menu.entries.len == 2
    check mgr.lspRequestId.isNone

  test "lspItemToEntry converts correctly":
    let item =
      CompletionItem(label: "testFunc", kind: some(cikFunction), detail: some("func()"))

    let entry = lspItemToEntry(item, "test")

    check entry.word == "testFunc"
    check entry.source == csLsp
    check entry.kind.get() == cikFunction
    check entry.detail.get() == "func()"

  test "lspItemToEntry uses insertText if available":
    let item = CompletionItem(
      label: "displayLabel", insertText: some("actualInsert"), kind: some(cikMethod)
    )

    let entry = lspItemToEntry(item, "")

    check entry.word == "actualInsert"

  test "lspItemToEntry strips the leading space clangd pads onto labels":
    # clangd indents labels with a leading space to align an absent return type.
    # The popup must not show that indent; interior spaces are preserved.
    let item = CompletionItem(
      label: " replace(int first, int second)",
      insertText: some("replace(${1:int first}, ${2:int second})"),
      insertTextFormat: some(InsertTextFormat.itfSnippet),
    )

    let entry = lspItemToEntry(item, "rep")

    check entry.label == "replace(int first, int second)"
    check entry.displayText == "replace(int first, int second)"
    # filterText/sortText fall back to the trimmed label here (item has none).
    check entry.filterText == "replace(int first, int second)"

suite "Completion - completionItemKindToString":
  test "Converts common kinds":
    check completionItemKindToString(cikFunction) == "Func"
    check completionItemKindToString(cikVariable) == "Var"
    check completionItemKindToString(cikClass) == "Class"
    check completionItemKindToString(cikMethod) == "Method"
    check completionItemKindToString(cikKeyword) == "Keyw"

suite "Completion - filterAndSortEntries":
  test "after-dot completion keeps generic words until a successful LSP response":
    let
      mgr = newCompletionManager()
      buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "value.he")
    mgr.updateCompletionContext(buffer, 0, 8, true)
    mgr.allWords = @["hello", "help"]
    mgr.menu.prefix = "he"
    check mgr.filterAndSortEntries("he").len == 2
    mgr.setLspItems(@[CompletionItem(label: "helper", kind: some(cikFunction))])
    let entries = mgr.filterAndSortEntries("he")
    require entries.len == 1
    check entries[0].word == "helper"
    check entries[0].source == csLsp

  test "an empty successful after-dot response hides generic words, while errors fall back":
    let
      mgr = newCompletionManager()
      buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "value.he")
    mgr.updateCompletionContext(buffer, 0, 8, true)
    mgr.allWords = @["hello"]
    mgr.menu.prefix = "he"
    mgr.setLspItems(@[])
    check mgr.menu.entries.len == 0
    check mgr.state == csIdle
    mgr.setLspItems(@[], successful = false)
    check mgr.menu.entries.len == 1
    check mgr.menu.entries[0].word == "hello"

  test "ordinary completions still merge generic and LSP candidates":
    let
      mgr = newCompletionManager()
      buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "he")
    mgr.updateCompletionContext(buffer, 0, 2, true)
    mgr.allWords = @["hello"]
    mgr.menu.prefix = "he"
    mgr.setLspItems(@[CompletionItem(label: "helper")])
    check mgr.menu.entries.len == 2

  test "disabled option preserves merging for after-dot completion":
    let
      mgr = newCompletionManager()
      buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "value.he")
    mgr.updateCompletionContext(buffer, 0, 8, false)
    mgr.allWords = @["hello"]
    mgr.menu.prefix = "he"
    mgr.setLspItems(@[CompletionItem(label: "helper")])
    check mgr.menu.entries.len == 2

  test "moving to another completion context discards old LSP results":
    let
      mgr = newCompletionManager()
      buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "value.he\nhello")
    mgr.updateCompletionContext(buffer, 0, 8, true)
    mgr.allWords = @["hello"]
    mgr.menu.prefix = "he"
    mgr.setLspItems(@[CompletionItem(label: "helper")])
    mgr.updateCompletionContext(buffer, 1, 2, true)
    check mgr.lspItems.len == 0
    let entries = mgr.filterAndSortEntries("he")
    require entries.len == 1
    check entries[0].word == "hello"

  test "after-dot context uses character offsets for Unicode receivers":
    let
      mgr = newCompletionManager()
      buffer = newTextBuffer()
    discard buffer.insertText(BufferPosition(line: 0, column: 0), "猫.he")
    mgr.updateCompletionContext(buffer, 0, 4, true)
    mgr.allWords = @["hello"]
    mgr.menu.prefix = "he"
    mgr.setLspItems(@[CompletionItem(label: "helper")])
    require mgr.menu.entries.len == 1
    check mgr.menu.entries[0].word == "helper"

  test "Filter buffer words by prefix":
    let mgr = newCompletionManager()
    mgr.allWords = @["hello", "help", "world", "helicopter"]

    let entries = mgr.filterAndSortEntries("hel")

    check entries.len == 3
    # All should start with "hel"
    for e in entries:
      check e.word.toLowerAscii.startsWith("hel")

  test "Within a tier the LSP item leads; buffer words merge in below":
    let mgr = newCompletionManager()
    # All three are prefix matches for "hel" (same tier), so the LSP item leads
    # and the buffer words follow (merged, not replaced).
    mgr.allWords = @["hello", "help"]
    mgr.lspItems = @[CompletionItem(label: "helper", kind: some(cikFunction))]

    let entries = mgr.filterAndSortEntries("hel")

    check entries.len == 3
    check entries[0].source == csLsp
    check entries[0].word == "helper"
    var bufferWords: seq[string]
    for e in entries[1 .. ^1]:
      check e.source == csBuffer
      bufferWords.add(e.word)
    check "hello" in bufferWords
    check "help" in bufferWords

  test "A prefix-matching buffer word outranks a fuzzy-only LSP item":
    let mgr = newCompletionManager()
    # Regression for the "i" → tokenizer-above-if/in report: "if" is an exact
    # prefix match for "i" (a keyword/buffer word); "tokenizer" only fuzzy-matches
    # ("i" is the 6th letter). Prefix matches must rank above fuzzy ones even
    # though the fuzzy one is the (normally higher-priority) LSP item.
    mgr.allWords = @["if", "in"]
    mgr.lspItems = @[CompletionItem(label: "tokenizer", kind: some(cikFunction))]

    let entries = mgr.filterAndSortEntries("i")

    # "if" and "in" (prefix matches) come before "tokenizer" (fuzzy only)
    let words = block:
      var acc: seq[string]
      for e in entries:
        acc.add(e.word)
      acc
    check "if" in words
    check "in" in words
    check "tokenizer" in words
    check words.find("tokenizer") > words.find("if")
    check words.find("tokenizer") > words.find("in")

  test "A buffer word an LSP item already offers is dropped from the merge":
    let mgr = newCompletionManager()
    # "lspHelp" is offered by both the buffer and the LSP item; it must appear
    # once (the richer LSP entry), with the unique buffer word kept.
    mgr.allWords = @["lspHelp", "hello"]
    mgr.lspItems = @[CompletionItem(label: "lspHelp", kind: some(cikFunction))]

    let entries = mgr.filterAndSortEntries("")

    var lspHelpCount = 0
    var sawHello = false
    for e in entries:
      if e.word == "lspHelp":
        inc lspHelpCount
      elif e.word == "hello":
        sawHello = true
    check lspHelpCount == 1
    check entries[0].source == csLsp
    check sawHello

  test "A buffer word is dropped even when the LSP label carries extra detail":
    let mgr = newCompletionManager()
    # The LSP item inserts "lspHelp" but displays the richer label
    # "lspHelp(): int". The dedup keys on the inserted word as well as the label,
    # so the buffer's plain "lspHelp" is still recognized as the same name and
    # dropped (it would survive if only the display label were compared).
    mgr.allWords = @["lspHelp", "hello"]
    mgr.lspItems = @[
      CompletionItem(
        label: "lspHelp(): int", insertText: some("lspHelp"), kind: some(cikFunction)
      )
    ]

    let entries = mgr.filterAndSortEntries("")

    var lspHelpWordCount = 0
    for e in entries:
      if e.word == "lspHelp":
        inc lspHelpWordCount
    check lspHelpWordCount == 1
    check entries[0].source == csLsp
    check entries[0].displayText == "lspHelp(): int"

  test "Empty prefix returns all words":
    let mgr = newCompletionManager()
    mgr.allWords = @["apple", "banana", "cherry"]

    let entries = mgr.filterAndSortEntries("")

    check entries.len == 3

suite "Completion - scroll offset":
  test "selectNext adjusts scroll offset":
    let mgr = newCompletionManager()
    mgr.menu.maxVisible = 3
    mgr.menu.entries = @[
      CompletionEntry(word: "a", matchScore: 100, source: csBuffer),
      CompletionEntry(word: "b", matchScore: 90, source: csBuffer),
      CompletionEntry(word: "c", matchScore: 80, source: csBuffer),
      CompletionEntry(word: "d", matchScore: 70, source: csBuffer),
      CompletionEntry(word: "e", matchScore: 60, source: csBuffer),
    ]

    check mgr.menu.scrollOffset == 0
    mgr.selectNext() # index 1
    mgr.selectNext() # index 2
    mgr.fitThreeRows()
    check mgr.menu.scrollOffset == 0
    mgr.selectNext() # index 3, should scroll
    mgr.fitThreeRows()
    check mgr.menu.scrollOffset == 1

  test "selectPrevious adjusts scroll offset":
    let mgr = newCompletionManager()
    mgr.menu.maxVisible = 3
    mgr.menu.entries = @[
      CompletionEntry(word: "a", matchScore: 100, source: csBuffer),
      CompletionEntry(word: "b", matchScore: 90, source: csBuffer),
      CompletionEntry(word: "c", matchScore: 80, source: csBuffer),
      CompletionEntry(word: "d", matchScore: 70, source: csBuffer),
      CompletionEntry(word: "e", matchScore: 60, source: csBuffer),
    ]
    mgr.menu.selectedIndex = 4
    mgr.menu.scrollOffset = 2

    mgr.selectPrevious() # index 3
    mgr.fitThreeRows()
    check mgr.menu.scrollOffset == 2
    mgr.selectPrevious() # index 2
    mgr.fitThreeRows()
    check mgr.menu.scrollOffset == 2
    mgr.selectPrevious() # index 1, should scroll up
    mgr.fitThreeRows()
    check mgr.menu.scrollOffset == 1

suite "Completion - calculatePopupPosition with showBorder=false":
  test "No border size added to dimensions":
    let entries = @[CompletionEntry(word: "test", matchScore: 100, source: csBuffer)]
    let withBorder = calculatePopupPosition(10, 5, 80, 24, entries, showBorder = true)
    let noBorder = calculatePopupPosition(10, 5, 80, 24, entries, showBorder = false)

    check noBorder.width == withBorder.width - 2
    check noBorder.height == withBorder.height - 2

  test "Popup below cursor":
    let entries = @[CompletionEntry(word: "test", matchScore: 100, source: csBuffer)]
    let pos = calculatePopupPosition(10, 5, 80, 24, entries, showBorder = false)

    check pos.y == 6 # cursorY + 1
    check pos.x == 10

  test "Popup adjusts for right edge":
    let entries = @[CompletionEntry(word: "test", matchScore: 100, source: csBuffer)]
    let pos = calculatePopupPosition(75, 5, 80, 24, entries, showBorder = false)

    check pos.x + pos.width <= 80

  test "Popup goes above if no space below":
    var entries: seq[CompletionEntry]
    for i in 0 ..< 5:
      entries.add CompletionEntry(word: "word" & $i, matchScore: 100, source: csBuffer)
    let pos = calculatePopupPosition(10, 20, 80, 24, entries, showBorder = false)

    check pos.y < 20

  test "No extra gap between cursor and popup below":
    let entries = @[
      CompletionEntry(word: "hello", matchScore: 100, source: csBuffer),
      CompletionEntry(word: "world", matchScore: 90, source: csBuffer),
    ]
    let bordered = calculatePopupPosition(10, 5, 80, 24, entries, showBorder = true)
    let borderless = calculatePopupPosition(10, 5, 80, 24, entries, showBorder = false)

    # Bordered: popup (border) starts at cursorY+1
    check bordered.y == 6

    # Borderless: content starts at cursorY+1 (same row, no 1-row gap)
    check borderless.y == 6

  test "No extra gap between cursor and popup above":
    var entries: seq[CompletionEntry]
    for i in 0 ..< 10:
      entries.add CompletionEntry(word: "item" & $i, matchScore: 100, source: csBuffer)

    let bordered = calculatePopupPosition(10, 20, 80, 24, entries, showBorder = true)
    let borderless = calculatePopupPosition(10, 20, 80, 24, entries, showBorder = false)

    # Bordered: bottom border sits at cursorY-1
    check bordered.y + bordered.height == 20

    # Borderless: bottom content sits at cursorY-1
    check borderless.y + borderless.height == 20

suite "Completion - popupSelectedDetailStyle":
  test "keeps the detail's italic over the current-line background":
    let saved = themeColors
    var colors = saved
    colors[EditorColorPairIndex.popupWindowDetail].italic = true
    setThemeColors(colors)
    defer:
      setThemeColors(saved)

    let style = popupSelectedDetailStyle()
    check Italic in style.modifiers
    check style.fg == getThemeStyle(EditorColorPairIndex.popupWindowDetail).fg
    check style.bg == getThemeStyle(EditorColorPairIndex.popupWinCurrentLine).bg

  test "takes the row's text color where its own is hard to read":
    let (saved, savedMode) = (themeColors, globalColorMode)
    defer:
      setColorMode(savedMode)
      setThemeColors(saved)
    var colors = saved
    colors[EditorColorPairIndex.popupWindowDetail].foreground.rgb = color.rgb("#202020")
    colors[EditorColorPairIndex.popupWinCurrentLine].foreground.rgb =
      color.rgb("#ffffff")
    colors[EditorColorPairIndex.popupWinCurrentLine].background.rgb =
      color.rgb("#292929")
    setThemeColors(colors)
    for mode in [cmk24bit, cmk256color]:
      setColorMode(mode)
      let row = getThemeStyle(EditorColorPairIndex.popupWinCurrentLine)
      check popupSelectedDetailStyle().fg == row.fg
      check popupSelectedDetailStyle().bg == row.bg

  test "takes the current line's italic":
    let saved = themeColors
    var colors = saved
    colors[EditorColorPairIndex.popupWinCurrentLine].italic = true
    setThemeColors(colors)
    defer:
      setThemeColors(saved)

    check Italic in popupSelectedDetailStyle().modifiers

suite "Completion - renderCompletionPopup":
  test "Renders border and content with showBorder=true":
    let menu = CompletionMenu(
      entries: @[
        CompletionEntry(word: "hello", matchScore: 100, source: csBuffer),
        CompletionEntry(word: "world", matchScore: 90, source: csBuffer),
      ],
      selectedIndex: 0,
      hasSelection: true,
      scrollOffset: 0,
      maxVisible: 10,
    )
    let pos = PopupPosition(x: 2, y: 2, width: 19, height: 4)

    var termBuffer = newBuffer(80, 24)
    renderCompletionPopup(termBuffer, menu, pos, showBorder = true)

    # Check border corners
    check termBuffer[2, 2].symbol == "┌"
    check termBuffer[20, 2].symbol == "┐"
    check termBuffer[2, 5].symbol == "└"
    check termBuffer[20, 5].symbol == "┘"

    # Check side borders
    check termBuffer[2, 3].symbol == "│"
    check termBuffer[20, 3].symbol == "│"
    check termBuffer[2, 4].symbol == "│"
    check termBuffer[20, 4].symbol == "│"

    # Check content is rendered (first char of "hello" at contentX=3, contentY=3)
    check termBuffer[3, 3].symbol == "h"
    check termBuffer[3, 4].symbol == "w"

  test "Renders content without border with showBorder=false":
    let menu = CompletionMenu(
      entries: @[
        CompletionEntry(word: "hello", matchScore: 100, source: csBuffer),
        CompletionEntry(word: "world", matchScore: 90, source: csBuffer),
      ],
      selectedIndex: 0,
      hasSelection: true,
      scrollOffset: 0,
      maxVisible: 10,
    )
    # Borderless: content starts directly at pos.x, pos.y
    let pos = PopupPosition(x: 2, y: 2, width: 17, height: 2)

    var termBuffer = newBuffer(80, 24)
    renderCompletionPopup(termBuffer, menu, pos, showBorder = false)

    # Content at (2,2) directly
    check termBuffer[2, 2].symbol == "h"
    check termBuffer[3, 2].symbol == "e"
    check termBuffer[2, 3].symbol == "w"
    check termBuffer[3, 3].symbol == "o"

    # No border characters
    check termBuffer[1, 1].symbol != "┌"
    check termBuffer[1, 2].symbol != "│"

  test "Selected item highlighted correctly without border":
    let menu = CompletionMenu(
      entries: @[
        CompletionEntry(word: "apple", matchScore: 100, source: csBuffer),
        CompletionEntry(word: "banana", matchScore: 90, source: csBuffer),
      ],
      selectedIndex: 1,
      hasSelection: true,
      scrollOffset: 0,
      maxVisible: 10,
    )
    let pos = PopupPosition(x: 0, y: 0, width: 15, height: 2)

    var termBuffer = newBuffer(80, 24)
    renderCompletionPopup(termBuffer, menu, pos, showBorder = false)

    # First entry: normal style
    check termBuffer[0, 0].style == popupNormalStyle()

    # Second entry (selected): selected style
    check termBuffer[0, 1].style == popupSelectedStyle()

  test "Does nothing with empty entries":
    let menu =
      CompletionMenu(entries: @[], selectedIndex: 0, scrollOffset: 0, maxVisible: 10)
    let pos = PopupPosition(x: 0, y: 0, width: 10, height: 3)

    var termBuffer = newBuffer(80, 24)

    # Should not crash
    renderCompletionPopup(termBuffer, menu, pos, showBorder = true)
    renderCompletionPopup(termBuffer, menu, pos, showBorder = false)

suite "Completion - popup anchor position":
  ## Tests for the anchor calculation used in editor.nim:
  ##   anchorX = screenCursor.x - displayWidth(menu.prefix)
  ## This ensures the popup stays fixed when cycling through candidates.

  test "Anchor is stable across different word lengths":
    # Simulate: trigger at column 10, prefix "hel"
    # After selecting different candidates, cursor moves but anchor stays at 10.
    let triggerX = 10

    # Cycle 1: selected "hello" (len 5), cursor at 15
    let cursor1 = triggerX + displayWidth("hello")
    let anchor1 = cursor1 - displayWidth("hello")

    # Cycle 2: selected "helicopter" (len 10), cursor at 20
    let cursor2 = triggerX + displayWidth("helicopter")
    let anchor2 = cursor2 - displayWidth("helicopter")

    # Cycle 3: selected "help" (len 4), cursor at 14
    let cursor3 = triggerX + displayWidth("help")
    let anchor3 = cursor3 - displayWidth("help")

    check anchor1 == triggerX
    check anchor2 == triggerX
    check anchor3 == triggerX

  test "Anchor is stable with CJK characters":
    let triggerX = 10

    # "変数" has display width 4 (2 wide chars)
    let word1 = "変数"
    let cursor1 = triggerX + displayWidth(word1)
    let anchor1 = cursor1 - displayWidth(word1)

    # "変数名" has display width 6
    let word2 = "変数名"
    let cursor2 = triggerX + displayWidth(word2)
    let anchor2 = cursor2 - displayWidth(word2)

    check anchor1 == triggerX
    check anchor2 == triggerX

  test "Popup position is constant for different candidates":
    let entries = @[
      CompletionEntry(word: "hello", matchScore: 100, source: csBuffer),
      CompletionEntry(word: "helicopter", matchScore: 90, source: csBuffer),
      CompletionEntry(word: "help", matchScore: 80, source: csBuffer),
    ]
    let triggerX = 10

    # Simulate cycling: each candidate has different length but anchor stays fixed
    for entry in entries:
      let cursorX = triggerX + displayWidth(entry.word)
      let anchorX = cursorX - displayWidth(entry.word)
      let pos = calculatePopupPosition(anchorX, 5, 80, 24, entries)

      check pos.x == triggerX
      check pos.y == 6

suite "Completion - hasSelection reset":
  ## hasSelection must be false when the popup is freshly shown so that
  ## no candidate appears pre-selected.  Previously, re-triggering
  ## completion after a first cycle left hasSelection = true.

  test "triggerCompletion resets hasSelection":
    let mgr = newCompletionManager()
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello hel")

    # First trigger and simulate selection
    mgr.triggerCompletion(buf, 0, 9)
    mgr.menu.hasSelection = true

    # Re-trigger — should start with no selection
    mgr.triggerCompletion(buf, 0, 9)

    check mgr.menu.hasSelection == false

  test "the menu width follows entries replaced after a fit":
    let mgr = newCompletionManager()
    mgr.menu.setEntries(
      @[CompletionEntry(word: "a".repeat(40), matchScore: 100, source: csBuffer)]
    )
    mgr.fitThreeRows()
    check mgr.menu.position.width == 40 + 2 + 2
    mgr.menu.setEntries(
      @[CompletionEntry(word: "a".repeat(20), matchScore: 100, source: csBuffer)]
    )
    mgr.fitThreeRows()
    check mgr.menu.position.width == 20 + 2 + 2

  test "cancelCompletion resets hasSelection":
    let mgr = newCompletionManager()
    mgr.state = csActive
    mgr.menu.entries =
      @[CompletionEntry(word: "test", matchScore: 100, source: csBuffer)]
    mgr.menu.hasSelection = true

    mgr.cancelCompletion()

    check mgr.menu.hasSelection == false

  test "setLspItems resets hasSelection":
    let mgr = newCompletionManager()
    mgr.menu.prefix = "tes"
    mgr.setLspRequestPending(1, BufferId(1))
    mgr.menu.hasSelection = true

    let items = @[
      CompletionItem(label: "test", kind: some(cikFunction)),
      CompletionItem(label: "testing", kind: some(cikVariable)),
    ]
    mgr.setLspItems(items)

    check mgr.menu.hasSelection == false

  test "triggerLspCompletion resets hasSelection":
    let mgr = newCompletionManager()
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello hel")

    mgr.menu.hasSelection = true

    mgr.triggerLspCompletion(buf, 0, 9)

    check mgr.menu.hasSelection == false

  test "Re-trigger after selection cycle starts unselected":
    ## Simulates the full workflow: trigger → select → cancel → re-trigger.
    let mgr = newCompletionManager()
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello help hel")

    # First completion cycle
    mgr.triggerCompletion(buf, 0, 14)
    check mgr.menu.hasSelection == false

    # Simulate Tab press (first press activates selection)
    mgr.menu.hasSelection = true
    mgr.selectNext()

    # Cancel
    mgr.cancelCompletion()
    check mgr.menu.hasSelection == false

    # Second completion cycle — must start unselected
    mgr.triggerCompletion(buf, 0, 14)
    check mgr.menu.hasSelection == false
    check mgr.menu.selectedIndex == 0

suite "Completion - multi-buffer word collection":
  test "collectBufferWords includes words from other buffers":
    let buf1 = newTextBuffer()
    discard buf1.insertText(BufferPosition(line: 0, column: 0), "hello world\n")
    let buf2 = newTextBuffer()
    discard buf2.insertText(BufferPosition(line: 0, column: 0), "foo bar")

    # excludePos on empty line 1 to not exclude any word
    let words = collectBufferWords(buf1, BufferPosition(line: 1, column: 0), @[buf2])
    check "foo" in words
    check "bar" in words
    check "hello" in words
    check "world" in words

  test "collectBufferWords deduplicates across buffers":
    let buf1 = newTextBuffer()
    discard buf1.insertText(BufferPosition(line: 0, column: 0), "hello world")
    let buf2 = newTextBuffer()
    discard buf2.insertText(BufferPosition(line: 0, column: 0), "hello other")

    let words = collectBufferWords(buf1, BufferPosition(line: 0, column: 11), @[buf2])
    var helloCount = 0
    for w in words:
      if w == "hello":
        inc helloCount
    check helloCount == 1

  test "collectBufferWords skips same buffer in otherBuffers":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello world")

    # Passing the same buffer as both current and other should not duplicate
    let words = collectBufferWords(buf, BufferPosition(line: 0, column: 11), @[buf])
    var helloCount = 0
    for w in words:
      if w == "hello":
        inc helloCount
    check helloCount == 1

  test "triggerCompletion uses otherBuffers":
    let mgr = newCompletionManager()
    let buf1 = newTextBuffer()
    discard buf1.insertText(BufferPosition(line: 0, column: 0), "apple app")
    let buf2 = newTextBuffer()
    discard buf2.insertText(BufferPosition(line: 0, column: 0), "application approve")

    mgr.otherBuffers = @[buf2]
    mgr.triggerCompletion(buf1, 0, 9) # prefix = "app"

    # Should have candidates from both buffers
    var foundApplication = false
    var foundApprove = false
    var foundApple = false
    for entry in mgr.menu.entries:
      if entry.word == "application":
        foundApplication = true
      if entry.word == "approve":
        foundApprove = true
      if entry.word == "apple":
        foundApple = true
    check foundApplication
    check foundApprove
    check foundApple

  test "triggerLspCompletion uses otherBuffers":
    let mgr = newCompletionManager()
    let buf1 = newTextBuffer()
    discard buf1.insertText(BufferPosition(line: 0, column: 0), "alpha alp")
    let buf2 = newTextBuffer()
    discard buf2.insertText(BufferPosition(line: 0, column: 0), "alpine alphabet")

    mgr.otherBuffers = @[buf2]
    mgr.triggerLspCompletion(buf1, 0, 9) # prefix = "alp"

    var foundAlpine = false
    var foundAlphabet = false
    var foundAlpha = false
    for entry in mgr.menu.entries:
      if entry.word == "alpine":
        foundAlpine = true
      if entry.word == "alphabet":
        foundAlphabet = true
      if entry.word == "alpha":
        foundAlpha = true
    check foundAlpine
    check foundAlphabet
    check foundAlpha

suite "Completion - extractPathPrefixBeforeCursor":
  test "Absolute path":
    check extractPathPrefixBeforeCursor("/usr/lo", 7) == "/usr/lo"

  test "Relative path":
    check extractPathPrefixBeforeCursor("x ./src/m", 9) == "./src/m"

  test "No path (plain word)":
    check extractPathPrefixBeforeCursor("hello", 5) == ""

  test "Just slash":
    check extractPathPrefixBeforeCursor("/", 1) == "/"

  test "Dot-slash":
    check extractPathPrefixBeforeCursor("./", 2) == "./"

  test "Home-relative":
    check extractPathPrefixBeforeCursor("~/doc", 5) == "~/doc"

  test "Path after space":
    check extractPathPrefixBeforeCursor("include /etc/pa", 15) == "/etc/pa"

  test "Parent dir":
    check extractPathPrefixBeforeCursor("../foo", 6) == "../foo"

  test "Empty line":
    check extractPathPrefixBeforeCursor("", 0) == ""

  test "Col at 0":
    check extractPathPrefixBeforeCursor("/usr", 0) == ""

  test "No slash - just dots":
    check extractPathPrefixBeforeCursor("foo.bar", 7) == ""

suite "Completion - isPathChar":
  test "Slash is path char":
    check isPathChar('/'.Rune)

  test "Dot is path char":
    check isPathChar('.'.Rune)

  test "Tilde is path char":
    check isPathChar('~'.Rune)

  test "Dash is path char":
    check isPathChar('-'.Rune)

  test "Underscore is path char":
    check isPathChar('_'.Rune)

  test "Alpha is path char":
    check isPathChar('a'.Rune)

  test "Space is not path char":
    check not isPathChar(' '.Rune)

  test "Colon is not path char":
    check not isPathChar(':'.Rune)

suite "Completion - calculateMaxDetailWidth":
  test "Returns max detail width":
    let entries = @[
      CompletionEntry(word: "foo", matchScore: 100, source: csLsp, detail: some("int")),
      CompletionEntry(
        word: "bar", matchScore: 90, source: csLsp, detail: some("string")
      ),
    ]
    check calculateMaxDetailWidth(entries) == 6 # "string".len

  test "Returns zero when no detail":
    let entries = @[
      CompletionEntry(word: "foo", matchScore: 100, source: csBuffer),
      CompletionEntry(word: "bar", matchScore: 90, source: csBuffer),
    ]
    check calculateMaxDetailWidth(entries) == 0

  test "Ignores entries without detail":
    let entries = @[
      CompletionEntry(word: "foo", matchScore: 100, source: csBuffer),
      CompletionEntry(word: "bar", matchScore: 90, source: csLsp, detail: some("i32")),
    ]
    check calculateMaxDetailWidth(entries) == 3

suite "Completion - calculatePopupPosition with detail":
  test "Width includes detail column":
    let entries = @[
      CompletionEntry(
        word: "test", matchScore: 100, source: csLsp, detail: some("fn() -> bool")
      )
    ]
    let pos = calculatePopupPosition(0, 0, 80, 24, entries)

    # Without detail: contentWidth = max(15, min(4+2, 80)) = 15, popupWidth = 17
    # With detail: contentWidth = max(15, min(4+12+2+2, 80)) = 20, popupWidth = 22
    let posNoDetail = calculatePopupPosition(
      0, 0, 80, 24, @[CompletionEntry(word: "test", matchScore: 100, source: csBuffer)]
    )
    check pos.width > posNoDetail.width

suite "Completion - renderCompletionPopup with detail":
  test "Detail is rendered after word":
    let menu = CompletionMenu(
      entries: @[
        CompletionEntry(
          word: "hello", matchScore: 100, source: csLsp, detail: some("fn()")
        )
      ],
      selectedIndex: 0,
      hasSelection: false,
      scrollOffset: 0,
      maxVisible: 10,
    )
    # Use explicit PopupPosition to avoid y offset from calculatePopupPosition
    let pos = PopupPosition(x: 0, y: 0, width: 15, height: 1)

    var termBuffer = newBuffer(80, 24)
    renderCompletionPopup(termBuffer, menu, pos, showBorder = false)

    # Word starts at x=0
    check termBuffer[0, 0].symbol == "h"
    check termBuffer[1, 0].symbol == "e"

    # Detail "fn()" should appear after word + separator gap
    # maxWordWidth=5, MenuColumnGap=2, so detail starts at x=7
    check termBuffer[7, 0].symbol == "f"
    check termBuffer[8, 0].symbol == "n"
    check termBuffer[9, 0].symbol == "("
    check termBuffer[10, 0].symbol == ")"

  test "One long word leaves the other rows their details":
    let menu = CompletionMenu(
      entries: @[
        CompletionEntry(word: "len", source: csLsp, detail: some("int")),
        CompletionEntry(word: 'x'.repeat(40), source: csLsp, detail: some("int")),
      ],
      maxVisible: 10,
    )
    var termBuffer = newBuffer(80, 24)
    renderCompletionPopup(
      termBuffer, menu, PopupPosition(width: 30, height: 2), showBorder = false
    )
    for y in 0 .. 1:
      check termBuffer[27, y].symbol == "i"
      check termBuffer[29, y].symbol == "t"
    check termBuffer[24, 1].symbol == "…"

  test "Detail uses dim style":
    let menu = CompletionMenu(
      entries: @[
        CompletionEntry(
          word: "foo", matchScore: 100, source: csLsp, detail: some("int")
        )
      ],
      selectedIndex: 0,
      hasSelection: false,
      scrollOffset: 0,
      maxVisible: 10,
    )
    let pos = PopupPosition(x: 0, y: 0, width: 15, height: 1)

    var termBuffer = newBuffer(80, 24)
    renderCompletionPopup(termBuffer, menu, pos, showBorder = false)

    # Detail starts at x = maxWordWidth(3) + MenuColumnGap(2) = 5
    check termBuffer[5, 0].style == popupDetailStyle()

  test "Selected item detail uses selected detail style":
    let menu = CompletionMenu(
      entries: @[
        CompletionEntry(
          word: "foo", matchScore: 100, source: csLsp, detail: some("int")
        )
      ],
      selectedIndex: 0,
      hasSelection: true,
      scrollOffset: 0,
      maxVisible: 10,
    )
    let pos = PopupPosition(x: 0, y: 0, width: 15, height: 1)

    var termBuffer = newBuffer(80, 24)
    renderCompletionPopup(termBuffer, menu, pos, showBorder = false)

    # Detail starts at x=5
    check termBuffer[5, 0].style == popupSelectedDetailStyle()

  test "Entry without detail renders normally":
    let menu = CompletionMenu(
      entries: @[
        CompletionEntry(
          word: "hello", matchScore: 100, source: csLsp, detail: some("fn()")
        ),
        CompletionEntry(word: "world", matchScore: 90, source: csBuffer),
      ],
      selectedIndex: 0,
      hasSelection: false,
      scrollOffset: 0,
      maxVisible: 10,
    )
    let pos = PopupPosition(x: 0, y: 0, width: 15, height: 2)

    var termBuffer = newBuffer(80, 24)
    renderCompletionPopup(termBuffer, menu, pos, showBorder = false)

    # Second entry "world" at y=1 should render word normally
    check termBuffer[0, 1].symbol == "w"
    check termBuffer[1, 1].symbol == "o"

suite "Completion - shouldSkipLspRequest":
  test "Skip when prefix extends previous complete result":
    let mgr = newCompletionManager()
    mgr.isIncomplete = false
    mgr.lastLspPrefix = "te"
    mgr.lspItems = @[CompletionItem(label: "test")]
    # Set time far in the past so debounce doesn't trigger
    mgr.lastLspRequestTime = getMonoTime() - initDuration(seconds = 10)

    check mgr.shouldSkipLspRequest("tes") == true
    check mgr.shouldSkipLspRequest("test") == true

  test "Do not skip when result was incomplete":
    let mgr = newCompletionManager()
    mgr.isIncomplete = true
    mgr.lastLspPrefix = "te"
    mgr.lspItems = @[CompletionItem(label: "test")]
    mgr.lastLspRequestTime = getMonoTime() - initDuration(seconds = 10)

    check mgr.shouldSkipLspRequest("tes") == false

  test "Do not skip when prefix does not extend previous":
    let mgr = newCompletionManager()
    mgr.isIncomplete = false
    mgr.lastLspPrefix = "te"
    mgr.lspItems = @[CompletionItem(label: "test")]
    mgr.lastLspRequestTime = getMonoTime() - initDuration(seconds = 10)

    check mgr.shouldSkipLspRequest("fo") == false

  test "Skip when within debounce interval":
    let mgr = newCompletionManager()
    mgr.lastLspRequestTime = getMonoTime()

    check mgr.shouldSkipLspRequest("foo") == true

  test "Do not skip when debounce interval has passed and no prior items":
    let mgr = newCompletionManager()
    mgr.lastLspRequestTime = getMonoTime() - initDuration(seconds = 10)

    check mgr.shouldSkipLspRequest("foo") == false

suite "Completion - setLspItems with isIncomplete":
  test "setLspItems stores isIncomplete flag":
    let mgr = newCompletionManager()
    mgr.menu.prefix = "te"
    mgr.setLspRequestPending(1, BufferId(1))

    let items = @[CompletionItem(label: "test")]
    mgr.setLspItems(items, isIncomplete = true)

    check mgr.isIncomplete == true
    check mgr.state == csActive

  test "setLspItems defaults isIncomplete to false":
    let mgr = newCompletionManager()
    mgr.menu.prefix = "te"
    mgr.setLspRequestPending(1, BufferId(1))

    let items = @[CompletionItem(label: "test")]
    mgr.setLspItems(items)

    check mgr.isIncomplete == false

suite "Completion - lspItemToEntry with textEdit":
  test "Parses standard TextEdit":
    let item = CompletionItem(
      label: "testFunc",
      kind: some(cikFunction),
      textEdit: some(
        %*{
          "range":
            {"start": {"line": 0, "character": 0}, "end": {"line": 0, "character": 4}},
          "newText": "testFunc",
        }
      ),
    )
    let entry = lspItemToEntry(item, "test")
    check entry.textEdit.isSome
    check entry.textEdit.get.newText == "testFunc"
    check entry.textEdit.get.range.start.line == 0
    check entry.textEdit.get.range.start.character == 0
    check entry.textEdit.get.range.`end`.character == 4

  test "Parses InsertReplaceEdit using replace range":
    let item = CompletionItem(
      label: "hello",
      textEdit: some(
        %*{
          "insert":
            {"start": {"line": 0, "character": 0}, "end": {"line": 0, "character": 2}},
          "replace":
            {"start": {"line": 0, "character": 0}, "end": {"line": 0, "character": 5}},
          "newText": "hello",
        }
      ),
    )
    let entry = lspItemToEntry(item, "he")
    check entry.textEdit.isSome
    check entry.textEdit.get.range.`end`.character == 5
    check entry.textEdit.get.newText == "hello"

  test "No textEdit when not provided":
    let item = CompletionItem(label: "simple")
    let entry = lspItemToEntry(item, "si")
    check entry.textEdit.isNone

  test "Parses additionalTextEdits":
    let item = CompletionItem(
      label: "MyClass",
      additionalTextEdits: some(
        @[
          TextEdit(
            range: Range(
              start: lspTypes.Position(line: 0, character: 0),
              `end`: lspTypes.Position(line: 0, character: 0),
            ),
            newText: "import MyModule\n",
          )
        ]
      ),
    )
    let entry = lspItemToEntry(item, "My")
    check entry.additionalTextEdits.isSome
    check entry.additionalTextEdits.get.len == 1
    check entry.additionalTextEdits.get[0].newText == "import MyModule\n"

suite "Completion - getSelectedEntry":
  test "Returns selected entry":
    let mgr = newCompletionManager()
    mgr.menu.entries = @[
      CompletionEntry(word: "foo", matchScore: 100, source: csBuffer),
      CompletionEntry(word: "bar", matchScore: 90, source: csBuffer),
    ]
    mgr.menu.selectedIndex = 1
    let entry = mgr.getSelectedEntry()
    check entry.isSome
    check entry.get.word == "bar"

  test "Returns none when no entries":
    let mgr = newCompletionManager()
    check mgr.getSelectedEntry().isNone

suite "Completion - resolve support":
  test "needsResolve returns true when detail is missing":
    let mgr = newCompletionManager()
    mgr.menu.entries = @[CompletionEntry(word: "test", matchScore: 100, source: csLsp)]
    mgr.menu.selectedIndex = 0
    mgr.menu.hasSelection = true
    check mgr.needsResolve() == true

  test "needsResolve returns false when detail and doc present":
    let mgr = newCompletionManager()
    mgr.menu.entries = @[
      CompletionEntry(
        word: "test",
        matchScore: 100,
        source: csLsp,
        detail: some("int"),
        documentation: some("A test"),
      )
    ]
    mgr.menu.selectedIndex = 0
    mgr.menu.hasSelection = true
    check mgr.needsResolve() == false

  test "needsResolve returns false for buffer entries":
    let mgr = newCompletionManager()
    mgr.menu.entries =
      @[CompletionEntry(word: "test", matchScore: 100, source: csBuffer)]
    mgr.menu.selectedIndex = 0
    mgr.menu.hasSelection = true
    check mgr.needsResolve() == false

  test "needsResolve returns false without selection":
    let mgr = newCompletionManager()
    mgr.menu.entries = @[CompletionEntry(word: "test", matchScore: 100, source: csLsp)]
    mgr.menu.hasSelection = false
    check mgr.needsResolve() == false

  test "getSelectedRawJson returns matching JSON":
    let mgr = newCompletionManager()
    # getSelectedRawJson re-serializes the selected typed item; the opaque `data`
    # token round-trips verbatim.
    mgr.lspItems = @[
      CompletionItem(label: "foo", data: some(%*1)),
      CompletionItem(label: "bar", data: some(%*2)),
    ]
    mgr.menu.entries = @[
      CompletionEntry(word: "foo", matchScore: 100, source: csLsp, lspItemIndex: 0),
      CompletionEntry(word: "bar", matchScore: 90, source: csLsp, lspItemIndex: 1),
    ]
    mgr.menu.selectedIndex = 1
    mgr.menu.hasSelection = true
    let rawJson = mgr.getSelectedRawJson()
    check rawJson.isSome
    check rawJson.get["label"].getStr == "bar"
    check rawJson.get["data"].getInt == 2

  test "getSelectedRawJson serializes kind as an integer (resolve wire format)":
    # The re-serialized item is echoed back to the server on a resolve request,
    # so enum fields must be LSP integers, not jsony's default symbol names.
    let mgr = newCompletionManager()
    mgr.lspItems = @[
      CompletionItem(
        label: "foo",
        kind: some(cikFunction),
        insertTextFormat: some(InsertTextFormat.itfSnippet),
        data: some(%*{"tok": 1}),
      )
    ]
    mgr.menu.entries =
      @[CompletionEntry(word: "foo", matchScore: 100, source: csLsp, lspItemIndex: 0)]
    mgr.menu.selectedIndex = 0
    mgr.menu.hasSelection = true
    let rawJson = mgr.getSelectedRawJson()
    check rawJson.isSome
    check rawJson.get["kind"].getInt == 3
    check rawJson.get["insertTextFormat"].getInt == 2
    check rawJson.get["data"]["tok"].getInt == 1

  test "getSelectedRawJson handles overloaded items with same word":
    let mgr = newCompletionManager()
    # Two overloaded functions with the same name but different details
    mgr.lspItems = @[
      CompletionItem(label: "foo", detail: some("fn(int)"), data: some(%*1)),
      CompletionItem(label: "foo", detail: some("fn(string)"), data: some(%*2)),
    ]
    mgr.menu.entries = @[
      CompletionEntry(
        word: "foo",
        matchScore: 100,
        source: csLsp,
        detail: some("fn(int)"),
        lspItemIndex: 0,
      ),
      CompletionEntry(
        word: "foo",
        matchScore: 100,
        source: csLsp,
        detail: some("fn(string)"),
        lspItemIndex: 1,
      ),
    ]
    # Select the second overload
    mgr.menu.selectedIndex = 1
    mgr.menu.hasSelection = true
    let rawJson = mgr.getSelectedRawJson()
    check rawJson.isSome
    check rawJson.get["data"].getInt == 2
    check rawJson.get["detail"].getStr == "fn(string)"

  test "updateResolvedEntry updates detail and documentation":
    let mgr = newCompletionManager()
    mgr.menu.entries = @[CompletionEntry(word: "test", matchScore: 100, source: csLsp)]
    mgr.resolvedIndex = 0

    let resolved = CompletionItem(
      label: "test",
      detail: some("fn() -> int"),
      documentation: some(%*"Documentation text"),
    )
    mgr.updateResolvedEntry(resolved)

    check mgr.menu.entries[0].detail == some("fn() -> int")
    check mgr.menu.entries[0].documentation == some("Documentation text")

  test "updateResolvedEntry is dropped when the entry no longer matches":
    # The entries were rebuilt between the request and its response, so the item
    # at resolvedIndex is now a different word. The stale result must be ignored.
    let mgr = newCompletionManager()
    mgr.menu.entries = @[CompletionEntry(word: "other", matchScore: 100, source: csLsp)]
    mgr.resolvedIndex = 0

    let resolved = CompletionItem(label: "test", detail: some("fn() -> int"))
    mgr.updateResolvedEntry(resolved)

    check mgr.menu.entries[0].detail.isNone

  test "updateResolvedEntry matches entries built from a padded label":
    # Regression: lspItemToEntry trims the leading space clangd pads onto
    # labels when building `word`, so the identity check must trim the
    # resolve response's raw label the same way or the resolved data is
    # silently dropped for items without insertText.
    let mgr = newCompletionManager()
    let item = CompletionItem(label: " replace(int first, int second)")
    mgr.menu.entries = @[lspItemToEntry(item, "rep")]
    mgr.resolvedIndex = 0

    let resolved = CompletionItem(
      label: " replace(int first, int second)", detail: some("std::string &")
    )
    mgr.updateResolvedEntry(resolved)

    check mgr.menu.entries[0].detail == some("std::string &")

  test "setLspItems stores typed items for resolve re-serialization":
    let mgr = newCompletionManager()
    mgr.menu.prefix = "te"
    mgr.setLspRequestPending(1, BufferId(1))

    let items = @[CompletionItem(label: "test", data: some(%*42))]
    mgr.setLspItems(items)

    check mgr.lspItems.len == 1
    mgr.menu.entries =
      @[CompletionEntry(word: "test", matchScore: 100, source: csLsp, lspItemIndex: 0)]
    mgr.menu.selectedIndex = 0
    mgr.menu.hasSelection = true
    let rawJson = mgr.getSelectedRawJson()
    check rawJson.isSome
    check rawJson.get["data"].getInt == 42

suite "Completion - DocPanel":
  test "updateDocPanel shows panel when documentation present":
    let mgr = newCompletionManager()
    mgr.menu.entries = @[
      CompletionEntry(
        word: "test",
        matchScore: 100,
        source: csLsp,
        documentation: some("Line 1\nLine 2\nLine 3"),
      )
    ]
    mgr.menu.selectedIndex = 0
    mgr.menu.hasSelection = true
    mgr.updateDocPanel()

    check mgr.docPanel.visible == true
    check mgr.docPanel.lines.len == 3
    check mgr.docPanel.lines[0] == "Line 1"
    check mgr.docPanel.scrollOffset == 0

  test "updateDocPanel hides panel when no documentation":
    let mgr = newCompletionManager()
    mgr.menu.entries =
      @[CompletionEntry(word: "test", matchScore: 100, source: csBuffer)]
    mgr.menu.selectedIndex = 0
    mgr.menu.hasSelection = true
    mgr.updateDocPanel()

    check mgr.docPanel.visible == false

  test "updateDocPanel hides panel without selection":
    let mgr = newCompletionManager()
    mgr.menu.entries = @[
      CompletionEntry(
        word: "test", matchScore: 100, source: csLsp, documentation: some("doc")
      )
    ]
    mgr.menu.hasSelection = false
    mgr.updateDocPanel()

    check mgr.docPanel.visible == false

  test "fitDocPanel places right of the menu, else left":
    let right = fitted(@["short doc"], PopupPosition(width: 20, height: 5), 80, 24)
    check right.position.x == 20
    let left =
      fitted(@["short doc"], PopupPosition(x: 55, width: 20, height: 5), 80, 24)
    check left.position.x == 55 - left.position.width

  test "fitDocPanel narrows the panel to the wider side":
    let long = @['d'.repeat(60)]
    let right = fitted(long, PopupPosition(x: 4, width: 42, height: 5), 80, 24)
    check (right.position.x, right.position.width) == (46, 34)
    let left = fitted(long, PopupPosition(x: 38, width: 42, height: 5), 80, 24)
    check (left.position.x, left.position.width) == (0, 38)

  test "fitDocPanel goes past the menu when both sides are too narrow":
    let docs = @["short doc"]
    # Under the cursor line 3, then over the cursor line 18
    let under =
      fitted(docs, PopupPosition(x: 16, y: 4, width: 48, height: 12), 80, 24, 0, 3)
    check under.position == PopupPosition(x: 16, y: 16, width: 22, height: 3)
    let over =
      fitted(docs, PopupPosition(x: 16, y: 6, width: 48, height: 12), 80, 24, 0, 18)
    check over.position == PopupPosition(x: 16, y: 3, width: 22, height: 3)

  test "fitDocPanel crosses the cursor line when that side has more room":
    let menu = PopupPosition(x: 16, y: 10, width: 48, height: 12)
    let docs = fitted(@["short doc"], menu, 80, 24, 0, 9)
    check docs.position == PopupPosition(x: 16, y: 6, width: 22, height: 3)

  test "fitDocPanel hides the panel without room":
    let docs = fitted(@["doc"], PopupPosition(width: 80, height: 21), 80, 24)
    check docs.position.width == 0
    var termBuffer = newBuffer(80, 24)
    renderDocPanel(termBuffer, docs)
    check termBuffer[0, 0].symbol == " "

  test "fitDocPanel covers neither the menu nor the cursor line":
    let long = @['d'.repeat(500)]
    for cursorY in 0 .. 37:
      for x in 0 .. 60:
        for gap in [CursorGap(), CursorGap(above: 3)]:
          let screen = initScreen(80, 40, 2)
          let rect = placeFittedToCursor(x, cursorY, 48, 12, 3, screen, gap)
          let menu =
            PopupPosition(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
          let pos = fitted(long, menu, 80, 40, rect.height - 2, cursorY, gap).position
          check pos.width > 0
          check pos.x >= 0 and pos.x + pos.width <= 80
          check pos.y >= 0 and pos.y + pos.height <= 38
          check pos.y + pos.height <= cursorY - gap.above or pos.y > cursorY
          check pos.x + pos.width <= menu.x or pos.x >= menu.x + menu.width or
            pos.y + pos.height <= menu.y or pos.y >= menu.y + menu.height

  test "fitDocPanel tracks the highlighted candidate's row":
    let menu = PopupPosition(width: 20, height: 12)
    check fitted(@["short doc"], menu, 80, 24, selectedRow = 3).position.y == 3

  test "fitDocPanel clamps upward when the row would overflow":
    # Three rows end above the bottom reserve of two.
    let menu = PopupPosition(width: 20, height: 12)
    check fitted(@["short doc"], menu, 80, 10, selectedRow = 8).position.y == 5

  test "renderDocPanel renders content":
    let docs = fitted(@["Hello", "World"], PopupPosition(width: 20, height: 4), 80, 24)
    check docs.position == PopupPosition(x: 20, y: 0, width: 22, height: 4)

    var termBuffer = newBuffer(80, 24)
    renderDocPanel(termBuffer, docs)

    # Border
    check termBuffer[20, 0].symbol == "┌"
    check termBuffer[41, 0].symbol == "┐"
    # Content
    check termBuffer[21, 1].symbol == "H"
    check termBuffer[21, 2].symbol == "W"
    # Bottom border
    check termBuffer[20, 3].symbol == "└"
    check termBuffer[41, 3].symbol == "┘"

  test "a narrowed panel wraps its long lines":
    # 26 columns are left of the menu's right side, 24 without the border.
    let docs = fitted(
      @['a'.repeat(50) & "END", "next"],
      PopupPosition(x: 10, width: 44, height: 5),
      80,
      24,
    )
    let pos = docs.position
    check (pos.x, pos.width, pos.height) == (54, 26, 6)

    var termBuffer = newBuffer(80, 24)
    renderDocPanel(termBuffer, docs)
    # 53 columns: the third row holds the last 5, "aaEND".
    check termBuffer[pos.x + 2, 3].symbol == "a"
    check termBuffer[pos.x + 3, 3].symbol == "E"
    check termBuffer[pos.x + 5, 3].symbol == "D"
    check termBuffer[pos.x + 1, 4].symbol == "n"
    check termBuffer[pos.x, 5].symbol == "└"

  test "the rows of a wrapped line count for the panel's height":
    let docs = fitted(@['a'.repeat(1000)], PopupPosition(width: 20, height: 5), 200, 40)
    let pos = docs.position
    check pos.height == DocPanelMaxVisibleLines + 2
    var termBuffer = newBuffer(200, 40)
    renderDocPanel(termBuffer, docs)
    check termBuffer[pos.x + pos.width - 1, pos.height - 1].symbol == "▼"

  test "renderDocPanel shows scroll indicators":
    var lines: seq[string]
    for i in 1 .. 12:
      lines.add "L" & $i
    let docs =
      fitted(lines, PopupPosition(width: 20, height: 12), 80, 24, scrollOffset = 1)

    var termBuffer = newBuffer(80, 24)
    renderDocPanel(termBuffer, docs)

    # Scroll up indicator at top-right
    check termBuffer[41, 0].symbol == "▲"
    # Scroll down indicator at bottom-right
    check termBuffer[41, 11].symbol == "▼"

suite "Completion - triggerCompletion preserves lspItems":
  test "triggerCompletion does not clear existing lspItems":
    let mgr = newCompletionManager()
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello hel")

    # Simulate LSP items already present for "he"
    mgr.triggerCompletion(buf, 0, 8)
    mgr.lspItems = @[
      CompletionItem(label: "hello", kind: some(cikFunction)),
      CompletionItem(label: "help", kind: some(cikVariable)),
    ]

    mgr.triggerCompletion(buf, 0, 9)

    # lspItems should be preserved, not cleared
    check mgr.lspItems.len == 2
    check mgr.lspItems[0].label == "hello"

  test "triggerCompletion at another word drops the lspItems and their request":
    let mgr = newCompletionManager()
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "value.he\nhe")
    mgr.triggerCompletion(buf, 0, 8)
    mgr.lspItems = @[CompletionItem(label: "help")]
    mgr.lastLspPrefix = "he"
    mgr.lastLspRequestTime = getMonoTime()
    mgr.setLspRequestPending(1, buf.id)
    check mgr.shouldSkipLspRequest("he")

    mgr.triggerCompletion(buf, 1, 2)

    check mgr.lspItems.len == 0
    check not mgr.isPendingLsp
    check not mgr.shouldSkipLspRequest("he")
    for entry in mgr.menu.entries:
      check entry.source != csLsp

  test "a resolve answer for a dropped list does not reach a buffer word":
    let mgr = newCompletionManager()
    let buf = newTextBuffer("foo\nfo\nfo")
    mgr.triggerCompletion(buf, 1, 2)
    mgr.setLspItems(@[CompletionItem(label: "foo")])
    mgr.resolvedIndex = 0

    mgr.triggerCompletion(buf, 2, 2)
    require mgr.menu.entries.len == 1
    mgr.updateResolvedEntry(CompletionItem(label: "foo", detail: some("proc")))

    check mgr.menu.entries[0].source == csBuffer
    check mgr.menu.entries[0].detail.isNone

  test "a word at the same column that does not extend the asked text drops them":
    # Asked for "fo"; the user then erased it and typed "b" in its place.
    let mgr = newCompletionManager()
    let buf = newTextBuffer("print(fo)")
    mgr.triggerCompletion(buf, 0, 8)
    mgr.lspItems = @[CompletionItem(label: "bar")]
    mgr.lastLspPrefix = "fo"
    for _ in 0 ..< 2:
      discard buf.deleteChar(BufferPosition(line: 0, column: 6))
    discard buf.insertText(BufferPosition(line: 0, column: 6), "b")

    mgr.triggerCompletion(buf, 0, 7)

    check mgr.lspItems.len == 0
    for entry in mgr.menu.entries:
      check entry.source != csLsp

  test "triggerCompletion uses lspItems for filtering when present":
    let mgr = newCompletionManager()
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "tes")

    # Set LSP items first
    mgr.triggerCompletion(buf, 0, 3)
    mgr.lspItems = @[
      CompletionItem(label: "test", kind: some(cikFunction), detail: some("fn()")),
      CompletionItem(label: "testing", kind: some(cikVariable)),
    ]

    mgr.triggerCompletion(buf, 0, 3)

    # Should show LSP items since lspItems is not empty
    check mgr.state == csActive
    check mgr.menu.entries.len == 2
    check mgr.menu.entries[0].source == csLsp

suite "Completion - renderCompletionPopup with multibyte characters":
  test "Multibyte word truncated correctly by display width":
    # contentWidth=5 cells, "日本語テスト" is 6 CJK runes × 2 cells = 12 cells.
    # Truncation must be display-width aware: fit as many wide clusters as
    # possible followed by "…". Two "日本" clusters (4 cells) + "…" (1 cell)
    # = 5 cells fits exactly. Slicing by rune index would keep 4 CJK runes and
    # overflow to 9 cells.
    let menu = CompletionMenu(
      entries: @[
        CompletionEntry(word: "日本語テスト", matchScore: 100, source: csBuffer)
      ],
      selectedIndex: 0,
      hasSelection: false,
      scrollOffset: 0,
      maxVisible: 10,
    )
    let pos = PopupPosition(x: 0, y: 0, width: 5, height: 1)

    var termBuffer = newBuffer(80, 24)
    renderCompletionPopup(termBuffer, menu, pos, showBorder = false)

    check termBuffer[0, 0].symbol == "日"
    check termBuffer[2, 0].symbol == "本"
    check termBuffer[4, 0].symbol == "…"

  test "ASCII word truncates on display width":
    let menu = CompletionMenu(
      entries: @[CompletionEntry(word: "longword", matchScore: 100, source: csBuffer)],
      selectedIndex: 0,
      hasSelection: false,
      scrollOffset: 0,
      maxVisible: 10,
    )
    # contentWidth=5: "longword" (8 cells > 5) → "long…"
    let pos = PopupPosition(x: 0, y: 0, width: 5, height: 1)

    var termBuffer = newBuffer(80, 24)
    renderCompletionPopup(termBuffer, menu, pos, showBorder = false)

    check termBuffer[0, 0].symbol == "l"
    check termBuffer[1, 0].symbol == "o"
    check termBuffer[2, 0].symbol == "n"
    check termBuffer[3, 0].symbol == "g"
    check termBuffer[4, 0].symbol == "…"

  test "Wide char word writes continuation cell to prevent ghost":
    # When the popup contains wide (2-col) characters, the cell at x+1 must
    # be an empty continuation cell — otherwise celina's diff can't detect
    # that column when the popup closes, leaving a half-character residual
    # on terminal.
    let menu = CompletionMenu(
      entries: @[CompletionEntry(word: "日本語", matchScore: 100, source: csBuffer)],
      selectedIndex: 0,
      hasSelection: false,
      scrollOffset: 0,
      maxVisible: 10,
    )
    let pos = PopupPosition(x: 0, y: 0, width: 10, height: 1)

    var termBuffer = newBuffer(80, 24)
    renderCompletionPopup(termBuffer, menu, pos, showBorder = false)

    # Main cells hold the wide char symbol
    check termBuffer[0, 0].symbol == "日"
    check termBuffer[2, 0].symbol == "本"
    check termBuffer[4, 0].symbol == "語"
    # Continuation cells are empty strings with the same style as the main cell
    check termBuffer[1, 0].symbol == ""
    check termBuffer[1, 0].style == termBuffer[0, 0].style
    check termBuffer[3, 0].symbol == ""
    check termBuffer[3, 0].style == termBuffer[2, 0].style
    check termBuffer[5, 0].symbol == ""
    check termBuffer[5, 0].style == termBuffer[4, 0].style

  test "Wide char detail writes continuation cell":
    let menu = CompletionMenu(
      entries: @[
        CompletionEntry(
          word: "abc", detail: some("日本"), matchScore: 100, source: csBuffer
        )
      ],
      selectedIndex: 0,
      hasSelection: false,
      scrollOffset: 0,
      maxVisible: 10,
    )
    # Wide popup so detail fits: word "abc" (3) + gap (3) + detail "日本" (4) = 10
    let pos = PopupPosition(x: 0, y: 0, width: 12, height: 1)

    var termBuffer = newBuffer(80, 24)
    renderCompletionPopup(termBuffer, menu, pos, showBorder = false)

    # Find the detail chars — they come after the word and the separator gap.
    # The exact column depends on layout, but continuation cells must exist
    # wherever wide chars are placed.
    for x in 0 ..< pos.width:
      if termBuffer[x, 0].symbol == "日":
        check termBuffer[x + 1, 0].symbol == ""
        check termBuffer[x + 1, 0].style == termBuffer[x, 0].style
      elif termBuffer[x, 0].symbol == "本":
        check termBuffer[x + 1, 0].symbol == ""
        check termBuffer[x + 1, 0].style == termBuffer[x, 0].style

  test "renderDocPanel wide char writes continuation cell":
    let docs = fitted(@["日本語"], PopupPosition(width: 20, height: 3), 80, 24)

    var termBuffer = newBuffer(80, 24)
    renderDocPanel(termBuffer, docs)

    # Content starts at (21, 1) because of border
    check termBuffer[21, 1].symbol == "日"
    check termBuffer[22, 1].symbol == ""
    check termBuffer[22, 1].style == termBuffer[21, 1].style
    check termBuffer[23, 1].symbol == "本"
    check termBuffer[24, 1].symbol == ""
    check termBuffer[24, 1].style == termBuffer[23, 1].style

suite "Completion - expandSnippet":
  test "Plain text passes through with cursor at end":
    let (text, offset) = expandSnippet("hello")
    check text == "hello"
    check offset == 5

  test "$0 marks the final cursor stop":
    let (text, offset) = expandSnippet("vec![$0]")
    check text == "vec![]"
    check offset == 5

  test "${0} braces form of the final stop":
    let (text, offset) = expandSnippet("a${0}b")
    check text == "ab"
    check offset == 1

  test "Numbered placeholder keeps its default text":
    let (text, offset) = expandSnippet("foo(${1:bar})")
    check text == "foo(bar)"
    # No $0, so cursor goes to the lowest-numbered stop ($1 = start of "bar")
    check offset == 4

  test "Bare $n becomes empty":
    let (text, offset) = expandSnippet("if $1:")
    check text == "if :"
    check offset == 3

  test "$0 preferred over numbered stops":
    let (text, offset) = expandSnippet("${1:a}$0${2:b}")
    check text == "ab"
    check offset == 1

  test "Escapes are unescaped":
    let (text, offset) = expandSnippet("price: \\$5")
    check text == "price: $5"
    check offset == 9

  test "Nested placeholder defaults are expanded":
    let (text, _) = expandSnippet("${1:${2:inner}}")
    check text == "inner"

  test "No stops puts cursor at end":
    let (text, offset) = expandSnippet("abc")
    check text == "abc"
    check offset == 3

  test "A $0 nested inside a placeholder default wins the cursor":
    # The $0 lives inside the ${1:...} default; the cursor must land on it
    # (between "foo" and "bar"), not at the start of the placeholder.
    let (text, offset) = expandSnippet("${1:foo$0bar}")
    check text == "foobar"
    check offset == 3

  test "An overflowing tabstop number is ignored, not a crash":
    # A pathological digit run would overflow parseInt; it must be swallowed and
    # treated as no stop rather than raising out of the commit path.
    let (text, offset) = expandSnippet("${999999999999999999999:x}")
    check text == "x"
    check offset == 1

  test "A bare $VAR variable drops to empty, not a literal $name":
    # We don't expand snippet variables; $TM_FILENAME must vanish rather than
    # leaking a stray "$TM_FILENAME" into the buffer.
    let (text, offset) = expandSnippet("log($TM_FILENAME)")
    check text == "log()"
    check offset == 5

  test "An unknown ${VAR} drops to its default or empty":
    check expandSnippet("${TM_SELECTED_TEXT}").text == ""
    check expandSnippet("name: ${UNKNOWN:fallback}").text == "name: fallback"

  test "Deeply nested placeholders are cut off, not a stack overflow":
    # A hostile snippet can nest `${1:...}` without bound; recursion must stop
    # at a fixed depth and keep the rest as literal text.
    var body = "leaf"
    for _ in 0 ..< 10000:
      body = "${1:" & body & "}"
    let (text, _) = expandSnippet(body)
    check text.contains("leaf")
    # Past the depth cap the remaining nested markers stay literal.
    check text.contains("${1:")

suite "Completion - expandSnippetWithStops":
  test "clangd-style multi-parameter placeholders":
    let (text, stops) = expandSnippetWithStops(
      "replace(${1:size_type pos}, ${2:size_type n1}, ${3:const char *s})"
    )
    check text == "replace(size_type pos, size_type n1, const char *s)"
    check stops.len == 3
    check stops[0] == SnippetStopOffset(num: 1, offset: 8, len: 13)
    check stops[1] == SnippetStopOffset(num: 2, offset: 23, len: 12)
    check stops[2] == SnippetStopOffset(num: 3, offset: 37, len: 13)

  test "rust-analyzer-style placeholder plus final stop":
    let (text, stops) = expandSnippetWithStops("push(${1:ch});$0")
    check text == "push(ch);"
    check stops ==
      @[
        SnippetStopOffset(num: 1, offset: 5, len: 2),
        SnippetStopOffset(num: 0, offset: 9, len: 0),
      ]

  test "$0 sorts last even when written first":
    let (text, stops) = expandSnippetWithStops("$0${2:b}${1:a}")
    check text == "ba"
    check stops.len == 3
    check stops[0].num == 1
    check stops[1].num == 2
    check stops[2].num == 0

  test "Bare $n records a zero-length stop":
    let (text, stops) = expandSnippetWithStops("if $1:")
    check text == "if :"
    check stops == @[SnippetStopOffset(num: 1, offset: 3, len: 0)]

  test "Mirror stops keep only the first occurrence":
    let (text, stops) = expandSnippetWithStops("${1:a} $1 ${1:b}")
    check text == "a  b"
    check stops == @[SnippetStopOffset(num: 1, offset: 0, len: 1)]

  test "Nested placeholder stops are lifted to outer coordinates":
    let (text, stops) = expandSnippetWithStops("${1:${2:inner}}")
    check text == "inner"
    check stops ==
      @[
        SnippetStopOffset(num: 1, offset: 0, len: 5),
        SnippetStopOffset(num: 2, offset: 0, len: 5),
      ]

  test "Multi-line body offsets count the newline as one rune":
    let (text, stops) = expandSnippetWithStops("for ${1:x} {\n\t$0\n}")
    check text == "for x {\n\t\n}"
    check stops ==
      @[
        SnippetStopOffset(num: 1, offset: 4, len: 1),
        SnippetStopOffset(num: 0, offset: 9, len: 0),
      ]

  test "Wide-rune defaults use rune offsets and lengths":
    let (text, stops) = expandSnippetWithStops("名前(${1:値})")
    check text == "名前(値)"
    check stops == @[SnippetStopOffset(num: 1, offset: 3, len: 1)]

  test "No stops yields an empty list":
    let (text, stops) = expandSnippetWithStops("abc")
    check text == "abc"
    check stops.len == 0

  test "${n} brace form without default records a zero-length stop":
    let (text, stops) = expandSnippetWithStops("a${1}b")
    check text == "ab"
    check stops == @[SnippetStopOffset(num: 1, offset: 1, len: 0)]

suite "Completion - LSP filterText/sortText":
  test "Items are kept by filterText, not insertText":
    let mgr = newCompletionManager()
    # label/filterText match the prefix but insertText does not.
    mgr.lspItems = @[
      CompletionItem(
        label: "myField", filterText: some("myField"), insertText: some("this.myField")
      )
    ]
    let entries = mgr.filterAndSortEntries("myF")
    check entries.len == 1
    check entries[0].word == "this.myField"

  test "Ordering follows sortText, not client matchScore":
    let mgr = newCompletionManager()
    # "alpha" is a better prefix match, but sortText ranks "beta" first.
    mgr.lspItems = @[
      CompletionItem(label: "alpha", sortText: some("zzz")),
      CompletionItem(label: "beta", sortText: some("aaa")),
    ]
    let entries = mgr.filterAndSortEntries("")
    check entries.len == 2
    check entries[0].word == "beta"
    check entries[1].word == "alpha"

suite "Completion - snippet display label":
  test "Snippet items display the label, not the raw snippet body":
    # With snippetSupport enabled the server returns the snippet body in
    # insertText; `word` keeps it for insertion but the popup must show the clean
    # label instead of placeholder syntax like `println!($0)`.
    let item = CompletionItem(
      label: "println!",
      insertText: some("println!($0)"),
      insertTextFormat: some(InsertTextFormat.itfSnippet),
    )
    let entry = lspItemToEntry(item, "pr")
    check entry.isSnippet
    check entry.word == "println!($0)" # raw body, used for insertion
    check entry.label == "println!"
    check entry.displayText == "println!" # what the popup renders

  test "Buffer entries with no label fall back to the word for display":
    let entry = CompletionEntry(word: "template", source: csBuffer)
    check entry.displayText == "template"

suite "Completion - renderCompletionPopup narrow width":
  test "Narrow popup width does not crash (word only)":
    let menu = CompletionMenu(
      entries: @[CompletionEntry(word: "println", matchScore: 100, source: csBuffer)],
      selectedIndex: 0,
      hasSelection: true,
      scrollOffset: 0,
      maxVisible: 10,
    )
    var termBuffer = newBuffer(80, 24)
    for w in [0, 1, 2, 3, 4]:
      let pos = PopupPosition(x: 0, y: 0, width: w, height: 3)
      renderCompletionPopup(termBuffer, menu, pos, showBorder = true)
      renderCompletionPopup(termBuffer, menu, pos, showBorder = false)

  test "Narrow popup width does not crash (word + detail)":
    let menu = CompletionMenu(
      entries: @[
        CompletionEntry(
          word: "println", matchScore: 100, source: csLsp, detail: some("fn(args)")
        )
      ],
      selectedIndex: 0,
      hasSelection: true,
      scrollOffset: 0,
      maxVisible: 10,
    )
    var termBuffer = newBuffer(80, 24)
    for w in [0, 1, 2, 3, 4, 8]:
      let pos = PopupPosition(x: 0, y: 0, width: w, height: 3)
      renderCompletionPopup(termBuffer, menu, pos, showBorder = true)

  test "Multibyte word/detail truncate without crashing":
    let menu = CompletionMenu(
      entries: @[
        CompletionEntry(
          word: "あいうえおかき",
          matchScore: 100,
          source: csLsp,
          detail: some("さしすせそ"),
        )
      ],
      selectedIndex: 0,
      hasSelection: true,
      scrollOffset: 0,
      maxVisible: 10,
    )
    var termBuffer = newBuffer(80, 24)
    for w in [4, 6, 8, 10]:
      let pos = PopupPosition(x: 0, y: 0, width: w, height: 3)
      renderCompletionPopup(termBuffer, menu, pos, showBorder = true)

suite "Completion - display-width sizing (CJK/wide chars)":
  test "calculateMaxWordWidth reports display cells for CJK words":
    # "テスト" = 3 CJK runes × 2 cells = 6 cells; "abc" = 3 cells.
    let entries = @[
      CompletionEntry(word: "abc", matchScore: 100, source: csBuffer),
      CompletionEntry(word: "テスト", matchScore: 90, source: csBuffer),
    ]
    check calculateMaxWordWidth(entries) == 6

  test "calculateMaxWordWidth mixes ASCII and CJK by display width":
    # "hello世界" = 5 ASCII + 2 CJK × 2 = 9 cells; "abcdefgh" = 8 cells.
    let entries = @[
      CompletionEntry(word: "abcdefgh", matchScore: 100, source: csBuffer),
      CompletionEntry(word: "hello世界", matchScore: 90, source: csBuffer),
    ]
    check calculateMaxWordWidth(entries) == 9

  test "calculateMaxDetailWidth reports display cells for CJK details":
    # "文字列" = 6 cells; "int" = 3 cells.
    let entries = @[
      CompletionEntry(word: "a", matchScore: 100, source: csLsp, detail: some("int")),
      CompletionEntry(
        word: "b", matchScore: 90, source: csLsp, detail: some("文字列")
      ),
    ]
    check calculateMaxDetailWidth(entries) == 6

  test "fitDocPanel sizes contentWidth by display cells":
    # Two lines; widest is 20 CJK runes × 2 = 40 cells. Below DocPanelMaxWidth (60).
    var wide = ""
    for _ in 0 ..< 20:
      wide.add("あ")
    let pos = fitted(
      @["short", wide], PopupPosition(x: 0, y: 0, width: 20, height: 5), 200, 24
    ).position

    # popupWidth = contentWidth + 2 (border); contentWidth = 40 + PopupPadding.
    check pos.width == 40 + PopupPadding + 2

  test "fitDocPanel clamps CJK content at DocPanelMaxWidth":
    # 40 CJK runes × 2 = 80 cells + padding would exceed DocPanelMaxWidth (60).
    var wide = ""
    for _ in 0 ..< 40:
      wide.add("あ")
    let pos =
      fitted(@[wide], PopupPosition(x: 0, y: 0, width: 20, height: 5), 200, 24).position

    check pos.width == DocPanelMaxWidth + 2

suite "Completion - truncation display-width boundaries":
  test "CJK word that exactly fits is not truncated":
    # "日本" = 4 cells; contentWidth = 4 → no truncation, no ellipsis.
    let menu = CompletionMenu(
      entries: @[CompletionEntry(word: "日本", matchScore: 100, source: csBuffer)],
      selectedIndex: 0,
      hasSelection: false,
      scrollOffset: 0,
      maxVisible: 10,
    )
    let pos = PopupPosition(x: 0, y: 0, width: 4, height: 1)

    var termBuffer = newBuffer(80, 24)
    renderCompletionPopup(termBuffer, menu, pos, showBorder = false)

    check termBuffer[0, 0].symbol == "日"
    check termBuffer[2, 0].symbol == "本"

  test "CJK word one cell over the limit becomes ellipsis-terminated":
    # "日本語" = 6 cells; contentWidth = 5 → "日" (2) + "…" (1) fits in 3 cells,
    # but "日本" (4) + "…" would be 5 cells which fits exactly.
    let menu = CompletionMenu(
      entries: @[CompletionEntry(word: "日本語", matchScore: 100, source: csBuffer)],
      selectedIndex: 0,
      hasSelection: false,
      scrollOffset: 0,
      maxVisible: 10,
    )
    let pos = PopupPosition(x: 0, y: 0, width: 5, height: 1)

    var termBuffer = newBuffer(80, 24)
    renderCompletionPopup(termBuffer, menu, pos, showBorder = false)

    check termBuffer[0, 0].symbol == "日"
    check termBuffer[2, 0].symbol == "本"
    check termBuffer[4, 0].symbol == "…"

  test "CJK word truncates before overflowing wide cluster":
    # contentWidth = 3, wide next cluster (2 cells) + ellipsis (1) = 3 fits but
    # only "日" (2) + "…" (1) is placeable without splitting a wide char.
    let menu = CompletionMenu(
      entries: @[CompletionEntry(word: "日本語", matchScore: 100, source: csBuffer)],
      selectedIndex: 0,
      hasSelection: false,
      scrollOffset: 0,
      maxVisible: 10,
    )
    let pos = PopupPosition(x: 0, y: 0, width: 3, height: 1)

    var termBuffer = newBuffer(80, 24)
    renderCompletionPopup(termBuffer, menu, pos, showBorder = false)

    check termBuffer[0, 0].symbol == "日"
    check termBuffer[2, 0].symbol == "…"

  test "CJK detail truncates by display width, not rune count":
    # Word "a" (1 cell) + gap DetailSeparator; detail "型情報表示" = 10 cells.
    # Popup wide enough for word, gap, then a small detail slot forces truncation.
    let menu = CompletionMenu(
      entries: @[
        CompletionEntry(
          word: "a", matchScore: 100, source: csLsp, detail: some("型情報表示")
        )
      ],
      selectedIndex: 0,
      hasSelection: false,
      scrollOffset: 0,
      maxVisible: 10,
    )
    # word 1 + gap 2 + detail slot 5 = 8 cells total content
    let pos = PopupPosition(x: 0, y: 0, width: 8, height: 1)

    var termBuffer = newBuffer(80, 24)
    renderCompletionPopup(termBuffer, menu, pos, showBorder = false)

    # Word at col 0, gap fills cols 1..2, detail begins at col 3.
    check termBuffer[0, 0].symbol == "a"
    # First CJK detail cluster occupies cols 3-4 (wide), second at 5-6, "…" at 7.
    check termBuffer[3, 0].symbol == "型"
    check termBuffer[5, 0].symbol == "情"
    check termBuffer[7, 0].symbol == "…"

suite "Completion - moerc.toml schema":
  const MoercContent = """
[Standard]
number = true
colorMode = "256"

[Lsp.Completion]
enable = true
"""

  proc newMoercBuffer(): TextBuffer =
    newTextBuffer(MoercContent, some(getTempDir() / "moerc.toml"))

  proc words(mgr: CompletionManager): seq[string] =
    for e in mgr.menu.entries:
      result.add e.word

  test "Only a moerc.toml buffer completes config keys":
    let buf = newTextBuffer(MoercContent, some(getTempDir() / "other.toml"))
    let mgr = newCompletionManager()
    mgr.triggerCompletion(buf, 1, 4)
    check "number" notin mgr.words

  test "Key names complete inside their section":
    let buf = newMoercBuffer()
    let mgr = newCompletionManager()
    # Cursor after "numb" on the `number = true` line.
    mgr.triggerCompletion(buf, 1, 4)
    check mgr.isActive
    check mgr.menu.entries[0].word == "number"
    check mgr.menu.entries[0].source == csConfigSchema
    check mgr.menu.entries[0].detail == some("bool")

  test "Section names complete in a header":
    let buf = newTextBuffer("[Sta", some(getTempDir() / "moerc.toml"))
    let mgr = newCompletionManager()
    mgr.triggerCompletion(buf, 0, 4)
    check "Standard" in mgr.words
    check "StartUp.FileOpen" in mgr.words

  test "A dotted header completes the sub-table alone":
    let buf = newTextBuffer("[Lsp.Compl", some(getTempDir() / "moerc.toml"))
    let mgr = newCompletionManager()
    mgr.triggerCompletion(buf, 0, 10)
    check mgr.menu.entries[0].word == "Completion"
    check mgr.menu.entries[0].label == "Lsp.Completion"

  test "A dotted header retains schema candidates after an LSP response":
    let buf = newTextBuffer("[Lsp.Compl", some(getTempDir() / "moerc.toml"))
    let mgr = newCompletionManager()
    mgr.updateCompletionContext(buf, 0, 10, true)
    mgr.triggerCompletion(buf, 0, 10)
    for items in [
      @[CompletionItem(label: "Completion"), CompletionItem(label: "CompleteOther")],
      newSeq[CompletionItem](),
    ]:
      mgr.setLspItems(items)
      require mgr.menu.entries.len > 0
      check mgr.menu.entries[0].word == "Completion"
      check mgr.menu.entries[0].source == csConfigSchema
      check mgr.menu.entries.filterIt(it.word == "Completion").len == 1
      for entry in mgr.menu.entries:
        check entry.source != csBuffer
        check entry.source != csKeyword

  test "An array element shaped like a header is not one":
    # `[[1]]` inside a multi-line array is an element, not a section.
    let buf = newTextBuffer(
      "[Standard]\nbookmarkMarker = [\n  [[1]]\n]\nnumb",
      some(getTempDir() / "moerc.toml"),
    )
    let mgr = newCompletionManager()
    mgr.triggerCompletion(buf, 4, 4)
    check "number" in mgr.words

  test "Enum values complete inside the quotes":
    let buf =
      newTextBuffer("[Standard]\ncolorMode = \"25", some(getTempDir() / "moerc.toml"))
    let mgr = newCompletionManager()
    mgr.triggerCompletion(buf, 1, 15)
    check "256\"" in mgr.words

  test "Schema entries outrank buffer words":
    let buf = newMoercBuffer()
    let mgr = newCompletionManager()
    # "colorMode" is both a schema key and a word of the buffer; it must be
    # offered once, from the schema.
    mgr.triggerCompletion(buf, 2, 5)
    let hits = mgr.menu.entries.filterIt(it.word == "colorMode")
    check hits.len == 1
    check hits[0].source == csConfigSchema

  test "Re-analyzing at a new position replaces the candidates":
    # `[Lsp.Compl` offers "Completion" alone, relative to the typed `Lsp.`
    # head, so candidates only fit the position they were collected at. Every
    # path that filters an open popup after the cursor moved must recollect
    # them rather than re-filter the cached list.
    let mgr = newCompletionManager()
    mgr.triggerCompletion(
      newTextBuffer("[Lsp.Compl", some(getTempDir() / "moerc.toml")), 0, 10
    )
    check mgr.menu.entries[0].word == "Completion"

    let buf = newTextBuffer("[Lsp", some(getTempDir() / "moerc.toml"))
    mgr.refreshSchemaEntries(buf, 0, 4)
    mgr.updateFilter("Lsp")
    check "Lsp.Completion" in mgr.words
    check "Completion" notin mgr.words

  test "An element of a multi-line array is not read as a section header":
    # The `["a", "b"]` line looks bracketed, so mistaking it for a header
    # would leave the key completion looking up an unknown section.
    let buf = newTextBuffer(
      "[Highlight]\nreservedWord = [\n  [\"a\", \"b\"]\n]\ncurr",
      some(getTempDir() / "moerc.toml"),
    )
    let mgr = newCompletionManager()
    mgr.triggerCompletion(buf, 4, 4)
    check "currentLine" in mgr.words

  test "A space after the bracket still completes the sub-table":
    let buf = newTextBuffer("[ Lsp.Compl", some(getTempDir() / "moerc.toml"))
    let mgr = newCompletionManager()
    mgr.triggerCompletion(buf, 0, 11)
    check mgr.menu.entries[0].word == "Completion"
    check mgr.menu.entries[0].label == "Lsp.Completion"

  test "A quoted value is not offered twice":
    # "256" is both a schema value and a word of the buffer. The schema
    # candidate carries the closing quote, so offering the buffer word beside
    # it would insert an unterminated string.
    let buf = newTextBuffer(
      "[Standard]\ncolorMode = \"256\"\ncolorMode = \"25",
      some(getTempDir() / "moerc.toml"),
    )
    let mgr = newCompletionManager()
    mgr.triggerCompletion(buf, 2, 15)
    check "256\"" in mgr.words
    check "256" notin mgr.words

  test "A key is not offered inside a multi-line array":
    let buf = newTextBuffer(
      "[Highlight]\nreservedWord = [\n  \"reserv", some(getTempDir() / "moerc.toml")
    )
    let mgr = newCompletionManager()
    mgr.triggerCompletion(buf, 2, 9)
    # The array element is still a buffer word; what must not appear is the
    # schema key, which would be written as a bare key inside the array.
    check mgr.schemaEntries.len == 0

  test "The key completes again once the array closes":
    let buf = newTextBuffer(
      "[Highlight]\nreservedWord = [\"a\"]\nreserv", some(getTempDir() / "moerc.toml")
    )
    let mgr = newCompletionManager()
    mgr.triggerCompletion(buf, 2, 6)
    check mgr.menu.entries[0].word == "reservedWord"
    check mgr.menu.entries[0].source == csConfigSchema

  test "Cancelling drops the schema entries":
    let buf = newMoercBuffer()
    let mgr = newCompletionManager()
    mgr.triggerCompletion(buf, 1, 4)
    mgr.cancelCompletion()
    check mgr.schemaEntries.len == 0

  test "A header still being typed does not swallow the sections below it":
    # `[Hook` has an unmatched bracket. Counting it as an open array would
    # hide every section below it until the `]` was typed.
    let buf =
      newTextBuffer("[Hook\n\n[Highlight]\ncurr", some(getTempDir() / "moerc.toml"))
    let mgr = newCompletionManager()
    mgr.triggerCompletion(buf, 3, 4)
    check "currentLine" in mgr.words

  test "An unclosed array stops at the next section header":
    # An unclosed `[` leaves an array open; the next header the schema knows
    # closes it, so one unfinished value cannot take the rest of the file.
    let buf = newTextBuffer(
      "[Standard]\nbookmarkMarker = [\n\n[Highlight]\ncurr",
      some(getTempDir() / "moerc.toml"),
    )
    let mgr = newCompletionManager()
    mgr.triggerCompletion(buf, 4, 4)
    check "currentLine" in mgr.words

  test "An array element shaped like a header does not close the array":
    # Only a schema-known section closes an open array; `[1]` is an element.
    let buf = newTextBuffer(
      "[Highlight]\nreservedWord = [\n  [1],\n  curr", some(getTempDir() / "moerc.toml")
    )
    let mgr = newCompletionManager()
    mgr.triggerCompletion(buf, 3, 6)
    check "currentLine" notin mgr.words

  test "A quoted name holding = is still a header being typed":
    # `[KeyMapping."a=b"` has a `=`, but inside a string: it is still a
    # half-typed header, not an assignment.
    let buf = newTextBuffer(
      "[KeyMapping.\"a=b\"\n\n[Highlight]\ncurr", some(getTempDir() / "moerc.toml")
    )
    let mgr = newCompletionManager()
    mgr.triggerCompletion(buf, 3, 4)
    check "currentLine" in mgr.words

  test "A multi-line array below a half-typed header still reads as one":
    # The guard only skips lines that cannot open an array; a `key = [` below
    # one still opens it.
    let buf = newTextBuffer(
      "[Hook\n\n[Highlight]\nreservedWord = [\n  curr",
      some(getTempDir() / "moerc.toml"),
    )
    let mgr = newCompletionManager()
    mgr.triggerCompletion(buf, 4, 6)
    check "currentLine" notin mgr.words

  test "An array header does not offer single-table sections":
    let single = newTextBuffer("[Lsp.", some(getTempDir() / "moerc.toml"))
    let mgrSingle = newCompletionManager()
    mgrSingle.triggerCompletion(single, 0, 5)
    check "Completion" in mgrSingle.words
    let arrayed = newTextBuffer("[[Lsp.", some(getTempDir() / "moerc.toml"))
    let mgrArray = newCompletionManager()
    mgrArray.triggerCompletion(arrayed, 0, 6)
    check "Completion" notin mgrArray.words

  test "A dynamic section header closes an open array":
    # `[Lsp.python]` is caller-defined, but its parent `Lsp` is known, which
    # is enough to end the value above it.
    let buf = newTextBuffer(
      "[Standard]\nbookmarkMarker = [\n\n[Lsp.python]\ncommand",
      some(getTempDir() / "moerc.toml"),
    )
    let mgr = newCompletionManager()
    mgr.triggerCompletion(buf, 4, 7)
    check "number" notin mgr.words

  test "A quoted section header ends the section above it":
    for header in ["[Lsp.\"vue.js\"]", "[Lsp.\"vue.js\".Hover]"]:
      checkpoint header
      let buf = newTextBuffer(
        "[Standard]\ntabStop = 2\n\n" & header & "\nnumb",
        some(getTempDir() / "moerc.toml"),
      )
      let mgr = newCompletionManager()
      mgr.triggerCompletion(buf, 4, 4)
      check "number" notin mgr.words

suite "Completion - shell variables after $":
  proc shellBuffer(text: string, language = langBash): TextBuffer =
    result = newTextBuffer(text)
    result.language = language

  proc words(mgr: CompletionManager): seq[string] =
    mgr.menu.entries.mapIt(it.word)

  setup:
    putEnv("MOE_TEST_SHELL_VAR", "1")
  teardown:
    delEnv("MOE_TEST_SHELL_VAR")

  test "Only variable names follow $":
    let buf = shellBuffer("MOE_TEST_LOCAL=1\nmoe_word 1moe\necho $MOE")
    let mgr = newCompletionManager()
    mgr.triggerCompletion(buf, 2, 9, langBash)
    check mgr.inShellVariable
    check mgr.words[0] == "MOE_TEST_LOCAL"
    check "moe_word" in mgr.words
    check "1moe" notin mgr.words
    check "MOE" notin mgr.words
    check "MOE_TEST_SHELL_VAR" in mgr.words
    check mgr.menu.entries.allIt(it.source == csVariable)

  test "No keyword is offered after $":
    let buf = shellBuffer("echo $i")
    let mgr = newCompletionManager()
    mgr.triggerCompletion(buf, 0, 7, langBash)
    check "if" notin mgr.words

  test "A keyword the buffer has only as one is not offered after $":
    let text = "if true; then\n  echo --type=a\nelse\n  exit 1\nfi\necho $"
    for language in [langBash, langZsh]:
      let buf = shellBuffer(text & "e", language)
      let mgr = newCompletionManager()
      mgr.triggerCompletion(buf, 5, 7, language)
      for word in ["echo", "else", "exit", "then", "true", "if", "fi", "type"]:
        check word notin mgr.allWords

  test "A keyword the buffer uses as a variable is offered after $":
    for use in [
      "time=1", "time+=1", "echo $time", "echo ${time}", "x=${time:-1}", "time[0]=1",
      "for time in a b; do", "read time", "read -r time", "local time",
      "f() {local time", "typeset -gA time", "readonly -a time", "echo ${#time}",
      "echo ${!time}", "echo $+time", "echo ${+time}", "echo ${(k)time}",
      "echo ${(U)^time}",
    ]:
      checkpoint use
      let buf = shellBuffer(use & "\necho $ti")
      let mgr = newCompletionManager()
      mgr.triggerCompletion(buf, 1, 8, langBash)
      check "time" in mgr.words

  test "A keyword that only looks declared is not offered after $":
    for text in [
      "xfor time", "x-read time", "for -- x time", "read; time", "-r time", "(k)time",
      "{(k)time", "#time", "echo time", " time", "read\ntime",
    ]:
      checkpoint text
      let buf = shellBuffer(text & "\necho $ti")
      let mgr = newCompletionManager()
      mgr.triggerCompletion(buf, buf.len - 1, 8, langBash)
      check "time" notin mgr.words

  test "Edits beside a keyword change whether it is offered":
    let
      buf = shellBuffer("")
      mgr = newCompletionManager()
    buf.setChangeMadeHook(
      proc(b: TextBuffer, change: BufferChange) =
        mgr.followWords(b, change)
    )
    proc offered(): bool =
      mgr.triggerCompletion(buf, 1, 8, langBash)
      "time" in mgr.words

    proc insert(col: int, text: string) =
      discard buf.insertText(BufferPosition(line: 0, column: col), text)

    proc delete(first, last: int) =
      discard buf.deleteRange(
        BufferPosition(line: 0, column: first), BufferPosition(line: 0, column: last)
      )

    insert(0, "a time b\necho $ti")
    check not offered()
    insert(6, "=") # a time= b
    check offered()
    insert(6, "+") # a time+= b
    check offered()
    insert(7, "x") # a time+x= b
    check not offered()
    delete(7, 7)
    check offered()
    delete(6, 7) # a time b
    check not offered()
    insert(2, "{") # a {time b
    check not offered()
    insert(2, "$") # a ${time b
    check offered()
    insert(3, "x") # a $x{time b
    check not offered()
    delete(3, 3)
    check offered()
    insert(8, "s") # a ${times b
    check not offered()
    delete(8, 8)
    check offered()
    delete(2, 3) # a time b
    check not offered()
    check mgr.wordScans == 1

  test "Random edits keep the keywords a scan finds used as variables":
    const Pieces = [
      "if", "time", "$", "{", "=", "+", "-", " ", "x", "é", "for ", "readonly", " -r ",
      "(k)", "#", "[",
    ]
    var r = initRand(3895)
    let
      buf = shellBuffer("")
      mgr = newCompletionManager()
    buf.setChangeMadeHook(
      proc(b: TextBuffer, change: BufferChange) =
        mgr.followWords(b, change)
    )
    discard buf.insertText(BufferPosition(line: 0, column: 0), "echo $\n$time if=")
    mgr.triggerCompletion(buf, 0, 6, langBash)
    var used = 0
    for step in 0 ..< 1000:
      let
        chars = buf.getLine(1).charLen
        col = r.rand(chars)
        at = BufferPosition(line: 1, column: col)
      if chars > 0 and (chars > 40 or r.rand(1) == 0):
        let last = min(chars - 1, col + r.rand(2))
        discard buf.deleteRange(at, BufferPosition(line: 1, column: last))
      else:
        discard buf.insertText(at, Pieces[r.rand(Pieces.high)])
      mgr.triggerCompletion(buf, 0, 6, langBash)
      let scanned = newCompletionManager()
      scanned.triggerCompletion(buf, 0, 6, langBash)
      checkpoint buf.getLine(1).escape
      check mgr.allWords.toHashSet == scanned.allWords.toHashSet
      if "time" in mgr.allWords or "if" in mgr.allWords:
        inc used
    check used in 1 ..< 1000
    check mgr.wordScans == 1

  test "The buffer's words come above the environment's":
    let buf = shellBuffer("MOE_TEST_SHELL_ZZZ\necho ${MOE_TEST_SHELL")
    let mgr = newCompletionManager()
    mgr.triggerCompletion(buf, 1, 21, langBash)
    check mgr.words[0] == "MOE_TEST_SHELL_ZZZ"
    check mgr.menu.entries[0].detail.isNone
    let env = mgr.menu.entries.filterIt(it.word == "MOE_TEST_SHELL_VAR")
    require env.len == 1
    check env[0].detail.isSome

  test "Only the environment's names are shown as variables":
    let buf = shellBuffer("moe_test_word\necho $moe_test_")
    let mgr = newCompletionManager()
    putEnv("moe_test_env", "1")
    defer:
      delEnv("moe_test_env")
    mgr.triggerCompletion(buf, 1, 15, langBash)
    let word = mgr.menu.entries.filterIt(it.word == "moe_test_word")
    let env = mgr.menu.entries.filterIt(it.word == "moe_test_env")
    require word.len == 1 and env.len == 1
    check word[0].kind.isNone
    check env[0].kind == some(cikVariable)

  test "A variable the buffer assigns is offered once":
    let buf = shellBuffer("export MOE_TEST_SHELL_VAR=2\necho $MOE_TEST_SHELL_V")
    let mgr = newCompletionManager()
    mgr.triggerCompletion(buf, 1, 22, langBash)
    check mgr.words.countIt(it == "MOE_TEST_SHELL_VAR") == 1

  test "An environment's name the buffer has is shown as a variable":
    let buf =
      shellBuffer("echo $MOE_TEST_SHELL_VAR\nMOE_TEST_SHELL_ZZZ\necho $MOE_TEST_SHELL_")
    let mgr = newCompletionManager()
    mgr.triggerCompletion(buf, 2, 20, langBash)
    check mgr.words == @["MOE_TEST_SHELL_VAR", "MOE_TEST_SHELL_ZZZ"]
    check mgr.menu.entries[0].kind == some(cikVariable)
    check mgr.menu.entries[0].detail == some("environment")
    check mgr.menu.entries[1].kind.isNone

  test "Without $ the buffer words stay":
    let buf = shellBuffer("MOE_TEST_LOCAL=1\nmoe_word\necho moe")
    let mgr = newCompletionManager()
    mgr.triggerCompletion(buf, 2, 8, langBash)
    check not mgr.inShellVariable
    check "moe_word" in mgr.words

  test "Not where the $ expands nothing":
    for (text, col) in [
      ("echo '$MOE", 10), ("# $MOE", 6), ("echo $$MOE", 10), ("echo \\$MOE", 10)
    ]:
      let buf = shellBuffer("moe_word\n" & text)
      let mgr = newCompletionManager()
      mgr.triggerCompletion(buf, 1, col, langBash)
      check not mgr.inShellVariable
      check "moe_word" in mgr.words

  test "Not after a positional parameter":
    let buf = shellBuffer("echo $1")
    let mgr = newCompletionManager()
    mgr.triggerCompletion(buf, 0, 7, langBash)
    check not mgr.inShellVariable

  test "In double quotes and a default value":
    for (text, col) in [("echo \"$MOE", 10), ("echo ${x:-$MOE", 14)]:
      let buf = shellBuffer(text)
      let mgr = newCompletionManager()
      mgr.triggerCompletion(buf, 0, col, langBash)
      check mgr.inShellVariable

  test "In a subscript past a shift":
    let buf = shellBuffer("arr[1<<$HOME]=1")
    let mgr = newCompletionManager()
    mgr.triggerCompletion(buf, 0, 10, langBash)
    check mgr.inShellVariable

  test "Settled again when the server is asked":
    let buf = shellBuffer("echo $MOE\nec")
    let mgr = newCompletionManager()
    mgr.triggerCompletion(buf, 0, 9, langBash)
    check mgr.inShellVariable
    mgr.triggerLspCompletion(buf, 1, 2, langBash)
    check not mgr.inShellVariable
    check "echo" in mgr.words

  test "Not in other languages":
    let buf = shellBuffer("moe_word\n$moe", langNim)
    let mgr = newCompletionManager()
    mgr.triggerCompletion(buf, 1, 4, langNim)
    check not mgr.inShellVariable
    check "moe_word" in mgr.words

  test "Zsh":
    let buf = shellBuffer("MOE_TEST_ZSH=1\necho $MOE_TEST_Z", langZsh)
    let mgr = newCompletionManager()
    mgr.triggerCompletion(buf, 1, 16, langZsh)
    check mgr.inShellVariable
    check mgr.words[0] == "MOE_TEST_ZSH"

  test "Not Fish yet":
    let buf = shellBuffer("set MOE_TEST_FISH 1\necho $MOE_TEST_F", langFish)
    let mgr = newCompletionManager()
    mgr.triggerCompletion(buf, 1, 16, langFish)
    check not mgr.inShellVariable

  test "Not the environment's name being typed":
    let buf = shellBuffer("echo $MOE_TEST_SHELL_VAR")
    let mgr = newCompletionManager()
    mgr.triggerCompletion(buf, 0, 24, langBash)
    check mgr.inShellVariable
    check "MOE_TEST_SHELL_VAR" notin mgr.words

  test "From the state the highlight enters the line in":
    for (text, offers) in [
      ("echo 'a\n$MOE", false),
      ("echo \"a\n$MOE", true),
      ("cat <<'EOF'\n$MOE", false),
      ("cat <<EOF\n$MOE", true),
    ]:
      # Edited in, so the highlight is built.
      let buf = shellBuffer("")
      discard buf.insertText(BufferPosition(line: 0, column: 0), text)
      buf.updateHighlight()
      require buf.enteringState(1, 0).isSome
      let mgr = newCompletionManager()
      mgr.triggerCompletion(buf, 1, 4, langBash)
      check mgr.inShellVariable == offers

  test "Before the highlight catches up, as after it":
    for (first, offers) in [
      ("echo 'a", false),
      ("echo \"a", true),
      ("cat <<'EOF'", false),
      ("cat <<EOF", true),
    ]:
      let buf = shellBuffer("")
      discard buf.insertText(BufferPosition(line: 0, column: 0), first)
      buf.updateHighlight()
      # Type the rest before the highlight catches up.
      discard buf.insertText(BufferPosition(line: 0, column: first.len), "\n$MOE")
      let caught = buf.enteringState(1, 1000)
      require caught.isSome
      let mgr = newCompletionManager()
      mgr.triggerCompletion(buf, 1, 4, langBash)
      check mgr.inShellVariable == offers
      buf.updateHighlight()
      let settled = buf.enteringState(1, 0)
      require settled.isSome
      # Exact state, not just parse progress.
      check settled.get.state == caught.get.state
      check settled.get.lang == caught.get.lang
      mgr.triggerCompletion(buf, 1, 4, langBash)
      check mgr.inShellVariable == offers

  test "A quote opened past 'synmaxcol' above is seen, as by the highlight":
    let buf = shellBuffer("")
    buf.setMaxHighlightLineLength(20)
    buf.updateHighlight()
    let first = "echo " & 'x'.repeat(40) & " 'a"
    discard buf.insertText(BufferPosition(line: 0, column: 0), first & "\n$MOE")
    let caught = buf.enteringState(1, 1000)
    require caught.isSome
    let mgr = newCompletionManager()
    mgr.triggerCompletion(buf, 1, 4, langBash)
    check not mgr.inShellVariable
    buf.updateHighlight()
    check buf.enteringState(1, 0) == caught

  test "Further behind than the reach, the line is read as code":
    let buf = shellBuffer("")
    discard buf.insertText(BufferPosition(line: 0, column: 0), "echo 'a")
    buf.updateHighlight()
    discard buf.insertText(
      BufferPosition(line: 0, column: 7), "\n" & "a\n".repeat(1100) & "$MOE"
    )
    let mgr = newCompletionManager()
    mgr.triggerCompletion(buf, 1101, 4, langBash)
    check mgr.inShellVariable
    buf.updateHighlight()
    mgr.triggerCompletion(buf, 1101, 4, langBash)
    check not mgr.inShellVariable

  test "Without a highlight the line is read as code":
    # No highlight state is available.
    let buf = shellBuffer("echo 'a\n$MOE")
    let mgr = newCompletionManager()
    mgr.triggerCompletion(buf, 1, 4, langBash)
    check mgr.inShellVariable

  test "Past 'synmaxcol' no variable is offered":
    let buf = shellBuffer("echo " & 'x'.repeat(40) & " $MOE")
    buf.setMaxHighlightLineLength(20)
    let mgr = newCompletionManager()
    mgr.triggerCompletion(buf, 0, 50, langBash)
    check not mgr.inShellVariable

  test "An edit to the buffer is seen":
    let buf = shellBuffer("echo $MOE_TEST_N")
    let mgr = newCompletionManager()
    mgr.triggerCompletion(buf, 0, 16, langBash)
    check "MOE_TEST_NEW" notin mgr.words
    discard buf.insertText(BufferPosition(line: 0, column: 0), "MOE_TEST_NEW=1; ")
    mgr.triggerCompletion(buf, 0, 32, langBash)
    check "MOE_TEST_NEW" in mgr.words

  test "Server candidates come first, without a repeated name":
    let buf = shellBuffer("MOE_TEST_LOCAL=1\necho $MOE_TEST_L")
    let mgr = newCompletionManager()
    mgr.triggerCompletion(buf, 1, 16, langBash)
    mgr.setLspItems(
      @[
        CompletionItem(label: "MOE_TEST_LOCAL", kind: some(cikVariable)),
        CompletionItem(label: "MOE_TEST_LSP", kind: some(cikVariable)),
      ]
    )
    check mgr.words[0 .. 1] == @["MOE_TEST_LOCAL", "MOE_TEST_LSP"]
    check mgr.menu.entries[0 .. 1].allIt(it.source == csLsp)
    check mgr.words.countIt(it == "MOE_TEST_LOCAL") == 1

  test "Backspace keeps the variable context":
    let buf = shellBuffer("moe_word\necho $MOE_TEST_SH")
    let mgr = newCompletionManager()
    mgr.triggerCompletion(buf, 1, 17, langBash)
    discard buf.deleteRange(
      BufferPosition(line: 1, column: 16), BufferPosition(line: 1, column: 16)
    )
    discard mgr.completeAfterBackspace(buf, 1, 16)
    check mgr.inShellVariable
    check mgr.menu.entries.allIt(it.source == csVariable)
    check "MOE_TEST_SH" notin mgr.words
    check "MOE_TEST_SHELL_VAR" in mgr.words

  test "Backspace offers the word that was whole":
    putEnv("MOE_TEST_SHELL_VARS", "1")
    defer:
      delEnv("MOE_TEST_SHELL_VARS")
    for (head, typed, longer) in [
      ("echo $", "MOE_TEST_SHELL_VAR", "MOE_TEST_SHELL_VARS"),
      ("echo ", "alphabet", "alphabets"),
    ]:
      let buf = shellBuffer("alphabets\nalphabet\n" & head & typed)
      let mgr = newCompletionManager()
      let last = head.len + typed.high
      mgr.triggerCompletion(buf, 2, last + 1, langBash)
      check mgr.words == @[longer]
      discard buf.deleteRange(
        BufferPosition(line: 2, column: last), BufferPosition(line: 2, column: last)
      )
      discard mgr.completeAfterBackspace(buf, 2, last)
      check mgr.words == @[typed, longer]

  test "In the language of :set syntax=":
    for (syntax, text, offers) in [
      (langPython, "echo\n$MOE", false),
      (langZsh, "echo\n$+MOE", true),
      (langBash, "echo\n$+MOE", false),
    ]:
      let buf = shellBuffer(text)
      buf.setSyntaxLanguage(syntax)
      buf.updateHighlight()
      let mgr = newCompletionManager()
      mgr.triggerCompletion(buf, 1, buf.getLine(1).len, buf.language)
      check mgr.inShellVariable == offers

  test "Cancel clears the variable context":
    let buf = shellBuffer("echo $MOE")
    let mgr = newCompletionManager()
    mgr.triggerCompletion(buf, 0, 9, langBash)
    mgr.cancelCompletion()
    check not mgr.inShellVariable
