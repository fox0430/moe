## Shared test helpers for clipboard-related tests.

import
  std/[monotimes, options, os, osproc, sequtils, streams, strutils, tempfiles, times]

import ../src/moepkg/clipboard
import ../src/moepkg/config

const fakeClipboardContent* = "fake system clipboard content"

const DisplayUnreachableMarkers = [
  "can't open display", # xclip, xsel
  "failed to connect to a wayland server", # wl-clipboard
]

proc displayVariable(tool: ClipboardTool): string =
  case tool
  of cbtXsel, cbtXclip: "DISPLAY"
  of cbtWlClipboard: "WAYLAND_DISPLAY"
  of cbtWin32yank, cbtPbcopy: ""

proc exitsInTime(p: Process, limit = initDuration(seconds = 3)): bool =
  ## Whether `p` exits within `limit`. Kills it otherwise.
  let deadline = getMonoTime() + limit
  while p.running():
    if getMonoTime() > deadline:
      p.kill()
      discard p.waitForExit()
      return false
    sleep(10)
  true

proc readProbeStderr(argv: seq[string]): Option[string] =
  ## Stderr of `argv`, or none if it runs past a few seconds. Stdout is
  ## dropped so a large selection cannot fill the pipe.
  when defined(posix):
    let p = startProcess(
      "/bin/sh",
      args = ["-c", "exec " & quoteShellCommand(argv) & " </dev/null >/dev/null"],
      options = {poStdErrToStdOut},
    )
    defer:
      p.close()
    if not p.exitsInTime():
      return none(string)
    some(p.outputStream.readAll())
  else:
    some("")

var displayReachable: array[ClipboardTool, Option[bool]]

proc requiredClipboardTools(): set[ClipboardTool] =
  ## Tools named in MOE_TEST_CLIPBOARD_TOOLS (comma separated, as in the
  ## config, e.g. "xsel,xclip"). A name that is no tool stops the run, so a
  ## typo cannot quietly drop a requirement.
  for name in getEnv("MOE_TEST_CLIPBOARD_TOOLS").split(','):
    let name = name.strip()
    if name.len == 0:
      continue
    var found = false
    for tool in ClipboardTool:
      if $tool == name:
        result.incl tool
        found = true
    if not found:
      raise newException(
        ValueError, "MOE_TEST_CLIPBOARD_TOOLS: unknown clipboard tool: " & name
      )

proc canUseClipboardTool*(tool: ClipboardTool): bool =
  ## Whether the tests of the real `tool` can run: it is installed, its
  ## display variable is set, and the display answers. A sandbox or a
  ## headless session can set the variable with no server behind it. A tool
  ## named in MOE_TEST_CLIPBOARD_TOOLS always runs, so CI fails instead of
  ## skipping when it loses the tool or its display.
  if tool in requiredClipboardTools():
    return true
  for operation in ClipboardOperation:
    let argv = getClipboardCommand(tool, operation).get(@[])
    if argv.len == 0 or findExe(argv[0]).len == 0:
      return false
  let variable = displayVariable(tool)
  if variable.len > 0 and not existsEnv(variable):
    return false
  if displayReachable[tool].isNone:
    # A display that hangs instead of refusing is as unusable as one that
    # refuses: the tests would block on it until their own timeouts.
    let
      probe = readProbeStderr(getClipboardCommand(tool, ClipboardOperation.read).get())
      reason =
        if probe.isNone:
          "the display did not answer within 3 seconds"
        elif DisplayUnreachableMarkers.anyIt(it in probe.get().toLowerAscii()):
          probe.get().strip().splitLines()[0]
        else:
          ""
    if reason.len > 0:
      stderr.writeLine("  skipping the tests of ", tool, ": ", reason)
    displayReachable[tool] = some(reason.len == 0)
  displayReachable[tool].get()

proc primaryProbeCommands(tool: ClipboardTool): tuple[write, read: string] =
  ## Spelled out rather than taken from clipboard.nim, so a wrong command there
  ## fails the tests instead of skipping them.
  case tool
  of cbtWlClipboard:
    ("wl-copy --primary", "wl-paste -n --primary")
  of cbtXsel:
    ("xsel -i -p", "xsel -o -p")
  of cbtXclip:
    ("xclip -selection primary -i", "xclip -selection primary -o")
  of cbtWin32yank, cbtPbcopy:
    ("", "")

proc writePrimaryProbe(command, text: string): bool =
  ## Whether `command` takes `text` as PRIMARY. No pipes: the writer stays in
  ## the background to serve the selection and would hold them open.
  let p = startProcess(
    "/bin/sh",
    # `exec`, so a timeout kills the tool and not just the shell.
    args = ["-c", "exec " & command & " >/dev/null 2>&1 <<EOF\n" & text & "\nEOF\n"],
    options = {poParentStreams},
  )
  defer:
    p.close()
  p.exitsInTime() and p.peekExitCode() == 0

proc readPrimaryProbe(command: string): string =
  ## What `command` reads from PRIMARY, or "" if it runs past half a second.
  let p = startProcess(
    "/bin/sh", args = ["-c", "exec " & command & " </dev/null 2>/dev/null"]
  )
  defer:
    p.close()
  if p.exitsInTime(initDuration(milliseconds = 500)):
    result = p.outputStream.readAll().strip()

proc primaryKeepsWrite(tool: ClipboardTool): bool =
  let commands = primaryProbeCommands(tool)
  if commands.write.len == 0:
    return false
  # Unique, so an earlier probe's text is not taken for this one's.
  let text = "moe-primary-probe-" & $getCurrentProcessId() & "-" & $getMonoTime().ticks
  if not writePrimaryProbe(commands.write, text):
    return false
  # A read can stall while the selection changes hands, so try again.
  let deadline = getMonoTime() + initDuration(seconds = 3)
  for _ in 1 .. 10:
    if readPrimaryProbe(commands.read) == text:
      return true
    if getMonoTime() > deadline:
      break
    sleep(100)

proc canUsePrimarySelection*(tool: ClipboardTool): bool =
  ## Whether PRIMARY keeps what `tool` itself writes to it. A desktop can stop
  ## serving PRIMARY while CLIPBOARD still works, and can recover later, so the
  ## answer is not cached. A tool named in MOE_TEST_CLIPBOARD_TOOLS is not
  ## probed, as in `canUseClipboardTool`.
  if tool in requiredClipboardTools():
    return true
  result = primaryKeepsWrite(tool)
  if not result:
    stderr.writeLine(
      "  skipping the PRIMARY checks of ", tool,
      ": PRIMARY does not return what the tool wrote",
    )

proc clipboardFilePath*(fakeDir: string): string =
  ## Path of the fake CLIPBOARD selection content file.
  fakeDir / "clipboard.txt"

proc primaryFilePath*(fakeDir: string): string =
  ## Path of the fake PRIMARY selection content file.
  fakeDir / "primary.txt"

proc installFakeClipboardTool*(content: string): string =
  ## Install a fake `xclip` at the front of PATH that records and serves
  ## CLIPBOARD/PRIMARY content in files under its directory. Tests rewrite
  ## the files to simulate external selection changes and read them back to
  ## observe writes. Returns the directory to pass to
  ## `removeFakeClipboardTool`, or "" where a fake executable cannot be
  ## installed.
  when defined(posix):
    let fakeDir = createTempDir("moe-registers-test-", "")
    writeFile(fakeDir / "clipboard.txt", content)
    writeFile(fakeDir / "primary.txt", content)
    let fakeTool = fakeDir / "xclip"
    writeFile(
      fakeTool,
      "#!/bin/sh\n" & "case \"$*\" in\n" & "  *\"-selection primary -i\"*) cat >\"" &
        fakeDir & "/primary.txt\" ;;\n" & "  *\"-selection primary\"*) cat \"" & fakeDir &
        "/primary.txt\" ;;\n" & "  *\"-i\") cat >\"" & fakeDir & "/clipboard.txt\" ;;\n" &
        "  *) cat \"" & fakeDir & "/clipboard.txt\" ;;\n" & "esac\n",
    )
    setFilePermissions(fakeTool, {fpUserRead, fpUserWrite, fpUserExec})
    putEnv("PATH", fakeDir & ":" & getEnv("PATH"))
    return fakeDir
  else:
    return ""

proc removeFakeClipboardTool*(fakeDir: string) =
  ## Restore PATH and delete the fake tool installed by
  ## `installFakeClipboardTool`.
  let prefix = fakeDir & ":"
  let currentPath = getEnv("PATH")
  if currentPath.startsWith(prefix):
    putEnv("PATH", currentPath[prefix.len .. ^1])
  removeDir(fakeDir)

proc installFakeWlClipboardTool*(content: string, stayRunning = false): string =
  ## Install fake `wl-copy`/`wl-paste` executables at the front of PATH.
  ## With `stayRunning` the fake wl-copy keeps running after the write (a
  ## non-forking wl-copy): the write is unconfirmed, the claim window stays
  ## open, and the first read returns the pre-write content. Without it the
  ## fake exits right away (wl-clipboard 2.x), confirming the write.
  ## Returns the directory to pass to `removeFakeClipboardTool`, or ""
  ## where a fake executable cannot be installed.
  when defined(posix):
    let fakeDir = createTempDir("moe-registers-test-", "")
    writeFile(fakeDir / "clipboard.txt", content)
    writeFile(fakeDir / "primary.txt", content)
    let fakeWlCopy = fakeDir / "wl-copy"
    # A stale snapshot of the previous selection is served only while the
    # fake wl-copy keeps running; a wl-copy that exits right away has
    # handed the selection over, so later reads see the current content.
    let staleSnapshot =
      if stayRunning: "cp \"$base.txt\" \"$base.stale.txt\" 2>/dev/null\n" else: ""
    let keepRunning = if stayRunning: "\nsleep 2\n" else: ""
    writeFile(
      fakeWlCopy,
      "#!/bin/sh\n" & "if [ \"$1\" = \"--primary\" ]; then base=\"" & fakeDir &
        "/primary\"; " & "else base=\"" & fakeDir & "/clipboard\"; fi\n" & staleSnapshot &
        "cat > \"$base.txt\"\n" & keepRunning,
    )
    setFilePermissions(fakeWlCopy, {fpUserRead, fpUserWrite, fpUserExec})
    let fakeWlPaste = fakeDir / "wl-paste"
    writeFile(
      fakeWlPaste,
      "#!/bin/sh\n" & "if [ \"$2\" = \"--primary\" ]; then base=\"" & fakeDir &
        "/primary\"; " & "else base=\"" & fakeDir & "/clipboard\"; fi\n" &
        "if [ -f \"$base.stale.txt\" ]; then cat \"$base.stale.txt\"; " &
        "rm -f \"$base.stale.txt\"; else cat \"$base.txt\"; fi\n",
    )
    setFilePermissions(fakeWlPaste, {fpUserRead, fpUserWrite, fpUserExec})
    putEnv("PATH", fakeDir & ":" & getEnv("PATH"))
    return fakeDir
  else:
    return ""

proc waitForClipboardWrite*(fakeDir: string, expected: string) =
  ## Poll until the fake `wl-copy` write has landed in the CLIPBOARD file;
  ## fails loudly on timeout so a late write cannot skew later assertions.
  var tries = 0
  var landed = false
  while tries < 50:
    if readFile(clipboardFilePath(fakeDir)) == expected:
      landed = true
      break
    sleep(10)
    inc tries
  doAssert landed, "fake wl-copy write did not land within 500ms: " & expected
