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

## Lifecycle guard: an Insert/Replace session owns an open transaction and the
## replay/dot-repeat state, so the sites that tear it down (focus moves, buffer
## swaps, session entry/exit) are pinned here with their file and allowed
## count. A new site fails as a violation and a stale entry fails as stale, so
## neither a leaked transaction nor a dead exception can slip through.
##
## Matching runs on comment-stripped code and never on line numbers. The parser
## self-tests below catch a scanner that degrades into "matches nothing".

import std/[unittest, os, strutils, tables]

type
  Matcher = proc(code: string): int {.nimcall.}

  Invariant = object
    name: string
    guidance: string
    ## Base names skipped entirely: the pattern is too generic to be meaningful
    ## there (unrelated `.buffer` fields, or the module that owns the API).
    skipFiles: seq[string]
    match: Matcher
    ## src-relative path -> number of sites allowed in that file.
    allow: seq[(string, int)]

proc findSrcRoot(): string =
  ## Locate src/ relative to this test file so the scan works from any CWD.
  var dir = currentSourcePath.parentDir
  for _ in 0 .. 5:
    if dirExists(dir / "src" / "moepkg"):
      return dir / "src"
    let parent = dir.parentDir
    if parent.len == 0 or parent == dir:
      break
    dir = parent
  return ""

proc stripComment(line: string): string =
  ## Cut a trailing `# comment` (double-quoted literals only; escapes are not
  ## modelled). Full-line comments collapse to an empty string.
  var inString = false
  for i in 0 ..< line.len:
    let c = line[i]
    if c == '"':
      inString = not inString
    elif c == '#' and not inString:
      return line.substr(0, i - 1)
  return line

proc isInsideString(line: string, idx: int): bool =
  var quotes = 0
  for k in 0 ..< idx:
    if line[k] == '"':
      inc quotes
  quotes mod 2 == 1

proc isIdentChar(c: char): bool =
  c.isAlphaNumeric or c == '_'

proc occurrences(code: string, token: string): seq[int] =
  ## Start offsets of `token` in code positions, requiring an identifier
  ## boundary after it and rejecting matches inside string literals. `token`
  ## may start with a dot (`.buffer`), in which case the preceding character
  ## is unconstrained.
  var pos = 0
  while pos < code.len:
    let idx = code.find(token, pos)
    if idx < 0:
      break
    let before = idx == 0 or token[0] == '.' or not isIdentChar(code[idx - 1])
    let after = idx + token.len
    let boundaryOk = after >= code.len or not isIdentChar(code[after])
    if before and boundaryOk and not code.isInsideString(idx):
      result.add(idx)
    pos = idx + 1

proc skipSpaces(code: string, start: int): int =
  result = start
  while result < code.len and code[result] in {' ', '\t'}:
    inc result

proc assignsAt(code: string, after: int, compound: bool): int =
  ## If an assignment operator starts at/after `after` (spaces skipped),
  ## return the offset just past `=`; otherwise -1. `compound` also accepts
  ## `+=` / `-=`. Comparisons (`==`, `!=`, `>=`, `<=`) are rejected.
  var p = code.skipSpaces(after)
  if compound and p < code.len and code[p] in {'+', '-'}:
    inc p
  if p >= code.len or code[p] != '=':
    return -1
  if p + 1 < code.len and code[p + 1] == '=':
    return -1
  if p > 0 and code[p - 1] in {'!', '<', '>', '=', '*', '/'}:
    return -1
  if not compound and p > 0 and code[p - 1] in {'+', '-'}:
    return -1
  return p + 1

proc countCalls(code: string, name: string): int =
  ## Calls to `name`. A definition (`proc name*(`) does not match because of
  ## the export marker, and neither does a bare mention.
  for idx in code.occurrences(name):
    let p = code.skipSpaces(idx + name.len)
    if p < code.len and code[p] == '(':
      inc result

proc matchWindowViewReplace(code: string): int =
  ## Calls that replace what a window shows. `viewBuffer` has no setter, so
  ## these three are the only way in. `retabTo` moves the tab under a view that
  ## stays put, so it abandons nothing.
  code.countCalls("setTab") + code.countCalls("setView") +
    code.countCalls("switchListing")

proc matchActivateWindow(code: string): int =
  code.countCalls("activateWindow")

proc matchActiveWindowIndexAssign(code: string): int =
  const Field = "windowManager.activeWindowIndex"
  for idx in code.occurrences(Field):
    if code.assignsAt(idx + Field.len, compound = true) >= 0:
      inc result

proc matchEndTyping(code: string): int =
  ## Ends of the session of the state's window before a move: `endTyping`
  ## itself and the two entries to it.
  code.countCalls("e.endTyping") + code.countCalls("parkTyping") +
    code.countCalls("finalizeModeForFocusMove")

proc matchCurrentTabPageAssign(code: string): int =
  const Field = "currentTabPage"
  for idx in code.occurrences(Field):
    if code.assignsAt(idx + Field.len, compound = false) >= 0:
      inc result

proc matchRecordStart(code: string): int =
  code.countCalls("startInsertRecord")

proc matchRecordEnd(code: string): int =
  code.countCalls("endInsertRecord")

proc matchSessionBeginTransaction(code: string): int =
  ## `beginTransaction` opened with one of the session descriptions. The
  ## description is what makes a transaction a session, so this catches entry
  ## points that never start a record (Replace does not).
  const Descriptions = [
    "Insert mode edit", "Append mode edit", "Visual to insert mode", "Replace mode edit"
  ]
  for idx in code.occurrences("beginTransaction"):
    let p = code.skipSpaces(idx + len("beginTransaction"))
    if p >= code.len or code[p] != '(':
      continue
    let rest = code.substr(p + 1)
    for d in Descriptions:
      if rest.startsWith('"' & d & '"'):
        inc result
        break

let Invariants = @[
  Invariant(
    name: "window view replacement",
    guidance:
      "Replacing what a window shows abandons whatever session that window " &
      "owned. A new site must finalize the session first.",
    skipFiles: @[],
    match: matchWindowViewReplace,
    allow: @[
      # The shared tab transition (one `setTab` in `moveWindowToTab`), the one
      # `syncTerminalView` site (Terminal windows hold no Insert session) and
      # the two `syncTabView` arms (a viewer resuming holds no session).
      ("moepkg/editor_window_tab.nim", 4),
      ("moepkg/editor_frame.nim", 1),
      # Entry onto the listing, and onto another one when opened again over
      # itself (its exits go through `syncTabView`).
      ("moepkg/viewer_mode.nim", 2),
      ("moepkg/command_handlers/backup_ops.nim", 4),
      # Recovery viewer list rebuild (read-only viewer, no session).
      ("moepkg/command_handlers/recovery_ops.nim", 1),
      # The log viewer's refresh, the re-read or re-scope of an open recovery
      # list, and the diff viewer's quit back to its backup manager (read-only
      # viewers).
      ("moepkg/command_handlers/viewer_ops.nim", 4),
      # Buffer and bookmark listing rebuilds (read-only viewers).
      ("moepkg/buffer_listings.nim", 1),
      # Filer / FileTree listing rebuilds. These were invisible to the old
      # line-based `.buffer =` matcher because the RHS sat on the next line.
      ("moepkg/command_handlers/result_processor.nim", 1),
      ("moepkg/command_handlers/file_ops.nim", 2),
      # FileTree buffer rebuild on resize (read-only viewer, no session).
      ("moepkg/editor_render_views.nim", 1),
      # Diff viewer redraw, in the same layout or the other (read-only viewer,
      # no session).
      ("moepkg/editor_window_layout.nim", 2),
    ],
  ),
  Invariant(
    name: "window focus move",
    guidance:
      "Focus moves must leave the session of the window being left in a " &
      "consistent state; window_manager.nim owns the primitive.",
    skipFiles: @["window_manager.nim"],
    match: matchActivateWindow,
    allow: @[
      # Onto an open viewer, off the FileTree sidebar (no session there), or
      # back onto it after a failed command.
      ("moepkg/viewer_mode.nim", 3),
      # Handing the focus back to a reused command-output split.
      ("moepkg/editor_command_output.nim", 1),
      # Off a lone FileTree sidebar onto the window that replaces it, and back
      # off a split opened without the focus (no session there yet), and
      # focusWindow and goToWindow, which end the session first.
      ("moepkg/editor_window.nim", 4),
      # Onto the FileTree sidebar just before toggleFileTree closes it.
      ("moepkg/command_handlers/editor_ops.nim", 1),
    ],
  ),
  Invariant(
    name: "active window index write",
    guidance:
      "Writing the index moves focus without going through the focus " &
      "primitive, so the session of the window being left is not consulted.",
    skipFiles: @["window_manager.nim"],
    match: matchActiveWindowIndexAssign,
    allow: @[
      ("moepkg/editor.nim", 1), # Initial window setup.
      ("moepkg/editor_window.nim", 1), # The window opened beside a lone sidebar.
      ("moepkg/command_handlers/editor_ops.nim", 1), # File tree index fixup.
    ],
  ),
  Invariant(
    name: "tab page switch",
    guidance:
      "Switching the tab page moves the focus without the focus primitive: " &
      "the session of the window left must end first.",
    skipFiles: @[],
    match: matchCurrentTabPageAssign,
    allow: @[
      # enterTabPage: goToWindow ends the session first, and so does whoever
      # closes the active window (closeWindowOf).
      ("moepkg/editor_window.nim", 1)
    ],
  ),
  Invariant(
    name: "session finalize on buffer switch",
    guidance:
      "Finalizing outside the enumerated sites either double-commits or " &
      "commits a session the caller does not own.",
    skipFiles: @[],
    match: matchEndTyping,
    allow: @[
      # `parkTyping` and `finalizeModeForFocusMove` end it through `endTyping`;
      # the latter parks too.
      ("moepkg/editor_mode.nim", 3),
      # The focus leaves the window (`parkTyping`), and moves to another, in the
      # tab page, in another one, or in one opened for a new window or for the
      # active window itself (`finalizeModeForFocusMove`).
      ("moepkg/editor_window.nim", 5),
      # The window stops taking typing (`parkTyping`): it shows another tab,
      ("moepkg/editor_window_tab.nim", 1),
      # or a viewer covers it.
      ("moepkg/viewer_mode.nim", 1),
      # The focus moves (`finalizeModeForFocusMove`): to a buffer's window,
      ("moepkg/editor_buffers.nim", 1),
      # by a click or a drag,
      ("moepkg/handler.nim", 1),
      # or by a window command, closing the tab page included.
      ("moepkg/command_handlers/window_ops.nim", 3),
    ],
  ),
  Invariant(
    name: "session record start",
    guidance: "Session entry points must stay enumerable.",
    skipFiles: @[],
    match: matchRecordStart,
    allow: @[
      ("moepkg/command_registry/insert_entry.nim", 1),
      ("moepkg/command_handlers/handler_manager.nim", 1),
    ],
  ),
  Invariant(
    name: "session record end",
    guidance: "Session exit points must stay enumerable.",
    skipFiles: @[],
    match: matchRecordEnd,
    allow: @[
      ("moepkg/editor_mode.nim", 2), ("moepkg/command_handlers/mode_dispatchers.nim", 1)
    ],
  ),
  Invariant(
    name: "session transaction open",
    guidance:
      "Every session opens its transaction with one of these descriptions, " &
      "so this sees entry points that never start a record.",
    skipFiles: @[],
    match: matchSessionBeginTransaction,
    allow: @[
      # beginInsertModeSession and beginReplaceModeSession, which every Insert
      # and Replace entry shares.
      ("moepkg/command_handlers/insert_commands.nim", 2)
    ],
  ),
]

proc nimFilesUnder(root: string): seq[string] =
  for path in walkDirRec(root):
    if path.endsWith(".nim"):
      result.add(path)

proc relativeTo(path, root: string): string =
  result = path.relativePath(root)
  when DirSep != '/':
    result = result.replace($DirSep, "/")

proc scan(
    inv: Invariant, files: seq[string], root: string
): Table[string, seq[string]] =
  ## src-relative path -> one entry per site, formatted for failure output.
  for file in files:
    if file.extractFilename in inv.skipFiles:
      continue
    let lines = readFile(file).splitLines()
    var sites: seq[string] = @[]
    for i in 0 ..< lines.len:
      let code = stripComment(lines[i])
      for _ in 0 ..< inv.match(code):
        sites.add($(i + 1) & ": " & code.strip())
    if sites.len > 0:
      result[relativeTo(file, root)] = sites

suite "Insert session lifecycle invariants":
  let srcRoot = findSrcRoot()
  let files =
    if srcRoot.len > 0:
      nimFilesUnder(srcRoot)
    else:
      @[]

  test "source tree is reachable":
    check srcRoot.len > 0
    check files.len > 0

  for inv in Invariants:
    test inv.name & ": sites match the pinned list":
      let found = scan(inv, files, srcRoot)
      let allowed = inv.allow.toTable

      var unexpected, stale: seq[string] = @[]
      for path, sites in found:
        let budget = allowed.getOrDefault(path, 0)
        if sites.len > budget:
          for s in sites[budget ..^ 1]:
            unexpected.add(path & ":" & s)
      for path, count in allowed:
        let actual = found.getOrDefault(path, @[]).len
        if actual < count:
          stale.add(path & ": pinned " & $count & ", found " & $actual)

      if unexpected.len > 0:
        echo "  ", inv.guidance
        for u in unexpected:
          echo "  UNPINNED SITE: ", u
      if stale.len > 0:
        echo "  Remove the entry, or lower its count, in Invariants."
        for s in stale:
          echo "  STALE ENTRY: ", s
      check unexpected.len == 0
      check stale.len == 0

suite "Invariant scanner self-tests":
  proc hits(m: Matcher, line: string): int =
    m(stripComment(line))

  test "window view replacement matches the primitives only":
    let m = matchWindowViewReplace
    check m.hits("e.activeWindow.setTab(newBuffer)") == 1
    check m.hits("  win.setView(buffer)") == 1
    check m.hits("  win.switchListing(buffer)") == 1
    check m.hits("win.retabTo(newBuf)") == 0
    check m.hits("proc setTab*(win: EditorWindow, buf: TextBuffer) =") == 0
    check m.hits("# win.setView(x)") == 0
    check m.hits("if w.buffer == other:") == 0

  test "focus move matches calls, not mentions":
    let m = matchActivateWindow
    check m.hits("e.windowManager.activateWindow(i)") == 1
    check m.hits("proc activateWindow*(wm: WindowManager) =") == 0
    check m.hits("# calls activateWindow(i)") == 0

  test "active window index write accepts compound assignment":
    let m = matchActiveWindowIndexAssign
    check m.hits("e.windowManager.activeWindowIndex = 0") == 1
    check m.hits("e.windowManager.activeWindowIndex += 1") == 1
    check m.hits("if e.windowManager.activeWindowIndex == 0:") == 0
    check m.hits("let i = e.windowManager.activeWindowIndex") == 0

  test "tab page switch matches writes, not reads":
    let m = matchCurrentTabPageAssign
    check m.hits("e.currentTabPage = page") == 1
    check m.hits("if page == e.currentTabPage:") == 0
    check m.hits("currentTabPage: firstTabPage,") == 0
    check m.hits("let current = e.currentTabPage") == 0

  test "session finalize matches the call, not the definition":
    let m = matchEndTyping
    check m.hits("if e.endTyping(typesOn = true):") == 1
    check m.hits("proc endTyping(e: Editor, typesOn: bool): bool =") == 0
    check m.hits("e.endTypingSession(buffer)") == 0
    check m.hits("e.parkTyping()") == 1
    check m.hits("proc parkTyping*(e: Editor) =") == 0
    check m.hits("e.finalizeModeForFocusMove(typesOn = false)") == 1

  test "record start and end match calls, not definitions":
    check matchRecordStart.hits("ctx.state.startInsertRecord(entry, count)") == 1
    check matchRecordStart.hits("proc startInsertRecord*(state: EditorState) =") == 0
    check matchRecordEnd.hits("state.endInsertRecord()") == 1
    check matchRecordEnd.hits("proc endInsertRecord*(state: EditorState) =") == 0

  test "session transaction open matches only session descriptions":
    let m = matchSessionBeginTransaction
    check m.hits("buffer.beginTransaction(\"Insert mode edit\")") == 1
    check m.hits("buffer.beginTransaction(\"Replace mode edit\", cursorPos = p)") == 1
    check m.hits("buffer.beginTransaction(\"Paste\")") == 0
    check m.hits("buffer.beginTransaction(description)") == 0

  test "an extra site in a pinned file is counted":
    let root = getTempDir() / "moe_insert_invariant_fixture"
    createDir(root / "moepkg")
    let path = root / "moepkg" / "editor_window.nim"
    writeFile(path, "e.activeWindow.setTab(a)\ne.activeWindow.setTab(b)\n")
    defer:
      removeDir(root)
    let inv = Invariant(
      name: "fixture",
      guidance: "",
      skipFiles: @[],
      match: matchWindowViewReplace,
      allow: @[("moepkg/editor_window.nim", 1)],
    )
    let found = scan(inv, @[path], root)
    check found["moepkg/editor_window.nim"].len == 2
