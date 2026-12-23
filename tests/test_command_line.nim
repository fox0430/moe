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

import std/[unittest, options, tables, strutils]

import ../src/moepkg/command_line
from ../src/moepkg/command_config import newBuiltinCommandLineParser
import ../src/moepkg/buffer/search

proc parseSubstituteCommand(text: string): SubstituteParseResult =
  newBuiltinCommandLineParser().parseSubstitute(text)

suite "CommandLine - parseSubstituteCommand basic":
  test "Simple substitute command :s/foo/bar/":
    let result = parseSubstituteCommand(":s/foo/bar/")
    check result.isValid == true
    check result.pattern == "foo"
    check result.replacement == "bar"
    check result.flags == ""
    check result.hasReplacement == true

  test "Global substitute command :%s/foo/bar/":
    let result = parseSubstituteCommand(":%s/foo/bar/")
    check result.isValid == true
    check result.pattern == "foo"
    check result.replacement == "bar"

  test "Substitute with flags :%s/foo/bar/g":
    let result = parseSubstituteCommand(":%s/foo/bar/g")
    check result.isValid == true
    check result.pattern == "foo"
    check result.replacement == "bar"
    check result.flags == "g"

  test "Substitute with multiple flags :%s/foo/bar/gi":
    let result = parseSubstituteCommand(":%s/foo/bar/gi")
    check result.isValid == true
    check result.flags == "gi"

  test "Substitute without trailing slash :s/foo/bar":
    let result = parseSubstituteCommand(":s/foo/bar")
    check result.isValid == true
    check result.pattern == "foo"
    check result.replacement == "bar"
    check result.hasReplacement == true

  test "Empty replacement :s/foo//":
    let result = parseSubstituteCommand(":s/foo//")
    check result.isValid == true
    check result.pattern == "foo"
    check result.replacement == ""
    check result.hasReplacement == true

  test "The range in front of s is kept, unresolved":
    check parseSubstituteCommand(":s/foo/bar/").range.kind == erkCurrent
    check parseSubstituteCommand(":%s/foo/bar/").range.kind == erkAll
    check parseSubstituteCommand(":2,.+1s/foo/bar/").range ==
      exAddresses(exLine(2), exCurrent(1))

  test "Pattern only :s/foo/":
    let result = parseSubstituteCommand(":s/foo/")
    check result.isValid == true
    check result.pattern == "foo"
    check result.hasReplacement == true
    check result.replacement == ""

  test "Without leading colon s/foo/bar/":
    let result = parseSubstituteCommand("s/foo/bar/")
    check result.isValid == true
    check result.pattern == "foo"
    check result.replacement == "bar"

suite "CommandLine - parseSubstituteCommand with escapes":
  test "Escaped slash in pattern :s/foo\\/bar/baz/":
    # Kept as typed, as Vim saves the pattern; the regex reads `\/` as `/`.
    let result = parseSubstituteCommand(":s/foo\\/bar/baz/")
    check result.isValid == true
    check result.pattern == "foo\\/bar"
    check result.replacement == "baz"

  test "Escaped slash in replacement :s/foo/bar\\/baz/":
    let result = parseSubstituteCommand(":s/foo/bar\\/baz/")
    check result.isValid == true
    check result.pattern == "foo"
    check result.replacement == "bar\\/baz"
    let (lines, count) = "foo".substituteMatches(
      "foo", parseReplacement(result.replacement), false, false, smRegex
    )
    check (lines, count) == (@["bar/baz"], 1)

  test "Escaped backslash before slash :s/foo\\\\/bar/":
    let result = parseSubstituteCommand(":s/foo\\\\/bar/")
    check result.isValid == true
    check result.pattern == "foo\\\\"
    check result.replacement == "bar"

  test "A backslash before an escaped slash :s/a\\\\\\/b/x/":
    check parseSubstituteCommand(":s/a\\\\\\/b/x/").pattern == "a\\\\\\/b"

  test "Escaped slash in pattern parses correctly :s/foo\\/bar/":
    # In :s/foo\/bar/, the \/ is an escaped slash, not the delimiter.
    let result = parseSubstituteCommand(":s/foo\\/bar/")
    check result.isValid == true
    check result.pattern == "foo\\/bar"
    check result.replacement == ""

suite "CommandLine - parseSubstituteCommand reads a class as Vim's skip_regexp":
  test "A `/` in a class does not end the pattern":
    let result = parseSubstituteCommand(":%s/[/]/Z/g")
    check result.pattern == "[/]"
    check result.replacement == "Z"
    check result.flags == "g"

  test "A `]` first in a class is one of its items":
    check parseSubstituteCommand(":%s/[]/]/Z/g").pattern == "[]/]"
    check parseSubstituteCommand(":%s/[^]/]/Z/g").pattern == "[^]/]"

  test "A `[:name:]` in a class does not close it":
    check parseSubstituteCommand(":%s/[[:alpha:]/]/Z/g").pattern == "[[:alpha:]/]"

  test "An escaped `]` in a class does not close it":
    check parseSubstituteCommand(":%s/[\\]/]/Z/").pattern == "[\\]/]"

  test "A class left open runs to the end":
    let result = parseSubstituteCommand(":%s/x[/y/Q/")
    check result.pattern == "x[/y/Q/"
    check not result.hasReplacement

  test "A `/` in the replacement ends it even after a `[`":
    let result = parseSubstituteCommand(":s/a/[/g")
    check result.replacement == "["
    check result.flags == "g"

suite "CommandLine - parseSubstituteCommand skips the range":
  ## The range is `parseCommandLine`'s to strip and the executor reads it from
  ## there; here it only has to be stepped over to find the pattern.
  test "Line range :1,10s/foo/bar/":
    let result = parseSubstituteCommand(":1,10s/foo/bar/")
    check result.isValid == true
    check result.pattern == "foo"
    check result.replacement == "bar"

  test "Every address form is stepped over":
    for input in [
      ":5s/foo/bar/", ":.,10s/foo/bar/", ":1,.s/foo/bar/", ":.s/foo/bar/",
      ":1,$s/foo/bar/", ":.+2,$-1s/foo/bar/", ":0s/foo/bar/",
    ]:
      let result = parseSubstituteCommand(input)
      check result.isValid == true
      check result.pattern == "foo"
      check result.replacement == "bar"

suite "CommandLine - parseSubstituteCommand invalid":
  test "Empty command":
    let result = parseSubstituteCommand("")
    check result.isValid == false

  test "Too short command :s":
    let result = parseSubstituteCommand(":s")
    check result.isValid == false

  test "Missing slash :sfoo":
    let result = parseSubstituteCommand(":sfoo")
    check result.isValid == false

  test "Not a substitute command :q":
    let result = parseSubstituteCommand(":q")
    check result.isValid == false

  test ":0s/foo/bar/ parses; the line it names is resolution's business":
    check parseSubstituteCommand(":0s/foo/bar/").isValid == true

suite "CommandLine - CommandLineParser creation and aliases":
  test "Create new parser":
    let parser = newCommandLineParser()
    check parser.aliases.len == 0

  test "Add alias":
    let parser = newCommandLineParser()
    parser.addAlias("q", claQuit)
    check parser.aliases["q"] == claQuit

  test "A number run into an abbreviation goes to an alias of that name first":
    var parser = newCommandLineParser()
    parser.addAlias("close", claClose)
    check parser.parseCommandLine("clo2").action == claUnknown
    check parser.parseCommandLine("clo2").abbreviatedAction == some(claClose)
    check parser.parseCommandLine("clo2").args == @["2"]
    parser.addAlias("clo", claBufferDelete)
    check parser.parseCommandLine("clo2").action == claBufferDelete
    check parser.parseCommandLine("clo2").args == @["2"]

  test "A pattern run into an abbreviation of :substitute is still :s":
    let parser = newBuiltinCommandLineParser()
    for name in ["s", "su", "sub", "substitute"]:
      let cmd = parser.parseCommandLine(":" & name & "/a/b/")
      check cmd.action == claSubstitute
      check cmd.abbreviatedAction.isNone

  test "Remove alias":
    let parser = newCommandLineParser()
    parser.addAlias("q", claQuit)
    parser.removeAlias("q")
    check "q" notin parser.aliases

  test "Clear aliases":
    let parser = newCommandLineParser()
    parser.addAlias("q", claQuit)
    parser.addAlias("w", claSave)
    parser.clearAliases()
    check parser.aliases.len == 0

suite "CommandLine - parseCommandLine":
  setup:
    let parser = newCommandLineParser()
    parser.addAlias("q", claQuit)
    parser.addAlias("qa", claQuitAll)
    parser.addAlias("w", claSave)
    parser.addAlias("wa", claSaveAll)
    parser.addAlias("wq", claSaveAndQuit)
    parser.addAlias("x", claSaveIfModifiedAndQuit)
    parser.addAlias("xit", claSaveIfModifiedAndQuit)
    parser.addAlias("wqa", claSaveAllAndQuit)
    parser.addAlias("e", claEdit)
    parser.addAlias("ene", claEnew)
    parser.addAlias("enew", claEnew)
    parser.addAlias("set", claSet)
    parser.addAlias("help", claHelp)
    parser.addAlias("h", claHelp)
    parser.addAlias("vs", claVSplit)
    parser.addAlias("sp", claHSplit)
    parser.addAlias("new", claNew)
    parser.addAlias("vnew", claVnew)
    parser.addAlias("bn", claBufferNext)
    parser.addAlias("bnext", claBufferNext)
    parser.addAlias("bp", claBufferPrev)
    parser.addAlias("bprev", claBufferPrev)
    parser.addAlias("bf", claBufferFirst)
    parser.addAlias("bfirst", claBufferFirst)
    parser.addAlias("bl", claBufferLast)
    parser.addAlias("blast", claBufferLast)
    parser.addAlias("bd", claBufferDelete)
    parser.addAlias("bdelete", claBufferDelete)
    parser.addAlias("b", claBuffer)
    parser.addAlias("noh", claClearSearchHighlight)
    parser.addAlias("nohlsearch", claClearSearchHighlight)
    parser.addAlias("man", claMan)
    parser.addAlias("theme", claTheme)

  test "Parse :q":
    let cmd = parser.parseCommandLine(":q")
    check cmd.action == claQuit
    check cmd.rawText == ":q"

  test "Parse :q!":
    let cmd = parser.parseCommandLine(":q!")
    check cmd.action == claQuit
    check "force" in cmd.flags

  test "Parse :w with filename":
    let cmd = parser.parseCommandLine(":w myfile.txt")
    check cmd.action == claSave
    check cmd.args == @["myfile.txt"]

  test "Parse :e with filename":
    let cmd = parser.parseCommandLine(":e /path/to/file.nim")
    check cmd.action == claEdit
    check cmd.args == @["/path/to/file.nim"]

  test "Parse line number :123":
    let cmd = parser.parseCommandLine(":123")
    check cmd.action == claGoto
    check cmd.range == exAddresses(exLine(123), exLine(123))

  test "Parse shell command :!ls -la":
    let cmd = parser.parseCommandLine(":!ls -la")
    check cmd.action == claShellCommand
    check cmd.args == @["ls -la"]

  test "Parse a range that ends at the last line":
    for input in [":1,$d", ":.,$d", ":$d"]:
      check parser.parseCommandLine(input).action == claDeleteLines
    check parser.parseCommandLine(":1,$s/a/b/").action == claSubstitute

  test "Parse an address with an offset":
    for input in [":.+3d", ":+2,+4d", ":$-1d", ":-d"]:
      check parser.parseCommandLine(input).action == claDeleteLines

  test "Parse filter :%!sort":
    # The same `!` as the shell escape. A range in front of it is the only
    # thing that says the lines go through the command instead of the editor
    # stepping aside for it.
    let cmd = parser.parseCommandLine(":%!sort")
    check cmd.action == claFilter
    check cmd.args == @["sort"]
    check cmd.range.kind == erkAll

  test "Parse filter with a line range":
    let cmd = parser.parseCommandLine(":1,5!sort -r")
    check cmd.action == claFilter
    check cmd.args == @["sort -r"]
    check cmd.range == exAddresses(exLine(1), exLine(5))

  test "Parse filter to the last line":
    let cmd = parser.parseCommandLine(":1,$!fmt")
    check cmd.action == claFilter
    check cmd.range == exAddresses(exLine(1), exLast())

  test "Parse filter on the current line":
    let cmd = parser.parseCommandLine(":.!tr a-z A-Z")
    check cmd.action == claFilter
    check cmd.args == @["tr a-z A-Z"]
    check cmd.range == exAddresses(exCurrent(), exCurrent())

  test "A bare bang stays a shell escape":
    for input in [":!ls", ":!ls -la"]:
      check parser.parseCommandLine(input).action == claShellCommand

  test "Parse substitute :s/foo/bar/":
    let cmd = parser.parseCommandLine(":s/foo/bar/")
    check cmd.action == claSubstitute
    check cmd.argText == "/foo/bar/"

  test "Parse long form substitute :substitute/foo/bar/":
    let cmd = parser.parseCommandLine(":substitute/foo/bar/")
    check cmd.action == claSubstitute
    check cmd.argText == "/foo/bar/"

  test "Parse long form range substitute :%substitute/foo/bar/g":
    let cmd = parser.parseCommandLine(":%substitute/foo/bar/g")
    check cmd.action == claSubstitute
    check cmd.argText == "/foo/bar/g"
    check cmd.range.kind == erkAll

  test "Parse abbreviated long form substitute :sub/foo/bar/":
    for input in [":su/foo/bar/", ":sub/foo/bar/", ":substitut/foo/bar/"]:
      let cmd = parser.parseCommandLine(input)
      check cmd.action == claSubstitute
      check cmd.argText == "/foo/bar/"

  test "The long form after a range with marks":
    for (input, first) in [
      ("'<,'>substitute/a/b/", exMark("<")),
      ("'ssu/a/b/", exMark("s")),
      (":'s,$su/a/b/", exMark("s")),
    ]:
      let cmd = parser.parseCommandLine(input)
      check cmd.action == claSubstitute
      check cmd.argText == "/a/b/"
      check cmd.range.first == first

  test "A mark's letter is not the command's":
    check parser.parseCommandLine("'ssu/a/b/").action == claSubstitute
    check parser.parseCommandLine("'su/a/b/").action != claSubstitute

  test "A command name that is not a `substitute` prefix is untouched":
    let cmd = parser.parseCommandLine(":set/foo")
    check cmd.action != claSubstitute

  test "A command name merely containing `substitute/` is untouched":
    let cmd = parser.parseCommandLine(":e substitute/foo")
    check cmd.action == claEdit
    check cmd.args == @["substitute/foo"]

  test "Parse global substitute :%s/foo/bar/g":
    let cmd = parser.parseCommandLine(":%s/foo/bar/g")
    check cmd.action == claSubstitute
    check cmd.argText == "/foo/bar/g"
    check cmd.range.kind == erkAll

  test "Parse range substitute :1,10s/foo/bar/":
    let cmd = parser.parseCommandLine(":1,10s/foo/bar/")
    check cmd.action == claSubstitute
    check cmd.argText == "/foo/bar/"
    check cmd.range == exAddresses(exLine(1), exLine(10))

  test "Parse single numeric line substitute :5s/foo/bar/":
    let cmd = parser.parseCommandLine(":5s/foo/bar/")
    check cmd.action == claSubstitute
    check cmd.argText == "/foo/bar/"
    check cmd.range == exAddresses(exLine(5), exLine(5))

  test "Parse current-to-N range substitute :.,10s/foo/bar/":
    let cmd = parser.parseCommandLine(":.,10s/foo/bar/")
    check cmd.action == claSubstitute
    check cmd.argText == "/foo/bar/"
    check cmd.range == exAddresses(exCurrent(), exLine(10))

  test "Parse N-to-current range substitute :1,.s/foo/bar/":
    let cmd = parser.parseCommandLine(":1,.s/foo/bar/")
    check cmd.action == claSubstitute
    check cmd.argText == "/foo/bar/"
    check cmd.range == exAddresses(exLine(1), exCurrent())

  test "Multi-comma range is not a substitute :1,2,3s/foo/bar/":
    # Vim ranges have at most start,end; the dedicated parser rejects a third
    # part, so parseCommandLine must not treat this as a substitute.
    let cmd = parser.parseCommandLine(":1,2,3s/foo/bar/")
    check cmd.action == claUnknown

  test "Line number 0 is a substitute; the buffer decides whether it runs":
    let cmd = parser.parseCommandLine(":0s/foo/bar/")
    check cmd.action == claSubstitute

  test "Parse unknown command":
    let cmd = parser.parseCommandLine(":unknowncmd")
    check cmd.action == claUnknown

  test "Parse empty input":
    let cmd = parser.parseCommandLine(":")
    check cmd.action == claUnknown

  test "Parse command without colon":
    let cmd = parser.parseCommandLine("q")
    check cmd.action == claQuit

  test "Parse :set with option":
    let cmd = parser.parseCommandLine(":set number")
    check cmd.action == claSet
    check cmd.args == @["number"]

  test "Parse :set with option and value":
    let cmd = parser.parseCommandLine(":set tabstop=4")
    check cmd.action == claSet
    check cmd.args == @["tabstop=4"]

  test "Parse : w with leading whitespace":
    let cmd = parser.parseCommandLine(": w")
    check cmd.action == claSave
    check cmd.args.len == 0

  test "Parse :  w  file.txt with leading and repeated whitespace":
    let cmd = parser.parseCommandLine(":  w  file.txt")
    check cmd.action == claSave
    check cmd.args == @["file.txt"]

  test "Parse :w\\tfile.txt with tab separator":
    let cmd = parser.parseCommandLine(":w\tfile.txt")
    check cmd.action == claSave
    check cmd.args == @["file.txt"]

suite "CommandLine - execute":
  setup:
    let parser = newCommandLineParser()
    parser.addAlias("q", claQuit)
    parser.addAlias("qa", claQuitAll)
    parser.addAlias("w", claSave)
    parser.addAlias("wq", claSaveAndQuit)
    parser.addAlias("x", claSaveIfModifiedAndQuit)
    parser.addAlias("xit", claSaveIfModifiedAndQuit)
    parser.addAlias("e", claEdit)
    parser.addAlias("enew", claEnew)
    parser.addAlias("set", claSet)
    parser.addAlias("syntax", claSyntax)
    parser.addAlias("help", claHelp)
    parser.addAlias("vs", claVSplit)
    parser.addAlias("sp", claHSplit)
    parser.addAlias("bn", claBufferNext)
    parser.addAlias("bd", claBufferDelete)
    parser.addAlias("b", claBuffer)
    parser.addAlias("noh", claClearSearchHighlight)
    parser.addAlias("man", claMan)
    parser.addAlias("theme", claTheme)
    parser.addAlias("saveas", claSaveAs)

  test "Execute :q":
    let result = parser.parseAndExecute(":q")
    check result.kind == claQuit
    check result.forceQuit == false

  test "Execute :q!":
    let result = parser.parseAndExecute(":q!")
    check result.kind == claQuit
    check result.forceQuit == true

  test "Execute :w":
    let result = parser.parseAndExecute(":w")
    check result.kind == claSave
    check result.filename.isNone
    check result.forceSave == false

  test "Execute :w!":
    let result = parser.parseAndExecute(":w!")
    check result.kind == claSave
    check result.forceSave == true

  test "Execute :w filename":
    let result = parser.parseAndExecute(":w myfile.txt")
    check result.kind == claSave
    check result.filename.isSome
    check result.filename.get() == "myfile.txt"

  test "Execute :saveas! filename":
    let result = parser.parseAndExecute(":saveas! myfile.txt")
    check result.kind == claSaveAs
    check result.filename.get() == "myfile.txt"
    check result.forceSave

  test "A file name command takes one name, as Vim's E172":
    # The words after the first would be dropped.
    for input in [
      ":w my notes.txt", ":saveas a b", ":wq a b", ":x a b", ":e a b", ":vs a b",
      ":sp a b",
    ]:
      let result = parser.parseAndExecute(input)
      check result.kind == claUnknown
      check result.errorMessage == "Only one file name allowed"

  test "Execute :wq":
    let result = parser.parseAndExecute(":wq")
    check result.kind == claSaveAndQuit
    check result.forceSaveAndQuit == false

  test "Execute :x":
    let result = parser.parseAndExecute(":x")
    check result.kind == claSaveIfModifiedAndQuit
    check result.saveFilename.isNone
    check result.forceSaveAndQuit == false

  test "Execute :xit":
    let result = parser.parseAndExecute(":xit")
    check result.kind == claSaveIfModifiedAndQuit
    check result.saveFilename.isNone
    check result.forceSaveAndQuit == false

  test "Execute :x!filename (bang glued to filename)":
    let result = parser.parseAndExecute(":x!out.txt")
    check result.kind == claSaveIfModifiedAndQuit
    check result.saveFilename == some("out.txt")
    check result.forceSaveAndQuit == true

  test "Execute :e with filename":
    let result = parser.parseAndExecute(":e test.nim")
    check result.kind == claEdit
    check result.editFilename == some("test.nim")
    check result.forceEdit == false

  test "Execute :e without filename":
    let result = parser.parseAndExecute(":e")
    check result.kind == claEdit
    check result.editFilename.isNone
    check result.forceEdit == false

  test "Execute :e! without filename":
    let result = parser.parseAndExecute(":e!")
    check result.kind == claEdit
    check result.editFilename.isNone
    check result.forceEdit == true

  test "Execute :e! with filename":
    let result = parser.parseAndExecute(":e! test.nim")
    check result.kind == claEdit
    check result.editFilename == some("test.nim")
    check result.forceEdit == true

  test "Execute :w!filename (bang glued to filename)":
    let result = parser.parseAndExecute(":w!myfile.txt")
    check result.kind == claSave
    check result.filename == some("myfile.txt")
    check result.forceSave == true

  test "Execute :e!filename (bang glued to filename)":
    let result = parser.parseAndExecute(":e!test.nim")
    check result.kind == claEdit
    check result.editFilename == some("test.nim")
    check result.forceEdit == true

  test "Execute :wq!filename (bang glued to filename)":
    let result = parser.parseAndExecute(":wq!out.txt")
    check result.kind == claSaveAndQuit
    check result.saveFilename == some("out.txt")
    check result.forceSaveAndQuit == true

  test "Execute :enew":
    let result = parser.parseAndExecute(":enew")
    check result.kind == claEnew

  test "Execute goto line :123":
    let result = parser.parseAndExecute(":123")
    check result.kind == claGoto
    check result.gotoAddress == exLine(123)

  test "A bare address of any kind is a goto":
    check parser.parseAndExecute(":$").gotoAddress == exLast()
    check parser.parseAndExecute(":.+5").gotoAddress == exCurrent(5)
    check parser.parseAndExecute(":$-3").gotoAddress == exLast(-3)

  test "Two addresses move to the last of them, as in vim":
    check parser.parseAndExecute(":1,5").gotoAddress == exLine(5)
    check parser.parseAndExecute(":'c,5").gotoFirst == exMark("c")

  test "Execute :set number":
    let result = parser.parseAndExecute(":set number")
    check result.kind == claSet
    check result.option == "number"
    check result.value.isNone

  test "Execute :set tabstop=4":
    let result = parser.parseAndExecute(":set tabstop=4")
    check result.kind == claSet
    check result.option == "tabstop"
    check result.value.isSome
    check result.value.get() == "4"

  test "Execute :set without option returns error":
    let result = parser.parseAndExecute(":set")
    check result.kind == claUnknown

  test "Execute :set syntax off":
    let result = parser.parseAndExecute(":set syntax off")
    check result.kind == claSet
    check result.option == "syntax"
    check result.value == some("off")
    check result.valueAfterSpace

  test "Execute :set with a word too many returns error":
    for (input, args) in [
      (":set nu rnu cul", "nu rnu cul"),
      (":set tabstop= 4", "tabstop= 4"),
      (":set syntax = off", "syntax = off"),
    ]:
      let result = parser.parseAndExecute(input)
      check result.kind == claUnknown
      check result.errorMessage == "E474: Invalid argument: " & args

  test "Execute substitute :s/foo/bar/":
    let result = parser.parseAndExecute(":s/foo/bar/")
    check result.kind == claSubstitute
    check result.pattern == "foo"
    check result.replacement == "bar"
    check result.substituteFlags == parseSubstituteFlags("")
    check result.substituteRange.kind != erkAll

  test "Execute global substitute :%s/foo/bar/g":
    let result = parser.parseAndExecute(":%s/foo/bar/g")
    check result.kind == claSubstitute
    check result.pattern == "foo"
    check result.replacement == "bar"
    check result.substituteFlags.global
    check result.substituteRange.kind == erkAll

  test "Execute range substitute :1,10s/foo/bar/":
    let result = parser.parseAndExecute(":1,10s/foo/bar/")
    check result.kind == claSubstitute
    check result.substituteRange.kind == erkAddresses
    check result.substituteRange.first == exLine(1)
    check result.substituteRange.last == exLine(10)

  test "A mapping's words follow the :s name":
    parser.addAlias("s", claSubstitute)
    parser.addAlias("substitute", claSubstitute)
    for (line, args) in [
      (":s", @["/foo/bar/g"]),
      (":substitute", @["/foo/bar/g"]),
      (":%s", @["/foo/bar/g"]),
    ]:
      var cmd = parser.parseCommandLine(line)
      cmd.args.add args
      let result = parser.execute(cmd)
      check result.kind == claSubstitute
      check result.pattern == "foo"
      check result.replacement == "bar"
      check result.substituteFlags.global

  test "Execute substitute with empty pattern and no last search is E35":
    let result = parser.parseAndExecute(":s//bar/")
    check result.kind == claUnknown
    check result.errorMessage == "E35: No previous regular expression"

  test "Execute :help":
    let result = parser.parseAndExecute(":help")
    check result.kind == claHelp
    check result.topic.isNone

  test "Execute :help topic":
    let result = parser.parseAndExecute(":help buffers")
    check result.kind == claHelp
    check result.topic.isSome
    check result.topic.get() == "buffers"

  test "Execute :vs":
    let result = parser.parseAndExecute(":vs")
    check result.kind == claVSplit
    check result.vsplitFilename.isNone

  test "Execute :vs filename":
    let result = parser.parseAndExecute(":vs test.nim")
    check result.kind == claVSplit
    check result.vsplitFilename.isSome
    check result.vsplitFilename.get() == "test.nim"

  test "Execute :sp":
    let result = parser.parseAndExecute(":sp")
    check result.kind == claHSplit
    check result.hsplitFilename.isNone

  test "Execute :bn":
    let result = parser.parseAndExecute(":bn")
    check result.kind == claBufferNext

  test "Execute :bd":
    let result = parser.parseAndExecute(":bd")
    check result.kind == claBufferDelete
    check result.forceBufferDelete == false
    check result.deleteBufferArg == ""

  test "Execute :bd!":
    let result = parser.parseAndExecute(":bd!")
    check result.kind == claBufferDelete
    check result.forceBufferDelete == true
    check result.deleteBufferArg == ""

  test "Execute :bd with a buffer number":
    let result = parser.parseAndExecute(":bd 3")
    check result.kind == claBufferDelete
    check result.forceBufferDelete == false
    check result.deleteBufferArg == "3"

  test "Execute :bd! with a buffer name":
    let result = parser.parseAndExecute(":bd! foo.nim")
    check result.kind == claBufferDelete
    check result.forceBufferDelete == true
    check result.deleteBufferArg == "foo.nim"

  test "Execute :b with buffer number":
    let result = parser.parseAndExecute(":b 3")
    check result.kind == claBuffer
    check result.bufferArg == "3"

  test "A number or # right after a name is its argument":
    for (typed, kind, arg) in [
      (":b2", claBuffer, "2"),
      (":bd2", claBufferDelete, "2"),
      (":BD2", claBufferDelete, "2"),
      (":bd12", claBufferDelete, "12"),
      (":b#", claBuffer, "#"),
      (":bd#", claBufferDelete, "#"),
    ]:
      let parsed = parser.parseCommandLine(typed)
      checkpoint(typed)
      check parsed.action == kind
      check parsed.args == @[arg]
    check parser.parseCommandLine(":bd2x").action == claUnknown
    check parser.parseCommandLine(":b#x").action == claUnknown

  test "A number right after a name that takes no buffer is not split":
    parser.addAlias("undo", claUndo)
    parser.addAlias("version", claVersion)
    parser.addAlias("chdir", claChangeDir)
    parser.shellCommands["build"] = ShellCommandEntry(command: "make")
    for typed in [":q2", ":qa2", ":bn2", ":undo2", ":ve2", ":chd2", ":build2"]:
      let parsed = parser.parseCommandLine(typed)
      checkpoint(typed)
      check parsed.action == claUnknown
      check parsed.abbreviatedAction.isNone

  test "A name that ends in a number is not split":
    parser.addAlias("bd2", claBufferNext)
    check parser.parseCommandLine(":bd2").action == claBufferNext
    check parser.parseCommandLine(":bd2").args.len == 0

  test "Execute :b and :bd keep a name with spaces whole":
    check parser.parseAndExecute(":b htop (1)").bufferArg == "htop (1)"
    check parser.parseAndExecute(":bd make test").deleteBufferArg == "make test"

  test "Execute :b without argument returns error":
    let result = parser.parseAndExecute(":b")
    check result.kind == claUnknown

  test "Execute :noh":
    let result = parser.parseAndExecute(":noh")
    check result.kind == claClearSearchHighlight

  test ":nohlsearch runs cut down to noh or longer, as Vim":
    let builtin = newBuiltinCommandLineParser()
    for input in [":noh", ":nohl", ":nohlsearch", ":NOH"]:
      check builtin.parseAndExecute(input).kind == claClearSearchHighlight
    check builtin.parseAndExecute(":no").kind == claUnknown

  test "Execute :man with page":
    let result = parser.parseAndExecute(":man ls")
    check result.kind == claMan
    check result.manPage == "ls"

  test "Execute :man without page returns error":
    let result = parser.parseAndExecute(":man")
    check result.kind == claUnknown

  test "Execute :syntax on, enable and off":
    for (input, on) in [
      (":syntax on", true),
      (":syntax enable", true),
      (":syntax off", false),
      (":sy off", false),
      (":syn on", true),
    ]:
      checkpoint input
      let result = parser.parseAndExecute(input)
      check result.kind == claSyntax
      check result.syntaxOn == on

  test "Execute :syntax alone shows the option":
    for input in [":syntax", ":sy"]:
      checkpoint input
      let result = parser.parseAndExecute(input)
      check result.kind == claSet
      check result.option == "syntax?"
      check result.value.isNone

  test "Execute :syntax ignores what follows the subcommand, as Vim":
    for (input, on) in [
      (":syntax on x", true),
      (":syntax off junk", false),
      (":syntax enable please", true),
      (":syntax on!", true),
      (":syntax off!", false),
      (":syntax on!! x", true),
    ]:
      checkpoint input
      let result = parser.parseAndExecute(input)
      check result.kind == claSyntax
      check result.syntaxOn == on

  test "Execute :syntax with anything else returns error":
    for (input, message) in [
      (":syntax! off", "E477: No ! allowed"),
      (":sy!off", "E477: No ! allowed"),
      (":syntax!", "E477: No ! allowed"),
      (":syntax foo", "E410: Invalid :syntax subcommand: foo"),
      (":syntax foo!", "E410: Invalid :syntax subcommand: foo"),
      (":syntax OFF", "E410: Invalid :syntax subcommand: OFF"),
    ]:
      checkpoint input
      let result = parser.parseAndExecute(input)
      check result.kind == claUnknown
      check result.errorMessage == message

  test "Execute :theme with name":
    let result = parser.parseAndExecute(":theme dark")
    check result.kind == claTheme
    check result.themeName == "dark"

  test "Execute :theme without name asks for the current one":
    let result = parser.parseAndExecute(":theme")
    check result.kind == claTheme
    check result.themeName == ""

  test "Execute :theme! refuses the bang":
    for line in [":theme!", ":theme! dark"]:
      let result = parser.parseAndExecute(line)
      check result.kind == claUnknown
      check result.errorMessage == "E477: No ! allowed"

  test "Execute shell command :!ls":
    let result = parser.parseAndExecute(":!ls")
    check result.kind == claShellCommand
    check result.shellCommand == "ls"

  test "Execute empty shell command returns error":
    let result = parser.parseAndExecute(":!")
    check result.kind == claUnknown

  test "A command of `!` is E34, as no previous command is kept":
    for input in [
      ":!!", ":!!ls", ":'<,'>!!", ":%!!sort", ":!echo hi!", ":'<,'>!sed 's/x/!/'"
    ]:
      let result = parser.parseAndExecute(input)
      check result.kind == claUnknown
      check result.errorMessage == "E34: No previous command"

  test "A `\\!` reaches the shell as `!`":
    let shell = parser.parseAndExecute(":!echo hi\\!")
    check shell.kind == claShellCommand
    check shell.shellCommand == "echo hi!"
    let filter = parser.parseAndExecute(":%!sed 's/x/\\!/'")
    check filter.kind == claFilter
    check filter.filterCommand == "sed 's/x/!/'"
    # Only before `!`: another backslash stays.
    check parser.parseAndExecute(":!printf 'a\\n'").shellCommand == "printf 'a\\n'"

suite "CommandLine - isQuitCommand and isSaveCommand":
  test "isQuitCommand returns true for quit commands":
    check isQuitCommand(CommandLineResult(kind: claQuit)) == true
    check isQuitCommand(CommandLineResult(kind: claQuitAll)) == true
    check isQuitCommand(CommandLineResult(kind: claSaveAndQuit)) == true
    check isQuitCommand(CommandLineResult(kind: claSaveIfModifiedAndQuit)) == true
    check isQuitCommand(CommandLineResult(kind: claSaveAllAndQuit)) == true
    check isQuitCommand(CommandLineResult(kind: claCquit)) == true
    check isQuitCommand(CommandLineResult(kind: claRestart)) == true

  test "isQuitCommand returns false for non-quit commands":
    check isQuitCommand(CommandLineResult(kind: claSave)) == false
    check isQuitCommand(CommandLineResult(kind: claEdit, editFilename: some("test"))) ==
      false

  test "isSaveCommand returns true for save commands":
    check isSaveCommand(CommandLineResult(kind: claSave)) == true
    check isSaveCommand(CommandLineResult(kind: claSaveAll)) == true
    check isSaveCommand(CommandLineResult(kind: claSaveAndQuit)) == true
    check isSaveCommand(CommandLineResult(kind: claSaveIfModifiedAndQuit)) == true
    check isSaveCommand(CommandLineResult(kind: claSaveAllAndQuit)) == true

  test "isSaveCommand returns false for non-save commands":
    check isSaveCommand(CommandLineResult(kind: claQuit)) == false
    check isSaveCommand(CommandLineResult(kind: claEdit, editFilename: some("test"))) ==
      false

suite "CommandLine - isNoArgumentAction":
  setup:
    let parser = newCommandLineParser()
    parser.addAlias("q", claQuit)
    parser.addAlias("w", claSave)
    parser.addAlias("e", claEdit)
    parser.addAlias("bn", claBufferNext)
    parser.addAlias("set", claSet)
    parser.addAlias("man", claMan)
    parser.addAlias("bd", claBufferDelete)

  test "Quit is a no-argument action":
    check parser.isNoArgumentAction("q") == true

  test "Save is a no-argument action":
    check parser.isNoArgumentAction("w") == true

  test "BufferNext is a no-argument action":
    check parser.isNoArgumentAction("bn") == true

  test "Edit requires argument":
    check parser.isNoArgumentAction("e") == false

  test "Set requires argument":
    check parser.isNoArgumentAction("set") == false

  test "Man requires argument":
    check parser.isNoArgumentAction("man") == false

  test "BufferDelete takes an optional argument":
    check parser.isNoArgumentAction("bd") == false

  test "Unknown command returns false":
    check parser.isNoArgumentAction("unknown") == false

  test "Every action is in exactly one argument set":
    for action in CommandLineAction:
      check (action in NoArgumentActions) != (action in ArgumentRequiredActions)

suite "CommandLine - execute additional commands":
  setup:
    let parser = newCommandLineParser()
    parser.addAlias("q", claQuit)
    parser.addAlias("qa", claQuitAll)
    parser.addAlias("w", claSave)
    parser.addAlias("wa", claSaveAll)
    parser.addAlias("wq", claSaveAndQuit)
    parser.addAlias("wqa", claSaveAllAndQuit)
    parser.addAlias("new", claNew)
    parser.addAlias("vnew", claVnew)
    parser.addAlias("bp", claBufferPrev)
    parser.addAlias("bf", claBufferFirst)
    parser.addAlias("bl", claBufferLast)
    parser.addAlias("sp", claHSplit)
    parser.addAlias("filer", claFiler)
    parser.addAlias("cd", claChangeDir)
    parser.addAlias("chdir", claChangeDir)
    parser.addAlias("pwd", claPrintWorkingDir)
    parser.addAlias("log", claLogViewer)
    parser.addAlias("run", claQuickRun)
    parser.addAlias("buffers", claBufferManager)
    parser.addAlias("ls", claBufferManager)
    parser.addAlias("backup", claBackupManager)
    parser.addAlias("recover", claRecoveryManager)
    parser.addAlias("recent", claRecentFile)
    parser.addAlias("bg", claBackground)
    parser.addAlias("ju", claJumpList)
    parser.addAlias("jump", claJumpList)
    parser.addAlias("changes", claChanges)
    parser.addAlias("registers", claRegisters)
    parser.addAlias("display", claRegisters)
    parser.addAlias("version", claVersion)
    parser.addAlias("build", claBuild)
    parser.addAlias("debug", claDebug)
    parser.addAlias("conf", claConfig)
    parser.addAlias("putconfigfile", claPutConfigFile)
    parser.addAlias("moerc", claEditConfigFile)
    parser.addAlias("stripws", claStripWhitespace)
    parser.addAlias("lsplog", claLspLog)
    parser.addAlias("lspformat", claLspFormat)
    parser.addAlias("lsprestart", claLspRestart)
    parser.addAlias("lspfold", claLspFold)
    parser.addAlias("lspexecommand", claLspExecuteCommand)
    parser.addAlias("lspcallhierarchyincoming", claLspCallHierarchyIncoming)
    parser.addAlias("lspcallhierarchyoutgoing", claLspCallHierarchyOutgoing)
    parser.addAlias("cq", claCquit)

  test "Execute :cq":
    let result = parser.parseAndExecute(":cq")
    check result.kind == claCquit

  test "Execute :qa":
    let result = parser.parseAndExecute(":qa")
    check result.kind == claQuitAll
    check result.forceQuitAll == false

  test "Execute :qa!":
    let result = parser.parseAndExecute(":qa!")
    check result.kind == claQuitAll
    check result.forceQuitAll == true

  test "Execute :restart and :restart!":
    parser.addAlias("restart", claRestart)
    let plain = parser.parseAndExecute(":restart")
    check plain.kind == claRestart
    check plain.forceRestart == false
    let forced = parser.parseAndExecute(":restart!")
    check forced.kind == claRestart
    check forced.forceRestart == true

  test ":restart takes no range (E481)":
    parser.addAlias("restart", claRestart)
    for input in [":%restart", ":1,2restart"]:
      let cmd = parser.parseCommandLine(input)
      check parser.execute(cmd).errorMessage == "E481: No range allowed: " & input

  test "Execute :wa":
    let result = parser.parseAndExecute(":wa")
    check result.kind == claSaveAll
    check result.forceSaveAll == false

  test "Execute :wa!":
    let result = parser.parseAndExecute(":wa!")
    check result.kind == claSaveAll
    check result.forceSaveAll == true

  test "Execute :wqa":
    let result = parser.parseAndExecute(":wqa")
    check result.kind == claSaveAllAndQuit
    check result.forceSaveAllAndQuit == false

  test "Execute :wqa!":
    let result = parser.parseAndExecute(":wqa!")
    check result.kind == claSaveAllAndQuit
    check result.forceSaveAllAndQuit == true

  test "Execute :wq with filename":
    let result = parser.parseAndExecute(":wq output.txt")
    check result.kind == claSaveAndQuit
    check result.saveFilename.isSome
    check result.saveFilename.get() == "output.txt"

  test "Execute :wq!":
    let result = parser.parseAndExecute(":wq!")
    check result.kind == claSaveAndQuit
    check result.forceSaveAndQuit == true

  test "Execute :new":
    let result = parser.parseAndExecute(":new")
    check result.kind == claNew

  test "Execute :vnew":
    let result = parser.parseAndExecute(":vnew")
    check result.kind == claVnew

  test "Execute :bp":
    let result = parser.parseAndExecute(":bp")
    check result.kind == claBufferPrev

  test "Execute :bf":
    let result = parser.parseAndExecute(":bf")
    check result.kind == claBufferFirst

  test "Execute :bl":
    let result = parser.parseAndExecute(":bl")
    check result.kind == claBufferLast

  test "Execute :sp with filename":
    let result = parser.parseAndExecute(":sp test.nim")
    check result.kind == claHSplit
    check result.hsplitFilename.isSome
    check result.hsplitFilename.get() == "test.nim"

  test "Execute :Filer":
    let result = parser.parseAndExecute(":filer")
    check result.kind == claFiler
    check result.filerPath.isNone

  test "Execute :Filer with path":
    let result = parser.parseAndExecute(":filer /home/user")
    check result.kind == claFiler
    check result.filerPath.isSome
    check result.filerPath.get() == "/home/user"

  test "Execute :log":
    let result = parser.parseAndExecute(":log")
    check result.kind == claLogViewer

  test "Execute :run":
    let result = parser.parseAndExecute(":run")
    check result.kind == claQuickRun

  test "Execute :buffers":
    let result = parser.parseAndExecute(":buffers")
    check result.kind == claBufferManager

  test "Execute :ls":
    let result = parser.parseAndExecute(":ls")
    check result.kind == claBufferManager

  test "Execute :backup":
    let result = parser.parseAndExecute(":backup")
    check result.kind == claBackupManager

  test "Execute :recover":
    let result = parser.parseAndExecute(":recover")
    check result.kind == claRecoveryManager
    check not result.allRecovery

  test "Execute :recover!":
    # The only way to reach a copy whose origin was an unnamed buffer.
    let result = parser.parseAndExecute(":recover!")
    check result.kind == claRecoveryManager
    check result.allRecovery

  test "Execute :recent":
    let result = parser.parseAndExecute(":recent")
    check result.kind == claRecentFile

  test "Execute :bg":
    let result = parser.parseAndExecute(":bg")
    check result.kind == claBackground

  test "Execute :ju":
    let result = parser.parseAndExecute(":ju")
    check result.kind == claJumpList

  test "Execute :jump":
    let result = parser.parseAndExecute(":jump")
    check result.kind == claJumpList

  test "Execute :changes":
    let result = parser.parseAndExecute(":changes")
    check result.kind == claChanges

  test "Execute :registers":
    let result = parser.parseAndExecute(":registers")
    check result.kind == claRegisters
    check result.registerNames == ""

  test "Execute :registers with names":
    check parser.parseAndExecute(":registers a1").registerNames == "a1"
    check parser.parseAndExecute(":registers a 1 \"").registerNames == "a1\""

  test "Execute :registers with names run into the name":
    check parser.parseAndExecute(":registers\"a").registerNames == "\"a"
    check parser.parseAndExecute(":display1 b").registerNames == "1b"
    check parser.parseAndExecute(":registers/").registerNames == "/"
    check parser.parseAndExecute(":display/a").registerNames == "/a"

  test "Execute :registers! refuses the bang":
    for line in [":registers!", ":registers! a", ":display!a"]:
      let result = parser.parseAndExecute(line)
      check result.kind == claUnknown
      check result.errorMessage == "E477: No ! allowed"

  test "Execute :display":
    let result = parser.parseAndExecute(":display ab")
    check result.kind == claRegisters
    check result.registerNames == "ab"

  test "Execute :cd":
    let result = parser.parseAndExecute(":cd")
    check result.kind == claChangeDir
    check result.changeDirPath.isNone

  test "Execute :cd path":
    let result = parser.parseAndExecute(":cd ~/src")
    check result.kind == claChangeDir
    check result.changeDirPath == some("~/src")

  test ":chdir abbreviations":
    for command in [":chd -", ":chdi -", ":chdir -"]:
      let result = parser.parseAndExecute(command)
      check result.kind == claChangeDir
      check result.changeDirPath == some("-")
    check parser.parseAndExecute(":ch").kind == claUnknown

  test ":cd takes one directory":
    let result = parser.parseAndExecute(":cd a b")
    check result.kind == claUnknown
    check result.errorMessage == "Only one file name allowed"

  test "Execute :pwd":
    let result = parser.parseAndExecute(":pwd")
    check result.kind == claPrintWorkingDir

  test ":pwd abbreviations":
    check parser.parseAndExecute(":pw").kind == claPrintWorkingDir
    check parser.parseAndExecute(":p").kind == claUnknown

  test "Execute :version":
    let result = parser.parseAndExecute(":version")
    check result.kind == claVersion

  test ":version abbreviations":
    for command in [":ve", ":ver", ":vers", ":versi", ":versio"]:
      check parser.parseAndExecute(command).kind == claVersion
    check parser.parseAndExecute(":v").kind == claUnknown

  test "an alias takes priority over an abbreviation":
    parser.addAlias("ve", claQuit)
    check parser.parseCommandLine(":ve").action == claQuit

  test "an abbreviation stays unknown to the host until it is executed":
    let parsed = parser.parseCommandLine(":ve")
    check parsed.action == claUnknown
    check parser.execute(parsed).kind == claVersion

  test "a shell command takes priority over an abbreviation":
    parser.shellCommands["ve"] = ShellCommandEntry(command: "true")
    check parser.parseCommandLine(":ve").action == claShellCommand

  test "an abbreviation stops when its command is removed":
    parser.removeAlias("version")
    check parser.parseAndExecute(":ve").kind == claUnknown

  test "an abbreviation does not reach what took over its command's name":
    parser.removeAlias("version")
    parser.shellCommands["version"] = ShellCommandEntry(command: "true")
    check parser.parseAndExecute(":ve").kind == claUnknown

    parser.addAlias("version", claQuit)
    check parser.parseAndExecute(":ve").kind == claUnknown

  test "an abbreviated action reaches the branches that read the action":
    let parsed = ParsedCommand(
      action: claUnknown, abbreviatedAction: some(claNnoremap), args: @["a", "b"]
    )
    let result = parser.execute(parsed)
    check result.kind == claNmap
    check result.noremap

  test "an abbreviation splits an embedded bang":
    let parsed = parser.parseCommandLine(":ve!x")
    check "force" in parsed.flags
    check parsed.args == @["x"]
    check parser.execute(parsed).kind == claVersion

  test "argText is the arguments as typed, after an embedded bang too":
    check parser.parseCommandLine(":e  a\tb ").argText == "a\tb "
    check parser.parseCommandLine(":w!a  b").argText == "a  b"
    check parser.parseCommandLine(":w! a").argText == "a"
    check parser.parseCommandLine(":q").argText == ""

  test "Execute :build":
    let result = parser.parseAndExecute(":build")
    check result.kind == claBuild

  test "Execute :debug":
    let result = parser.parseAndExecute(":debug")
    check result.kind == claDebug

  test "Execute :conf":
    let result = parser.parseAndExecute(":conf")
    check result.kind == claConfig

  test "Execute :putConfigFile":
    let result = parser.parseAndExecute(":putconfigfile")
    check result.kind == claPutConfigFile

  test "Execute :moerc":
    let result = parser.parseAndExecute(":moerc")
    check result.kind == claEditConfigFile

  test "Execute :stripws":
    let result = parser.parseAndExecute(":stripws")
    check result.kind == claStripWhitespace

  test "Execute :lspLog":
    let result = parser.parseAndExecute(":lsplog")
    check result.kind == claLspLog

  test "Execute :lspFormat":
    let result = parser.parseAndExecute(":lspformat")
    check result.kind == claLspFormat

  test "Execute :lspRestart":
    let result = parser.parseAndExecute(":lsprestart")
    check result.kind == claLspRestart

  test "Execute :lspFold":
    let result = parser.parseAndExecute(":lspfold")
    check result.kind == claLspFold

  test "Execute :lspExeCommand with command":
    let result = parser.parseAndExecute(":lspexecommand someCommand")
    check result.kind == claLspExecuteCommand
    check result.lspCommand == "someCommand"
    check result.lspCommandArgs.len == 0

  test "Execute :lspExeCommand with command and args":
    let result = parser.parseAndExecute(":lspexecommand someCommand arg1 arg2")
    check result.kind == claLspExecuteCommand
    check result.lspCommand == "someCommand"
    check result.lspCommandArgs == @["arg1", "arg2"]

  test "Execute :lspExeCommand without command returns error":
    let result = parser.parseAndExecute(":lspexecommand")
    check result.kind == claUnknown

  test "Execute :lspCallHierarchyIncoming":
    let result = parser.parseAndExecute(":lspcallhierarchyincoming")
    check result.kind == claLspCallHierarchyIncoming

  test "Execute :lspCallHierarchyOutgoing":
    let result = parser.parseAndExecute(":lspcallhierarchyoutgoing")
    check result.kind == claLspCallHierarchyOutgoing

suite "CommandLine - parseCommandLine edge cases":
  setup:
    let parser = newCommandLineParser()
    parser.addAlias("q", claQuit)
    parser.addAlias("w", claSave)

  test "Case insensitive command parsing :Q":
    let cmd = parser.parseCommandLine(":Q")
    check cmd.action == claQuit

  test "Case insensitive command parsing :W":
    let cmd = parser.parseCommandLine(":W")
    check cmd.action == claSave

  test "Multiple arguments":
    let cmd = parser.parseCommandLine(":w file1.txt file2.txt")
    check cmd.action == claSave
    check cmd.args == @["file1.txt", "file2.txt"]

  test "Parse a substitute a blank after its range":
    let cmd = parser.parseCommandLine(":.,. s/foo/bar/")
    check cmd.action == claSubstitute

  test "Parse :.s/foo/bar/":
    let cmd = parser.parseCommandLine(":.s/foo/bar/")
    check cmd.action == claSubstitute

suite "CommandLine - parseSubstituteCommand edge cases":
  test "A blank after the range :.,. s/foo/bar/":
    let result = parseSubstituteCommand(":.,. s/foo/bar/")
    check result.isValid
    check result.pattern == "foo"

  test "Invalid range with letters :a,bs/foo/bar/":
    let result = parseSubstituteCommand(":a,bs/foo/bar/")
    check result.isValid == false

  test "Trailing backslash in replacement :s/foo/bar\\":
    let result = parseSubstituteCommand(":s/foo/bar\\")
    check result.isValid == true
    check result.pattern == "foo"
    check result.replacement == "bar\\"

  test "Trailing backslash in flags :s/foo/bar/g\\":
    let result = parseSubstituteCommand(":s/foo/bar/g\\")
    check result.isValid == true
    check result.flags == "g\\"

  test "Complex pattern with regex :s/\\d+/num/g":
    let result = parseSubstituteCommand(":s/\\d+/num/g")
    check result.isValid == true
    check result.pattern == "\\d+"
    check result.replacement == "num"
    check result.flags == "g"

suite "CommandLine - execute edge cases":
  setup:
    let parser = newCommandLineParser()
    parser.addAlias("q", claQuit)

  test "Execute unknown command":
    let result = parser.parseAndExecute(":nonexistent")
    check result.kind == claUnknown
    check "Not an editor command" in result.errorMessage

  test "Execute goto without an address":
    let cmd = ParsedCommand(action: claGoto, args: @[], flags: @[], rawText: ":")
    let result = parser.execute(cmd)
    check result.kind == claUnknown
    check "No line number" in result.errorMessage

  test "Execute substitute without args":
    let cmd = ParsedCommand(action: claSubstitute, args: @[], flags: @[], rawText: ":s")
    let result = parser.execute(cmd)
    check result.kind == claUnknown

suite "CommandLine - the range a delete command carries":
  ## `parseCommandLine` strips the range once and hands it on; there is no
  ## delete-specific range parser to test any more.
  var parser: CommandLineParser

  setup:
    parser = newCommandLineParser()

  test "Simple :d acts on the current line":
    let cmd = parser.parseCommandLine(":d")
    check cmd.action == claDeleteLines
    check cmd.range.kind == erkCurrent

  test "Global :%d":
    let cmd = parser.parseCommandLine(":%d")
    check cmd.action == claDeleteLines
    check cmd.range.kind == erkAll

  test "Single line :5d":
    let cmd = parser.parseCommandLine(":5d")
    check cmd.action == claDeleteLines
    check cmd.range == exAddresses(exLine(5), exLine(5))

  test "Range :1,10d":
    let cmd = parser.parseCommandLine(":1,10d")
    check cmd.range == exAddresses(exLine(1), exLine(10))

  test "Current line range :.,.d":
    let cmd = parser.parseCommandLine(":.,.d")
    check cmd.range == exAddresses(exCurrent(), exCurrent())

  test "Mixed range :.,10d":
    let cmd = parser.parseCommandLine(":.,10d")
    check cmd.range == exAddresses(exCurrent(), exLine(10))

  test "To the last line :1,$d":
    let cmd = parser.parseCommandLine(":1,$d")
    check cmd.range == exAddresses(exLine(1), exLast())

  test ":0d parses; whether line 0 exists is not the parser's to say":
    # `:1-1d` names the same line, and the parser sees an offset there.
    check parser.parseCommandLine(":0d").action == claDeleteLines
    check parser.parseCommandLine(":1-1d").action == claDeleteLines

  test ":,5d (omitted start)":
    let cmd = parser.parseCommandLine(":,5d")
    check cmd.range == exAddresses(exCurrent(), exLine(5))

  test ":10,5d (a reverse range parses; resolution refuses it)":
    let cmd = parser.parseCommandLine(":10,5d")
    check cmd.action == claDeleteLines
    check cmd.range == exAddresses(exLine(10), exLine(5))

  test "A bare % is not a command":
    check parser.parseCommandLine(":%").action == claUnknown

  test "A range in front of no command is no command":
    for input in [":1,10xyz", ":%zzz"]:
      let cmd = parser.parseCommandLine(input)
      check cmd.action == claUnknown
      check parser.execute(cmd).errorMessage == "Not an editor command: " & input

  test "A command that takes no range refuses one (E481)":
    parser.addAlias("w", claSave)
    parser.addAlias("pwd", claPrintWorkingDir)
    parser.addAlias("bd", claBufferDelete)
    parser.shellCommands["mine"] = ShellCommandEntry(command: "ls")
    for input in [":1,2 pwd", ":1,2pw", ":.mine"]:
      let cmd = parser.parseCommandLine(input)
      check cmd.action == claUnknown
      check cmd.abbreviatedAction.isNone
      check parser.execute(cmd).errorMessage == "E481: No range allowed: " & input

  test "A named command that takes a range gets it":
    parser.addAlias("delete", claDeleteLines)
    let cmd = parser.parseCommandLine(":2,3delete")
    check cmd.action == claDeleteLines
    check cmd.range == exAddresses(exLine(2), exLine(3))

  test "Blanks and colons around the range are skipped, as in Vim":
    for input in [":1,2 d", ": 1 , 2 d", ":1 ,2d", "::1,2:d", ":1,2\td"]:
      let cmd = parser.parseCommandLine(input)
      check cmd.action == claDeleteLines
      check cmd.range == exAddresses(exLine(1), exLine(2))
    check parser.parseCommandLine(":% !sort -r").args == @["sort -r"]
    check parser.parseCommandLine(":% s/a/b/").argText == "/a/b/"
    check parser.parseCommandLine(":1,2 substitute/a/b/").argText == "/a/b/"
    check parser.parseCommandLine(": 5 ").action == claGoto
    check parser.parseCommandLine(": !ls").action == claShellCommand

  test "A command that takes a range in Vim alone says so":
    parser.addAlias("w", claSave)
    parser.addAlias("bd", claBufferDelete)
    for input in [":5w", ":%w!", ":1,2w!file", ":1,2bd2"]:
      let cmd = parser.parseCommandLine(input)
      check cmd.action == claUnknown
      check parser.execute(cmd).errorMessage == "A range is not supported here: " & input

  test "The delete command runs with nothing after it, however it is spelled":
    parser.addAlias("delete", claDeleteLines)
    for name in ["d", "delete"]:
      for rest in ["", " "]:
        check parser.parseAndExecute(":1,2" & name & rest).kind == claDeleteLines
      for rest in [" foo", " 3", " a"]:
        check "E488" in parser.parseAndExecute(":%" & name & rest).errorMessage
      for rest in ["!", "! foo"]:
        check "E477" in parser.parseAndExecute(":%" & name & rest).errorMessage
    # The same however it is spaced.
    check "E488" in parser.parseAndExecute(":d2").errorMessage
    check "E477" in parser.parseAndExecute(":%d!foo").errorMessage

  test "A user's alias of d wins":
    parser.addAlias("d", claBufferDelete)
    check parser.parseCommandLine(":d 3").action == claBufferDelete
    # With a range too, so the alias refuses the range it does not take.
    let cmd = parser.parseCommandLine(":1,2d")
    check cmd.action == claUnknown
    check cmd.refusal == "A range is not supported here: :1,2d"

  test "What follows :s is never read as a command of its own":
    parser.addAlias("s", claSubstitute)
    for input in [":%s s/a b/c/", ":s s/a/b/", ":%s 1,2s/x/y/", ":%s", ":s x"]:
      check parser.parseAndExecute(input).kind == claUnknown
    check parser.parseAndExecute(":%s!a!b!").errorMessage ==
      "Only / is supported as the :s delimiter"

  test "A blank before the pattern is skipped, as in Vim, and one in it is kept":
    parser.addAlias("s", claSubstitute)
    for input in [":%s /a b/c d/g", ":%s/a b/c d/g", ":%substitute/a b/c d/g"]:
      let r = parser.parseAndExecute(input)
      check r.kind == claSubstitute
      check (r.pattern, r.replacement, r.substituteFlagsText) == ("a b", "c d", "g")
    check parser.parseAndExecute(":s/ a /  ").pattern == " a "
    check parser.parseAndExecute(":s/ a /  ").replacement == "  "

  test "s runs into its pattern whatever an alias makes of it":
    parser.addAlias("s", claSave)
    check parser.parseCommandLine(":s/a/b/").action == claSubstitute
    check parser.parseCommandLine(":s /tmp/x").action == claSave
    # In lowercase only, as Vim.
    check parser.parseCommandLine(":S/a/b/").action == claUnknown

  test "An abbreviation of substitute takes a blank before the pattern":
    let builtin = newBuiltinCommandLineParser()
    for input in [":sub /a/b/", ":%subs /a/b/", ":su/a/b/"]:
      check builtin.parseAndExecute(input).kind == claSubstitute
    check not parser.parseSubstitute(":s /tmp/x").isValid
    for input in [":sub /a/b/", ":%subs /a/b/"]:
      check builtin.parseSubstitute(input).isValid

  test "A shell command named d leaves d to delete, spelled any way":
    parser.shellCommands["d"] = ShellCommandEntry(command: "true")
    for input in [":d", ":5d", ":d2", ":5d2"]:
      check parser.parseCommandLine(input).action == claDeleteLines

  test "An unreadable range says why":
    let cmd = parser.parseCommandLine(":99999999999999999999d")
    check "out of range" in parser.execute(cmd).errorMessage

suite "CommandLine - parseCommandLine delete commands":
  var parser: CommandLineParser

  setup:
    parser = newCommandLineParser()
    parser.addAlias("delete", claDeleteLines)

  test "Parse :%d":
    let result = parser.parseCommandLine(":%d")
    check result.action == claDeleteLines
    check result.range.kind == erkAll

  test "Parse :1,5d":
    let result = parser.parseCommandLine(":1,5d")
    check result.action == claDeleteLines
    check result.range == exAddresses(exLine(1), exLine(5))

  test "Parse :delete (alias)":
    let result = parser.parseCommandLine(":delete")
    check result.action == claDeleteLines

suite "CommandLine - execute delete commands":
  var parser: CommandLineParser

  setup:
    parser = newCommandLineParser()
    parser.addAlias("delete", claDeleteLines)

  test "Execute :%d":
    let cmd = ParsedCommand(
      action: claDeleteLines, range: ExLineRange(kind: erkAll), rawText: ":%d"
    )
    let result = parser.execute(cmd)
    check result.kind == claDeleteLines
    check result.deleteRange.kind == erkAll

  test "Execute :1,10d":
    let cmd = ParsedCommand(
      action: claDeleteLines,
      range: exAddresses(exLine(1), exLine(10)),
      rawText: ":1,10d",
    )
    let result = parser.execute(cmd)
    check result.kind == claDeleteLines
    check result.deleteRange.kind == erkAddresses
    check result.deleteRange.first == exLine(1)
    check result.deleteRange.last == exLine(10)

  test "Execute :d without args (current line)":
    let cmd =
      ParsedCommand(action: claDeleteLines, args: @[], flags: @[], rawText: ":d")
    let result = parser.execute(cmd)
    check result.kind == claDeleteLines
    check result.deleteRange.kind != erkAll
    check result.deleteRange.kind != erkAddresses

suite "CommandLine - parseSubstituteFlags":
  # Expectations are Vim 9.2's.
  test "The last of i and I wins":
    check parseSubstituteFlags("gi").ignoreCase
    check not parseSubstituteFlags("iI").ignoreCase
    check parseSubstituteFlags("Ii").ignoreCase

  test "Without i and I the options decide":
    check not parseSubstituteFlags("g").ignoreCase
    check parseSubstituteFlags("g", optionsIgnoreCase = true).ignoreCase
    check not parseSubstituteFlags("I", optionsIgnoreCase = true).ignoreCase

  test "`g` toggles":
    check parseSubstituteFlags("g").global
    check not parseSubstituteFlags("gg").global

  test "Reading stops at what is no flag":
    let flags = parseSubstituteFlags("gxi")
    check flags.global
    check not flags.ignoreCase
    check flags.trailing == "xi"

  test "`&` only starts the flags":
    check parseSubstituteFlags("&g").trailing == ""
    check parseSubstituteFlags("g&").trailing == "&"

  test "A comment ends the flags":
    check parseSubstituteFlags("g\"note").trailing == ""
    check parseSubstituteFlags("g \"note").trailing == ""

  test "Spaces after the flags are no trailing characters":
    check parseSubstituteFlags("g  ").trailing == ""

  test "`e` is read, not skipped":
    check parseSubstituteFlags("ge").noError
    check parseSubstituteFlags("ge").global
    check not parseSubstituteFlags("g").noError

  test "`e` toggles, as `g` does":
    # Vim 9.2: `:%s/zzz/x/ee` reports E486, `eee` does not.
    check not parseSubstituteFlags("ee").noError
    check parseSubstituteFlags("eee").noError

  test "`c` is refused unless `n` makes it count":
    check parseSubstituteFlags("gc").refusal != ""
    check parseSubstituteFlags("cc").refusal == ""
    check parseSubstituteFlags("cn").refusal == ""

  test "Trailing characters refuse the :s":
    let parser = newCommandLineParser()
    for command in [
      ":s/Foo/Y/gxi", ":s/Foo/Y/ i", ":s/a/x/c/g", ":s/a/x/g/", ":s/a/x/\\g",
      ":s/a/x/g&",
    ]:
      let result = parser.parseAndExecute(command)
      check result.kind == claUnknown
      check result.errorMessage.startsWith("E488")

  test "`c` refuses the :s":
    let result = newCommandLineParser().parseAndExecute(":%s/a/b/gc")
    check result.kind == claUnknown

  test "`i` and `I` hold on a parser without the options":
    let parser = newCommandLineParser()
    check parser.parseAndExecute(":s/Foo/x/i").substituteFlags.ignoreCase
    check not parser.parseAndExecute(":s/foo/x/I").substituteFlags.ignoreCase
    check not parser.parseAndExecute(":s/foo/x/").substituteFlags.ignoreCase

  test "Without a flag the parser asks the options":
    let parser = newCommandLineParser()
    parser.optionsIgnoreCase = proc(pattern: string, noSmartcase: bool): bool =
      pattern == "foo"
    check parser.parseAndExecute(":s/foo/x/").substituteFlags.ignoreCase
    check not parser.parseAndExecute(":s/Foo/x/").substituteFlags.ignoreCase
    check not parser.parseAndExecute(":s/foo/x/I").substituteFlags.ignoreCase

  test "An empty :s pattern is the last search's":
    let parser = newCommandLineParser()
    parser.lastSearch = proc(): SubstitutePattern =
      SubstitutePattern(pattern: "\\<foo\\>", noSmartcase: true)
    let result = parser.parseAndExecute(":%s//bar/g")
    check result.kind == claSubstitute
    check result.pattern == "\\<foo\\>"
    check result.noSmartcase
    check result.replacement == "bar"
    check result.substituteFlags.global
    check result.substituteRange.kind == erkAll

  test "Vim's do_sub asks the options about the reused :s pattern":
    let parser = newCommandLineParser()
    parser.lastSearch = proc(): SubstitutePattern =
      SubstitutePattern(pattern: "\\<Foo\\>", noSmartcase: true)
    var asked = SubstitutePattern()
    parser.optionsIgnoreCase = proc(pattern: string, noSmartcase: bool): bool =
      asked = SubstitutePattern(pattern: pattern, noSmartcase: noSmartcase)
      true
    check parser.parseAndExecute(":s//x/").substituteFlags.ignoreCase
    # As Vim's spats keep no_scs, * leaves 'smartcase' out of the reused one.
    check asked == SubstitutePattern(pattern: "\\<Foo\\>", noSmartcase: true)

  test "A typed :s pattern takes 'smartcase', as / does":
    let parser = newCommandLineParser()
    parser.lastSearch = proc(): SubstitutePattern =
      SubstitutePattern(pattern: "\\<foo\\>", noSmartcase: true)
    let result = parser.parseAndExecute(":s/a.b/x/")
    check result.pattern == "a.b"
    check not result.noSmartcase

  test "Trailing characters still refuse an empty :s pattern first, as Vim":
    let parser = newCommandLineParser()
    let result = parser.parseAndExecute(":s//x/gxi")
    check result.kind == claUnknown
    check result.errorMessage.startsWith("E488")
