## Check what `==` does to code that is already indented, to compare two versions
## of its rules.
##
## Usage:
##   nim c -d:release -o:/tmp/reindent_check tools/reindent_check.nim
##   /tmp/reindent_check run [--lines:N] FILE... > new.tsv   ("-" reads the paths
##                                                            from stdin)
##   /tmp/reindent_check compare old.tsv new.tsv
##
## `run` puts each line, the rest of the file as it is, in four states and
## prints those that `==` does not bring to the indent they have in the file:
##   kept    as it is: a line printed is one that `==` breaks
##   flat    without its indent
##   deeper  a step too deep: a line printed is one that `==` leaves wrong
##   far     three steps too deep, the same
## The last two say whether the rules let a line keep too much.
##
## `compare` prints the lines that only the new run has, then, after `moved`,
## those that both have wrong but at another indent.
##
## To compare with another commit, build this file in a worktree of it. A copied
## `nimble.paths` there must not name the `src` of this one.

import std/[algorithm, options, os, parseutils, strutils, tables]

import pkg/results

import ../src/moepkg/[buffer, config, highlight, types]
import ../src/moepkg/buffer/highlight as buffer_highlight
import ../src/moepkg/command_handlers/[insert_commands, line_indent]
import ../src/moepkg/syntax/tokenizer

type State = enum
  sKept = "kept"
  sFlat = "flat"
  sDeeper = "deeper"
  sFar = "far"

const TabWidth = 4

proc indentOf(line: string): string =
  line[0 ..< line.skipWhile({' ', '\t'})]

proc indentUnit(lines: seq[string]): tuple[tabs: bool, width: int] =
  ## What the file is indented with: the most frequent step in between lines.
  var
    tabs, spaces, previous: int
    steps: CountTable[int]
  for line in lines:
    let indent = line.indentOf
    if indent.len == line.len:
      continue
    if indent.startsWith('\t'):
      inc tabs
    elif indent.len > 0:
      inc spaces
      if indent.len - previous in 2 .. 8:
        steps.inc indent.len - previous
    previous = indent.len
  if tabs > spaces:
    (true, TabWidth)
  elif steps.len > 0:
    (false, steps.largest.key)
  else:
    (false, 2)

proc putLine(buffer: TextBuffer, line: int, text: string) =
  if buffer.getLine(line) != text:
    discard buffer
      .replaceLineSpans(@[LineEdit(start: line, delete: 1, insert: @[text])])
      .expect("the line is replaced")
    buffer.updateHighlight()

proc checkFile(path: string, maxLines: int, isNamed: bool, checked: var int): bool =
  ## False when the file cannot be read. Those with text, in a language
  ## with rules, count in `checked`. `isNamed` for one from the command line,
  ## not from a list.
  if path.dirExists:
    # As `find` and `git ls-files` list them.
    return true
  if path.symlinkExists and not path.fileExists:
    # `git ls-files` lists a dangling link too.
    if isNamed:
      stderr.writeLine "cannot open: ", path
    return not isNamed
  let language = path.detectLanguage
  if language == langNone:
    # A mistyped name may have none either.
    result = path.fileExists
    if not result:
      stderr.writeLine "cannot open: ", path
    return
  var lines =
    try:
      path.readFile.replace("\r\n", "\n").splitLines
    except IOError as e:
      stderr.writeLine e.msg
      return false
  if lines.len > maxLines:
    lines.setLen maxLines
  let
    (tabs, width) = lines.indentUnit
    step =
      if tabs:
        "\t"
      else:
        ' '.repeat(width)
    buffer = newTextBuffer(lines.join("\n"))
    state = EditorState(activeWindow: EditorWindow(), config: newEditorConfig())
  buffer.language = language
  buffer.localIndent =
    LocalIndent(tabStop: some(width), shiftWidth: some(0), expandTab: some(not tabs))
  buffer.updateHighlight()
  if lines.join.strip.len > 0 and buffer.lineIndent(0).kind != likNoRules:
    inc checked
  for line in 0 ..< buffer.len:
    let
      text = buffer.getLine(line)
      indent = text.indentOf
    if indent.len == text.len:
      continue
    for lineState in State:
      let start =
        case lineState
        of sKept:
          text
        of sFlat:
          text[indent.len .. ^1]
        of sDeeper:
          step & text
        of sFar:
          step.repeat(3) & text
      if lineState == sFlat and indent.len == 0:
        continue
      buffer.putLine(line, start)
      discard buffer.reindentLine(state, line).expect("the line is reindented")
      let got = buffer.getLine(line)
      buffer.updateHighlight()
      if got != text:
        echo [
          $lineState,
          path & ":" & $(line + 1),
          escape(indent, "", ""),
          escape(got.indentOf, "", ""),
          text.strip,
        ].join("\t")
      buffer.putLine(line, text)
  true

proc readResults(path: string): Table[string, string] =
  ## The lines of a run by state and place.
  for line in path.lines:
    let fields = line.split('\t', 2)
    result[fields[0] & "\t" & fields[1]] = line

proc compare(old, new: string) =
  let
    before = old.readResults
    after = new.readResults
  for state in State:
    var worse, better, moved: seq[string]
    for key, line in after:
      if not key.startsWith($state & "\t"):
        continue
      if key notin before:
        worse.add line
      elif before[key] != line:
        moved.add "moved\t" & line & "\twas " & before[key].split('\t')[3]
    for key in before.keys:
      if key.startsWith($state & "\t") and key notin after:
        better.add key
    for line in worse.sorted:
      echo line
    for line in moved.sorted:
      echo line
    stderr.writeLine state,
      ": ", worse.len, " newly wrong, ", better.len, " newly right, ", moved.len,
      " moved"

proc usage() {.noreturn.} =
  quit "usage: reindent_check run [--lines:N] FILE...|- | compare OLD NEW", 2

proc main() =
  var args = commandLineParams()
  if args.len < 2:
    usage()
  case args[0]
  of "run":
    var maxLines = 400
    args.delete 0
    if args[0].startsWith("--lines:"):
      maxLines = args[0]["--lines:".len .. ^1].parseInt
      args.delete 0
    if args.len == 0:
      usage()
    var
      isWhole = true
      checked = 0
      paths: seq[string]
    let isNamed = args != @["-"]
    if not isNamed:
      for path in stdin.lines:
        if path.len > 0:
          paths.add path
      if paths.len == 0:
        quit "no paths on stdin", 2
    else:
      paths = args
      for path in paths:
        if path.dirExists:
          stderr.writeLine path, " is a directory: name its files"
          isWhole = false
    for path in paths:
      if not path.checkFile(maxLines, isNamed, checked):
        isWhole = false
    if checked == 0:
      quit "no file was checked: do not compare this run", 1
    if not isWhole:
      quit "some files were not read: do not compare this run", 1
  of "compare":
    if args.len != 3:
      usage()
    compare(args[1], args[2])
  else:
    usage()

main()
