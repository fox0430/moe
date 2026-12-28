import std/[os, sequtils, strutils, tables, tempfiles, unittest]

import ../src/moepkg/command_handlers/result_processor
import ../src/moepkg/[config, editor, handler, register_listing, registers, types]
import isolation_test_helper

isolateCacheHome()

proc chars(text: string): Register =
  initRegister(rkChars, @[text])

proc lines(rows: varargs[string]): Register =
  initRegister(rkLines, @rows)

suite "listingLine":
  test "Each kind":
    check listingLine('a', chars("abc"), 80) == "  c  \"a   abc"
    check listingLine('1', lines("foo", "bar"), 80) == "  l  \"1   foo^Jbar^J"
    check listingLine('0', blockRegister(@["li", "ab"], 2), 80) == "  b  \"0   li^Jab"

  test "Line breaks in charwise text":
    check listingLine('d', chars("tail\n"), 80) == "  c  \"d   tail^J"
    check listingLine('d', chars("a\nb"), 80) == "  c  \"d   a^Jb"

  test "Empty contents":
    check listingLine('e', chars(""), 80) == "  c  \"e   "
    check listingLine('e', lines(""), 80) == "  l  \"e   ^J"

  test "Controls":
    check chars("x\x01\e\x7F\tz").listingContent(80) == "x^A^[^?^Iz"
    check chars("\x00").listingContent(80) == "^@"

  test "C1 controls and undecodable bytes":
    check chars("a\u0085b").listingContent(80) == "a<85>b"
    check chars("a\xffb").listingContent(80) == "a<ff>b"

  test "Format characters":
    check chars("abc\u202Edef").listingContent(80) == "abc<202e>def"
    check chars("\u200B\uFEFF").listingContent(80) == "<200b><feff>"
    # Counted as the text they show.
    check chars("\u200B".repeat(3)).listingContent(23) == "<200b><200b>"

  test "Multibyte characters stay":
    check chars("é日本").listingContent(80) == "é日本"

  test "Cut to columns - 11 cells":
    check chars("z".repeat(40)).listingContent(40) == "z".repeat(29)
    # 19 cells: 9 wide characters, as a tenth needs 20.
    check chars("あ".repeat(12)).listingContent(30) == "あ".repeat(9)

  test "A break needs two cells":
    # 13 cells: "abcdefghijk" leaves 2, room for the break and nothing more.
    check lines("abcdefghijk", "x").listingContent(24) == "abcdefghijk^J"
    # 12 cells leave 1: no break.
    check lines("abcdefghijk", "x").listingContent(23) == "abcdefghijk"
    check lines("abcdefghij").listingContent(23) == "abcdefghij^J"
    check lines("abcdefghijk").listingContent(23) == "abcdefghijk"

  test "A control counts two cells":
    check chars("abcdefgh\x01").listingContent(20) == "abcdefgh"
    check chars("abcdefg\x01").listingContent(20) == "abcdefg^A"

suite "registerListing":
  test "Header only when all are empty":
    check initRegisters().registerListing("", false, 80) == @[RegisterListingHeader]

  test "Order, skipping the empty ones":
    let r = initRegisters()
    r.named['b'] = chars("b")
    r.smallDelete = chars("-")
    r.number[1] = lines("one")
    r.noNamed = lines("one")
    r.clipboardSelection = chars("+")
    r.primarySelection = chars("*")
    check r.registerListing("", false, 80) ==
      @[
        RegisterListingHeader, "  l  \"\"   one^J", "  l  \"1   one^J", "  c  \"b   b",
        "  c  \"-   -", "  c  \"*   *", "  c  \"+   +",
      ]

  test "Names as a set of characters":
    let r = initRegisters()
    r.named['a'] = chars("a")
    r.named['b'] = chars("b")
    r.number[1] = chars("1")
    r.smallDelete = chars("-")
    check r.registerListing("a-1", false, 80) ==
      @[RegisterListingHeader, "  c  \"1   1", "  c  \"a   a", "  c  \"-   -"]
    check r.registerListing("b", false, 80) == @[RegisterListingHeader, "  c  \"b   b"]

  test "No case folding":
    let r = initRegisters()
    r.named['a'] = chars("a")
    check r.registerListing("A", false, 80) == @[RegisterListingHeader]

  test "~ names +":
    let r = initRegisters()
    r.clipboardSelection = chars("clip")
    check r.registerListing("~", false, 80) ==
      @[RegisterListingHeader, "  c  \"+   clip"]

  test "No match leaves the header":
    let r = initRegisters()
    r.named['a'] = chars("a")
    check r.registerListing("z", false, 80) == @[RegisterListingHeader]

suite ":registers":
  proc testEditor(): Editor =
    let config = newEditorConfig()
    config.clipboard.enable = false
    result = newEditor(config)

  test "Shows the listing in a temp message":
    let e = testEditor()
    defer:
      e.releaseExternalResources()
    e.state.registers.named['a'] = chars("abc")
    e.state.registers.named['b'] = lines("b")
    check e.executeCommandOverlay(":registers a") != roQuit
    check e.state.ui.tempMessages == @[RegisterListingHeader, "  c  \"a   abc"]

  test ":display is :registers":
    let e = testEditor()
    defer:
      e.releaseExternalResources()
    e.state.registers.named['b'] = lines("b")
    check e.executeCommandOverlay(":display") != roQuit
    check e.state.ui.tempMessages == @[RegisterListingHeader, "  l  \"b   b^J"]

when defined(posix):
  proc installCountingXclip(clipboard, primary: string, fails = false): string =
    ## A fake `xclip` at the front of PATH serving `clipboard` and `primary`
    ## that logs each run's selection to `calls.txt`.
    result = createTempDir("moe-register-listing-", "")
    writeFile(result / "clipboard.txt", clipboard)
    writeFile(result / "primary.txt", primary)
    writeFile(result / "calls.txt", "")
    let tool = result / "xclip"
    writeFile(
      tool,
      "#!/bin/sh\n" & "case \"$*\" in\n" & "  *primary*) echo primary >>\"" & result &
        "/calls.txt\"; f=primary ;;\n" & "  *) echo clipboard >>\"" & result &
        "/calls.txt\"; f=clipboard ;;\n" & "esac\n" & (if fails: "exit 1\n" else: "") &
        "cat \"" & result & "/$f.txt\"\n",
    )
    setFilePermissions(tool, {fpUserRead, fpUserWrite, fpUserExec})
    putEnv("PATH", result & ":" & getEnv("PATH"))

  proc removeCountingXclip(dir: string) =
    let prefix = dir & ":"
    if getEnv("PATH").startsWith(prefix):
      putEnv("PATH", getEnv("PATH")[prefix.len .. ^1])
    removeDir(dir)

  proc calls(dir: string): seq[string] =
    readFile(dir / "calls.txt").splitLines.filterIt(it.len > 0)

  suite "registerListing: system selections":
    test "Names that show no selection read none":
      let dir = installCountingXclip("clip", "prim")
      defer:
        removeCountingXclip(dir)
      let r = initRegisters()
      r.setClipboardTool(cbtXclip)
      r.named['a'] = chars("a")
      check r.registerListing("a", true, 80) == @[RegisterListingHeader, "  c  \"a   a"]
      check dir.calls.len == 0

    test "CLIPBOARD once for both \" and +, PRIMARY once":
      let dir = installCountingXclip("clip", "prim")
      defer:
        removeCountingXclip(dir)
      let r = initRegisters()
      r.setClipboardTool(cbtXclip)
      check r.registerListing("", true, 80) ==
        @[
          RegisterListingHeader, "  c  \"\"   clip", "  c  \"*   prim",
          "  c  \"+   clip",
        ]
      check dir.calls == @["clipboard", "primary"]

    test "Not read when the clipboard is off":
      let dir = installCountingXclip("clip", "prim")
      defer:
        removeCountingXclip(dir)
      let r = initRegisters()
      r.setClipboardTool(cbtXclip)
      r.noNamed = chars("own")
      check r.registerListing("", false, 80) ==
        @[RegisterListingHeader, "  c  \"\"   own"]
      check dir.calls.len == 0

    test "A failed read lists what the registers hold":
      let dir = installCountingXclip("clip", "prim", fails = true)
      defer:
        removeCountingXclip(dir)
      let r = initRegisters()
      r.setClipboardTool(cbtXclip)
      r.noNamed = chars("own")
      check r.registerListing("\"", true, 80) ==
        @[RegisterListingHeader, "  c  \"\"   own"]
