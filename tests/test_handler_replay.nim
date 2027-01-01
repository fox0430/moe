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

## Tests for handler.nim: long replays, and the limits on macros and mappings
## that run themselves.

import std/[unittest, options, tables, os, posix, sequtils, deques, json, importutils]
from std/tempfiles import createTempDir
from std/strutils import contains, count, endsWith, join, repeat, startsWith

import pkg/chronos
import ../src/moepkg/celina_backend
import isolation_test_helper
import
  ../src/moepkg/[
    buffer, types, modes, registers, editor, key_bindings, frontend_input,
    pending_input, key_router, completion,
  ]
import ../src/moepkg/handler {.all.}
from ../src/moepkg/types/background_process_types import BackgroundProcessCommand
import ../src/moepkg/[lsp_integration, lsp_service]
import ../src/moepkg/lsp/worker
from ../src/moepkg/lsp/protocol/types import parseServerCapabilities
import ../src/moepkg/terminal_mode
import ../src/moepkg/terminal/[pty, ansi_parser]
import ../src/moepkg/command_handlers/result_processor

import handler_test_helper

isolateUserDirs()

suite "A long replay looks for a typed Ctrl-C where it is":
  type Looks = ref object
    found: Breakcheck ## What the look `at` finds.
    at: int ## 0 for none.
    looks, finishes, draws: int
    finishedAt: int ## The looks there had been at the last finish.

  proc createLookingEditor(
      content: string, at: int, found = bcInterrupt, sliceMs = 0
  ): (Editor, Looks) =
    let e = createTestEditorWithBuffer(content)
    e.state.registers = initRegisters()
    e.keyRouter.breakcheckSliceMs = sliceMs
    let looks = Looks(found: found, at: at)

    proc render(): bool {.closure, gcsafe, raises: [].} =
      inc looks.draws
      true

    proc breakcheck(): Breakcheck {.closure, gcsafe, raises: [].} =
      inc looks.looks
      if looks.looks == looks.at: looks.found else: bcNone

    proc finish() {.closure, gcsafe, raises: [].} =
      inc looks.finishes
      looks.finishedAt = looks.looks

    e.blockingWait =
      BlockingWait(render: render, breakcheck: breakcheck, finish: finish)
    (e, looks)

  proc press(e: Editor, keys: varargs[string]) =
    for key in keys:
      check e.handleKeyCombo(parseKeyCombo(key).get)

  test "a short replay looks for nothing":
    let (e, looks) = createLookingEditor("abcdef", 1, sliceMs = 3_600_000)
    e.state.pendingInput.macroState.registers['a'] = @["x", "x"]

    e.press("@", "a")

    check e.activeBuffer.getLine(0) == "cdef"
    check looks.looks == 0
    check looks.finishes == 0

  test "a Ctrl-C stops a replay that never ends":
    # Vim 9.2 with `@a = x@a`: it runs on the empty line until a Ctrl-C.
    let (e, looks) = createLookingEditor("abcdef", 100)
    e.state.pendingInput.macroState.registers['a'] = @["x", "@", "a"]

    e.press("@", "a")

    check looks.looks == 100
    # The input taken meanwhile goes back once the last look is over.
    check looks.finishedAt == looks.looks
    check e.activeBuffer.getLine(0) == ""
    check e.keyRouter.typeahead.len == 0
    check e.state.pendingInput.macroState.playbackDepth == 0
    check e.state.mode == EditorMode.Normal

  test "the Ctrl-C is no mapping's":
    # Vim 9.2 with `inoremap <C-c> <Esc>` or `<Nop>`: a Ctrl-C typed while
    # busy stops the replay all the same (:help map_CTRL-C).
    let (e, _) = createLookingEditor("abcdef", 1)
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, "C-c", "i", asKeys = true
    ).len == 0
    e.state.pendingInput.macroState.registers['a'] = @["x", "@", "a"]

    e.press("@", "a")

    check e.keyRouter.typeahead.len == 0
    check e.state.mode == EditorMode.Normal

  test "nor is it a command a mapping binds":
    for (mode, keys) in {
      EditorMode.Normal: @["x", "@", "a"],
      EditorMode.Insert: @["i"] & "x".repeat(50).mapIt($it),
      EditorMode.Visual: @["v"] & "l".repeat(50).mapIt($it),
    }:
      let (e, _) = createLookingEditor("a".repeat(80) & "\nsecond", 5)
      check e.keyBindingRegistry.addRuntimeMapping(mode, "C-c", "delete-line").len == 0
      e.state.pendingInput.macroState.registers['a'] = keys

      e.press("@", "a")

      check e.keyRouter.typeahead.len == 0
      check e.state.mode == EditorMode.Normal
      check e.activeBuffer.len == 2

      # Typed while nothing runs, it is the mapping's again.
      if mode == EditorMode.Normal:
        e.press("C-c")
        check e.activeBuffer.len == 1

  test "a count's repeats record the Ctrl-C itself, whenever it comes":
    # They go through Vim's stuff buffer, so no mapping or register is left.
    for at in 1 .. 6:
      let (e, looks) = createLookingEditor("", 0)
      e.press("q", "b", "5", "0", "i", "x")
      looks.at = looks.looks + at

      e.press("Escape")

      check e.keyRouter.typeahead.len == 0
      check e.state.pendingInput.macroState.recording.get.keys ==
        @["5", "0", "i", "x", "<Escape>", "<C-c>"]

  test "a replay in Insert stops at an <Esc>":
    # Vim 9.2 with `@a = 'i' . repeat('x', 3000000)` and a Ctrl-C while it
    # runs: Insert ends with an ESC, which `@.` keeps.
    let (e, _) = createLookingEditor("", 5)
    e.press("q", "b")
    e.state.pendingInput.macroState.registers['a'] = @["i"] & "x".repeat(50).mapIt($it)

    e.press("@", "a")

    check e.keyRouter.typeahead.len == 0
    check e.state.mode == EditorMode.Normal
    check e.activeBuffer.getLine(0).len in 1 .. 49
    check e.state.pendingInput.macroState.recording.get.keys == @["@", "a", "<Escape>"]

  test "a replay on the command line leaves it at an <Esc>":
    # Vim 9.2 with `@a = ':let g:x = 1' . repeat(' ', 3000000)`: the line is
    # left, not run.
    let (e, _) = createLookingEditor("abc", 5)
    e.press("q", "b")
    e.state.pendingInput.macroState.registers['a'] =
      @[":", "d"] & " ".repeat(50).mapIt($it)

    e.press("@", "a")

    check e.keyRouter.typeahead.len == 0
    check not e.state.hasOverlay
    check e.activeBuffer.getLine(0) == "abc"
    check e.state.pendingInput.macroState.recording.get.keys == @["@", "a", "<Escape>"]

  test "a replay on the rename line cancels it at the Ctrl-C itself":
    # Vim 9.2's input(): `^C` is recorded, where `:` gets an ESC. A replayed
    # ESC would run the rename.
    let (e, _) = createLookingEditor("abc", 5)
    e.press("q", "b")
    e.state.enterRenameOverlay("abc", 0, 0)
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Command, "Q", "z".repeat(20).mapIt($it).join(" "), asKeys = true
    ).len == 0

    e.press("Q")

    check e.keyRouter.typeahead.len == 0
    check not e.state.hasOverlay
    check e.state.statusMessage == "Rename cancelled"
    check e.state.pendingInput.macroState.recording.get.keys == @["Q", "<C-c>"]

  test "a replay in Normal stops at the Ctrl-C itself":
    let (e, _) = createLookingEditor("abcdef", 3)
    e.press("q", "b")
    e.state.pendingInput.macroState.registers['a'] = @["x", "@", "a"]

    e.press("@", "a")

    check e.state.pendingInput.macroState.recording.get.keys == @["@", "a", "<C-c>"]

  test "with no finish to give the input back, nothing is looked for":
    let (e, looks) = createLookingEditor("abcdef", 1)
    e.blockingWait.finish = nil
    e.state.pendingInput.macroState.registers['a'] = @["x", "@", "a"]

    e.press("@", "a")

    check looks.looks == 0
    check e.keyRouter.typeahead.len == 0

  test "nothing is drawn meanwhile":
    # A frame moves viewports and list cursors, which keys read: drawn in the
    # middle, it would make a replay depend on how fast it runs.
    let (e, looks) = createLookingEditor("abcdef", 30)
    e.state.pendingInput.macroState.registers['a'] = @["x", "@", "a"]

    e.press("@", "a")

    check looks.looks == 30
    check looks.draws == 0

  test "a deadly signal ends the replay with no Ctrl-C":
    let (e, looks) = createLookingEditor("abcdef", 3, found = bcLeave)
    e.press("q", "b")
    e.state.pendingInput.macroState.registers['a'] = @["x", "@", "a"]

    e.press("@", "a")

    check looks.looks == 3
    check looks.finishedAt == 3
    check e.keyRouter.typeahead.len == 0
    check e.state.pendingInput.macroState.playbackDepth == 0
    check e.state.pendingInput.macroState.recording.get.keys == @["@", "a"]

  test "keys let go before a scroll stop at a Ctrl-C too":
    # `x` runs between the expansions, so no E223 ends them, and the last `a`
    # is held again each time. Letting go of it once takes no slice.
    let (e, looks) = createLookingEditor("", 2, sliceMs = 20)
    for (lhs, rhs) in {"a": "i b Escape a", "a b": "G"}:
      check e.keyBindingRegistry.addRuntimeMapping(
        EditorMode.Normal, lhs, rhs, noremap = false
      ).len == 0
    e.press("a")
    check e.keyRouter.isHoldingKeys

    discard e.handleScrollInput(ScrollInput(deltaPhysicalRows: 1))

    check looks.looks == 2
    check e.keyRouter.typeahead.len == 0
    check not e.keyRouter.isHoldingKeys

  test "a scroll does nothing once the keys before it are stopped":
    for found in [Breakcheck.bcNone, bcInterrupt, bcLeave]:
      let (e, _) = createLookingEditor("x\n".repeat(200), 2, found)
      for (lhs, rhs) in {"a": "j j j j", "a z": "G"}:
        check e.keyBindingRegistry.addRuntimeMapping(EditorMode.Normal, lhs, rhs).len ==
          0
      e.press("a")
      check e.keyRouter.isHoldingKeys

      let outcome = e.handleScrollInput(ScrollInput(deltaPhysicalRows: 3))

      check outcome.handled == (found == Breakcheck.bcNone)
      check e.keyRouter.typeahead.len == 0

  test "the Ctrl-C drops the shell commands the replay queued":
    let (e, _) = createLookingEditor("abc", 40)
    e.state.pending.add PendingAsyncOp(kind: paoShellCommand, command: "before")
    e.state.pendingInput.macroState.registers['a'] =
      @[":", "!", "d", "<Enter>", "@", "a"]

    e.press("@", "a")

    check e.state.pending.mapIt(it.command) == @["before"]
    check e.state.statusMessage.startsWith("Interrupted: ")
    check e.state.statusMessage.endsWith(" not run")

  test "the Ctrl-C tells of one command not run, and of none otherwise":
    for (first, message) in {
      @[":", "!", "d", "<Enter>"]: "Interrupted: 1 queued command not run",
      @["l"]: "Type :qa and press <Enter> to exit",
    }:
      let (e, _) = createLookingEditor("a".repeat(80), 20)
      e.state.pendingInput.macroState.registers['a'] = first & newSeqWith(50, "l")

      e.press("@", "a")

      check e.state.pending.len == 0
      check e.state.statusMessage == message

  test "a Ctrl-C after any key leaves Visual, an operand wait too":
    for keys in [@["f", "a"], @["g", "e"], @["i", "w"]]:
      for at in 3 .. 8:
        # From the middle, so that no motion fails and ends the replay.
        let (e, looks) = createLookingEditor("a ".repeat(40), 0)
        e.press("4", "0", "l")
        looks.at = looks.looks + at
        e.state.pendingInput.macroState.registers['a'] = @["v"] & cycle(keys, 20)

        e.press("@", "a")

        check looks.looks == looks.at
        check e.state.mode == EditorMode.Normal
        check not e.state.pendingInput.isActive(e.keyRouter.registry)
        check e.keyRouter.typeahead.len == 0

  test "a Ctrl-C in an operand wait does not resume Insert":
    for at in 3 .. 8:
      let (e, looks) = createLookingEditor("c".repeat(80), at)
      e.state.pendingInput.macroState.registers['a'] =
        @["i", "<C-o>", "f"] & newSeqWith(20, "c")

      e.press("@", "a")

      check looks.looks == at
      check e.state.mode == EditorMode.Normal
      check e.state.insertResume.stage == irNone
      check not e.state.pendingInput.isActive(e.keyRouter.registry)

  test "a Ctrl-C in an operand wait after Ctrl-o leaves the cursor in place":
    # The fifth look falls right after the `f`.
    let (e, looks) = createLookingEditor("c".repeat(80), 5)
    e.cursor = BufferPosition(line: 0, column: 20)
    e.state.pendingInput.macroState.registers['a'] =
      @["i", "<C-o>", "f"] & newSeqWith(20, "c")

    e.press("@", "a")

    check looks.looks == 5
    check e.state.mode == EditorMode.Normal
    check e.cursor == BufferPosition(line: 0, column: 20)

  test "a Ctrl-C in the middle of an Insert mapping's keys leaves Insert":
    for at in 2 .. 7:
      let (e, looks) = createLookingEditor("", at)
      check e.keyBindingRegistry.addRuntimeMapping(
        EditorMode.Insert, "z z", "delete-line"
      ).len == 0
      e.press("q", "b")
      e.state.pendingInput.macroState.registers['a'] = @["i"] & newSeqWith(21, "z")

      e.press("@", "a")

      check looks.looks == at
      check e.state.mode == EditorMode.Normal
      check e.keyRouter.typeahead.len == 0

  test "a deadly signal drops them too":
    let (e, _) = createLookingEditor("abc", 40, found = bcLeave)
    e.state.pendingInput.macroState.registers['a'] =
      @[":", "!", "d", "<Enter>", "@", "a"]

    e.press("@", "a")

    check e.state.pending.len == 0

  test "the Ctrl-C drops a queued run's work dir":
    let (e, _) = createLookingEditor("abc", 1)
    let workDir = createTempDir("moe-test-", "-run")
    defer:
      removeDir(workDir)
    let look = e.blockingWait.breakcheck
    e.blockingWait.breakcheck = proc(): Breakcheck {.closure, gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        e.state.pending.add PendingAsyncOp(
          kind: paoQuickRun, quickRun: (BackgroundProcessCommand(), "", workDir)
        )
        look()
    e.state.pendingInput.macroState.registers['a'] = @["x", "@", "a"]

    e.press("@", "a")

    check e.state.pending.len == 0
    check not dirExists(workDir)

  test "the Ctrl-C closes a picker, from a wait for a key too":
    for keys in [@["f", "o"], @["C-r"], @["C-q"]]:
      let (e, looks) = createLookingEditor("abc", 0)
      e.press(":", "p", "i", "c", "k", "e", "r", " ", "b", "u", "f", "f", "e", "r", "s")
      e.press("Enter")
      check e.state.isPickerOverlay
      looks.at = looks.looks + keys.len + 1
      check e.keyBindingRegistry.addRuntimeMapping(
        EditorMode.Command,
        "Q",
        (keys & "z".repeat(20).mapIt($it)).join(" "),
        asKeys = true,
      ).len == 0

      e.press("Q")

      check not e.state.hasOverlay
      check e.keyRouter.typeahead.len == 0

  test "the Ctrl-C leaves the lines that wait for a register":
    for prompt in [":", "/"]:
      # The register expands, the prompt opens, `<C-r>` waits.
      let (e, _) = createLookingEditor("abc", 4)
      e.state.pendingInput.macroState.registers['a'] =
        @[prompt, "<C-r>"] & "z".repeat(20).mapIt($it)

      e.press("@", "a")

      check not e.state.hasOverlay
      check e.keyRouter.typeahead.len == 0

  test "nor do the lines that wait for a literal key take it as one":
    # Vim 9.2 leaves the line too, but for a look right at the wait, which types
    # the `^[` it records there and leaves the line open.
    for prompt in [":", "/"]:
      let (e, _) = createLookingEditor("abc", 4)
      e.press("q", "b")
      e.state.pendingInput.macroState.registers['a'] =
        @[prompt, "<C-v>"] & "z".repeat(20).mapIt($it)

      e.press("@", "a")

      check not e.state.hasOverlay
      check e.state.input.line.wait == pwNone
      check e.keyRouter.typeahead.len == 0
      check e.state.pendingInput.macroState.recording.get.keys == @[
        "@", "a", "<Escape>"
      ]

  test "messages a replay in Insert left up do not use the Ctrl-C up":
    let (e, _) = createLookingEditor("", 0)
    let look = e.blockingWait.breakcheck
    var listed = false
    e.blockingWait.breakcheck = proc(): Breakcheck {.closure, gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        discard look()
        if e.state.mode == EditorMode.Insert and e.state.ui.tempMessages.len > 0:
          listed = true
          bcInterrupt
        else:
          bcNone
    e.press("q", "b")
    e.state.pendingInput.macroState.registers['a'] =
      @["i", "<C-o>", ":"] & "registers".mapIt($it) & @["<Enter>"] &
      "x".repeat(20).mapIt($it)

    e.press("@", "a")

    check listed
    check e.state.mode == EditorMode.Normal
    check e.state.ui.tempMessages.len == 0
    check e.activeBuffer.getLine(0) == ""
    check e.state.pendingInput.macroState.recording.get.keys == @["@", "a", "<Escape>"]

  when not defined(moe.embedded):
    proc withStuckTerminal(e: Editor, body: proc(term: TerminalState)) =
      ## Run `body` in a terminal window whose child reads nothing.
      var fds: array[2, cint]
      require pipe(fds) == 0
      discard fcntl(fds[1], F_SETFL, O_NONBLOCK)
      defer:
        discard close(fds[0])
        discard close(fds[1])
      var filler = "z".repeat(4096)
      while write(fds[1], addr filler[0], filler.len) > 0:
        discard
      while write(fds[1], addr filler[0], 1) > 0:
        discard

      let term = TerminalState(
        pty: PtyHandle(masterFd: fds[1], childPid: Pid(999999), closed: false),
        grid: newTerminalGrid(80, 24),
        exitCode: none(int),
        waitingForCtrlN: false,
      )
      e.terminalStates[e.activeWindow.buffer.id] = term
      term.text.buffer = e.activeWindow.buffer
      e.activeWindow.modeState = ModeState(kind: mskTerminal, terminal: term)
      e.activeWindow.mode = EditorMode.Terminal
      check e.keyBindingRegistry.addRuntimeMapping(
        EditorMode.Terminal, "g", "l s Enter g", noremap = false
      ).len == 0
      body(term)

    test "a Ctrl-C drops the keys a replay sent a terminal that has not read them":
      let (e, looks) = createLookingEditor("", 50)
      e.withStuckTerminal(
        proc(term: TerminalState) =
          e.press("a", "g")

          check looks.looks == 50
          var left = ""
          for chunk in term.pty.writeQueue.items:
            left.add chunk.data
          # The typed `a` stays.
          check left == "a\x03"
      )

    test "a Ctrl-C between a replayed Ctrl-\\ and its Ctrl-N sends no Ctrl-\\":
      # Wherever in the round the Ctrl-C comes.
      for at in 20 .. 31:
        let (e, _) = createLookingEditor("", at)
        e.withStuckTerminal(
          proc(term: TerminalState) =
            check e.keyBindingRegistry.addRuntimeMapping(
              EditorMode.Terminal, "t", "l s C-\\ C-n i t", noremap = false
            ).len == 0
            e.press("t")

            check not term.waitingForCtrlN
            for chunk in term.pty.writeQueue.items:
              check '\x1c' notin chunk.data
        )

    test "a typed Ctrl-\\ reaches the terminal once, before what the next key runs":
      # `Q` is a mapping's, `x` the terminal's own.
      for (key, sent) in [("Q", "\x1cls"), ("x", "\x1cx")]:
        let (e, _) = createLookingEditor("", 0)
        e.withStuckTerminal(
          proc(term: TerminalState) =
            check e.keyBindingRegistry.addRuntimeMapping(
              EditorMode.Terminal, "Q", "l s", asKeys = true
            ).len == 0
            e.press("C-\\")
            check term.waitingForCtrlN
            e.press(key)

            check not term.waitingForCtrlN
            var left = ""
            for chunk in term.pty.writeQueue.items:
              left.add chunk.data
            check left == sent
        )

    test "a replay into a terminal that is gone says so":
      let (e, _) = createLookingEditor("", 0)
      e.withStuckTerminal(
        proc(term: TerminalState) =
          term.pty.writeFailed = true

          e.press("g")

          check e.state.statusMessage == "Terminal is no longer reachable"
          check e.keyRouter.typeahead.len == 0
      )

    test "a replay stops once a terminal takes no more of its keys":
      let (e, looks) = createLookingEditor("", 0)
      e.withStuckTerminal(
        proc(term: TerminalState) =
          check term.pty.queueWrite("z".repeat(maxPtyReplayedBytes - 10), wcReplayed).isOk

          e.press("g")

          check looks.looks < 50
          check "not reading" in e.state.statusMessage
          check e.keyRouter.typeahead.len == 0
          check term.pty.replayedBytes == maxPtyReplayedBytes
          # A typed key still gets through.
          e.press("a")
          check term.pty.essentialBytes == 1
      )

  test "a replay in Replace stops in Normal":
    let (e, _) = createLookingEditor("abcdefghij", 5)
    e.state.pendingInput.macroState.registers['a'] = @["R"] & "x".repeat(50).mapIt($it)

    e.press("@", "a")

    check e.state.mode == EditorMode.Normal
    check e.keyRouter.typeahead.len == 0

suite "Replays have no depth limit but Vim's 'maxmapdepth'":
  proc createEditorForDepth(content: string, interruptible = true): Editor =
    result = createTestEditorWithBuffer(content)
    result.state.registers = initRegisters()
    if interruptible:
      # A Ctrl-C could stop them, though none comes.
      result.blockingWait.breakcheck = proc(): Breakcheck {.
          closure, gcsafe, raises: []
      .} =
        bcNone
      result.blockingWait.finish = proc() {.closure, gcsafe, raises: [].} =
        discard

  proc press(e: Editor, keys: varargs[string]) =
    for key in keys:
      check e.handleKeyCombo(parseKeyCombo(key).get)

  test "work queued before a single mapping does not stop it":
    let e = createEditorForDepth("abc")
    e.state.pending =
      newSeqWith(UninterruptibleReplayDepth, PendingAsyncOp(kind: paoBackground))
    check e.keyBindingRegistry.addRuntimeMapping(EditorMode.Normal, "Q", "d d").len == 0

    e.press("Q")

    check e.activeBuffer.getLine(0) == ""
    check "Replay queues" notin e.state.statusMessage

  test "work queued before a repeat does not stop it":
    let e = createEditorForDepth("abc")
    e.press("i", "x", "Escape")
    e.state.pending =
      newSeqWith(UninterruptibleReplayDepth, PendingAsyncOp(kind: paoBackground))

    e.press(".")

    check e.activeBuffer.getLine(0) == "xxabc"
    check "Replay queues" notin e.state.statusMessage

  test "only commands queued by the replay count toward the cap":
    let e = createEditorForDepth("abc")
    e.state.pending = newSeqWith(5, PendingAsyncOp(kind: paoBackground))
    e.state.pendingInput.macroState.registers['a'] =
      @[":", "!", "d", "<Enter>", "@", "a"]

    e.press("@", "a")

    check e.state.pending.len == 5 + UninterruptibleReplayDepth
    check e.state.statusMessage == "Replay queues too many commands"
    check e.keyRouter.typeahead.len == 0

  test "a macro that runs itself goes on until a key fails":
    # Vim 9.2 with `@a = l@a` on a line of 300 characters: the cursor ends on
    # the last one.
    let e = createEditorForDepth("x".repeat(300))
    e.state.pendingInput.macroState.registers['a'] = @["l", "@", "a"]

    e.press("@", "a")

    check e.activeWindow.cursor.column == 299
    check e.state.pendingInput.macroState.playbackDepth == 0
    check e.keyRouter.typeahead.len == 0

  test "a recursive macro reaches every line":
    # Vim 9.2 with `@a = Ax<Esc>j@a` on 150 lines: all 150 end in x.
    var lines: seq[string]
    for i in 1 .. 150:
      lines.add $i
    let e = createEditorForDepth(lines.join("\n"))
    e.state.pendingInput.macroState.registers['a'] =
      @["A", "x", "<Escape>", "j", "@", "a"]

    e.press("@", "a")

    for i in 0 ..< 150:
      check e.activeBuffer.getLine(i) == $(i + 1) & "x"

  test "a mapping that runs a key each time it expands goes on":
    # Vim 9.2 with `nmap g lg` on a line of 300 characters: `0g` ends on the
    # last one, as `l` runs before each expansion.
    let e = createEditorForDepth("x".repeat(300))
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, "g", "l g", noremap = false
    ).len == 0

    e.press("g")

    check e.activeWindow.cursor.column == 299
    check "recursive" notin e.state.statusMessage
    check e.keyRouter.mapExpandDepth == 0

  test "mappings that expand with no key run end at 'maxmapdepth'":
    let e = createEditorForDepth("abc")
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, "Q", "W", noremap = false
    ).len == 0
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, "W", "Q", noremap = false
    ).len == 0

    e.press("Q")

    check e.state.statusMessage == "recursive mapping (max " & $MaxMapDepth & ")"
    check e.keyRouter.mapExpandDepth == 0
    check e.keyRouter.typeahead.len == 0

  test "typed keys mapped to <Nop> add up to 'maxmapdepth' until a key runs":
    # Vim 9.2 with `nnoremap Q <Nop>`: the 1000th Q in a row gives E223, 600
    # of them, an `l` and 600 more do not.
    let e = createEditorForDepth("abc")
    check e.keyBindingRegistry.addRuntimeMapping(EditorMode.Normal, "Q", "<Nop>").len ==
      0

    for _ in 1 ..< MaxMapDepth:
      e.press("Q")
    check "recursive" notin e.state.statusMessage
    e.press("l")
    check e.keyRouter.mapExpandDepth == 0

    for _ in 1 ..< MaxMapDepth:
      e.press("Q")
    check "recursive" notin e.state.statusMessage
    e.press("Q")
    check e.state.statusMessage == "recursive mapping (max " & $MaxMapDepth & ")"
    check e.keyRouter.mapExpandDepth == 0

  test "with no Ctrl-C to stop it, a macro stops 100 deep":
    let e = createEditorForDepth("x".repeat(300), interruptible = false)
    e.state.pendingInput.macroState.registers['a'] = @["l", "@", "a"]

    e.press("@", "a")

    check e.activeWindow.cursor.column == UninterruptibleReplayDepth
    check e.state.statusMessage ==
      "Replay recursion limit exceeded (max " & $UninterruptibleReplayDepth & ")"
    check e.keyRouter.typeahead.len == 0
    check e.state.pendingInput.macroState.playbackDepth == 0

  test "a host that reads input only for waits keeps the depth limit":
    let e = createEditorForDepth("x".repeat(300), interruptible = false)
    e.blockingWait.interrupted = proc(): bool {.closure, gcsafe, raises: [].} =
      false
    e.state.pendingInput.macroState.registers['a'] = @["l", "@", "a"]

    e.press("@", "a")

    check e.activeWindow.cursor.column == UninterruptibleReplayDepth
    check e.keyRouter.typeahead.len == 0

  test "with no Ctrl-C to stop it, a mapping stops at 'maxmapdepth'":
    let e = createEditorForDepth("x".repeat(MaxMapDepth + 200), interruptible = false)
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, "g", "l g", noremap = false
    ).len == 0

    e.press("g")

    check e.activeWindow.cursor.column == MaxMapDepth
    check e.keyRouter.typeahead.len == 0

  test "with no Ctrl-C to stop it, a typed key the limit stops is recorded":
    # Vim records typed keys as it reads them, whatever comes of them.
    let e = createEditorForDepth("abc", interruptible = false)
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, "g", "l", noremap = false
    ).len == 0
    e.press("q", "b")
    e.state.pendingInput.macroState.playbackDepth = MaxMapDepth

    e.press("g")

    check e.activeWindow.cursor.column == 0
    check e.state.pendingInput.macroState.recording.get.keys == @["g"]

  test "with no Ctrl-C to stop it, a repeat 100 deep types nothing":
    let e = createEditorForDepth("abc", interruptible = false)
    e.press("i", "x", "Escape")
    e.state.pendingInput.macroState.playbackDepth = UninterruptibleReplayDepth

    e.press(".")

    check e.activeBuffer.getLine(0) == "xabc"
    check e.state.mode == EditorMode.Normal
    check e.state.statusMessage ==
      "Replay recursion limit exceeded (max " & $UninterruptibleReplayDepth & ")"

  test "a count's repeats the limit stops still leave Insert":
    let e = createEditorForDepth("")
    e.state.pendingInput.macroState.registers['a'] =
      @["3", "i", "x", "<Escape>"] & @[":", "!", "d", "<Enter>"] &
      @[":", "!", "e", "<Enter>", "@", "a"]

    e.press("@", "a")

    check e.state.statusMessage == "Replay queues too many commands"
    check e.state.mode == EditorMode.Normal
    check e.keyRouter.typeahead.len == 0

  test "a macro that runs itself sends no more than 100 LSP requests":
    privateAccess(LspIntegration)
    privateAccess(LspService)
    let e = createEditorForDepth("")
    # `l` fails at the end of the line, which ends it if the limit does not.
    let line = "x".repeat(300)
    e.activeWindow.setTab(newTextBuffer(line, some(getTempDir() / "moe_replay.nim")))
    e.motionController.bindToWindow(e.activeWindow)
    e.lsp.enabled = true
    let worker = newLspWorker("nim").get
    worker.setStateForTest(lwsRunning)
    e.lsp.service.workers["nim"] = worker
    e.lsp.service.capabilities["nim"] =
      parseServerCapabilities(%*{"executeCommandProvider": {"commands": ["x"]}})
    e.state.pendingInput.macroState.registers['a'] =
      @[":"] & "lspexecommand".mapIt($it) & @["<Space>", "x", "<Enter>"] &
      @["l", "@", "a"]

    e.press("@", "a")

    check e.lsp.service.getPendingRequestCount == UninterruptibleReplayDepth
    check e.state.statusMessage == "Replay queues too many commands"
    check e.keyRouter.typeahead.len == 0

  test "a mapping that queues a command each time it expands ends as a macro does":
    let e = createEditorForDepth("abc")
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, "g", ": ! d Enter g", noremap = false
    ).len == 0

    e.press("g")

    check e.state.pending.len == UninterruptibleReplayDepth
    check e.state.statusMessage == "Replay queues too many commands"
    check e.keyRouter.typeahead.len == 0

  test "a macro that leaves keys behind each time it runs itself ends":
    # `x` never runs, so they would pile up until memory runs out.
    let e = createEditorForDepth("abc")
    e.state.pendingInput.macroState.registers['a'] = @["@", "a", "x"]

    e.press("@", "a")

    check e.state.statusMessage == "Replay leaves too many keys to run"
    check e.activeBuffer.getLine(0) == "abc"
    check e.keyRouter.typeahead.len == 0

  test "a long register is no such macro":
    let e = createEditorForDepth("")
    e.state.pendingInput.macroState.registers['a'] =
      @["@", "b"] & newSeqWith(MaxQueuedInputs, "x")
    # `h` fails, which drops the rest.
    e.state.pendingInput.macroState.registers['b'] = @["i", "y", "<Escape>", "h"]

    e.press("@", "a")

    check e.activeBuffer.getLine(0) == "y"
    check "Replay" notin e.state.statusMessage

  test "a macro that runs itself queues no more than 100 shell commands":
    let e = createEditorForDepth("abc")
    e.state.pendingInput.macroState.registers['a'] =
      @[":", "!", "d", "<Enter>", "@", "a"]

    e.press("@", "a")

    check e.state.pending.len == UninterruptibleReplayDepth
    check e.keyRouter.typeahead.len == 0

  test "a count of a macro that queues a command runs out":
    let e = createEditorForDepth("abc")
    e.state.pendingInput.macroState.registers['a'] = @[":", "!", "d", "<Enter>"]
    e.state.pendingInput.macroState.registers['b'] = @["1", "5", "0", "@", "a"]

    e.press("1", "5", "0", "@", "a")
    check e.state.pending.len == 150
    e.press("@", "b")

    check e.state.pending.len == 300
    check "Replay" notin e.state.statusMessage

  test "a typed key read again after many queued commands still runs":
    # It ends the code Ctrl-V reads, so the prompt puts it back to run next.
    let e = createEditorForDepth("abc")
    let registry = e.keyBindingRegistry
    let rhs = ": ! d Enter ".repeat(UninterruptibleReplayDepth) & "/ C-v 6 5"
    check registry.addRuntimeMapping(EditorMode.Normal, "Q", rhs, asKeys = true).len == 0
    check registry.addRuntimeMapping(EditorMode.Normal, "Q z", "x", asKeys = true).len ==
      0

    e.press("Q")
    check e.keyRouter.isHoldingKeys
    e.press("Escape")

    check e.state.pending.len == UninterruptibleReplayDepth
    check not e.state.isSearchOverlay
    check "Replay" notin e.state.statusMessage

  test "a macro that queues several commands per round ends":
    let e = createEditorForDepth("abc")
    e.state.pendingInput.macroState.registers['a'] =
      @[":", "!", "d", "<Enter>", ":", "!", "d", "<Enter>", "@", "a"]

    e.press("@", "a")

    check e.state.pending.len == 2 * UninterruptibleReplayDepth
    check e.state.statusMessage == "Replay queues too many commands"
    check e.keyRouter.typeahead.len == 0
