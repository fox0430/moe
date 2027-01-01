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

## Visual mode handler
##
## This module handles visual selection and provides the core selection
## functionality for Visual mode

import std/[options, strutils]

import pkg/results

import
  ../[
    buffer, modes, motion, types, key_bindings, command_registry, key_router,
    pending_input,
  ]
import ../types/editor_types
import handler_types, command_passthrough
export handler_types

type
  VisualModeResultKind* = enum
    vmrHandled
    vmrUnhandled
    vmrWaitingForInput ## Waiting for additional input (e.g., replace char)
    vmrPassthrough
      ## A command the editor runs, shared with Normal mode through
      ## command_passthrough
    vmrExecCommand
      ## Command mode command alias bridge — run `:<alias>` via the
      ## command-line parser
    vmrError

  VisualModeResult* = object ## Result of visual mode command execution
    case kind*: VisualModeResultKind
    of vmrHandled:
      modeTransition*: Option[EditorMode]
    of vmrUnhandled:
      discard
    of vmrWaitingForInput:
      discard
    of vmrPassthrough:
      passthroughKind*: PassthroughKind
      passthroughCount*: int ## The count typed, 0 for none
    of vmrExecCommand:
      execLine*: ExecLine
        ## Visual mode has no count prefix, so the dispatcher always
        ## forwards count = 1 to the command-line parser.
    of vmrError:
      errorMessage*: string

proc newVisualModeHandler*(
    keyBindingRegistry: KeyBindingRegistry,
    commandRegistry: CommandRegistry,
    motionController: MotionController,
): VisualModeHandler =
  ## Create a new Visual mode handler. NotificationConfig is pulled live from
  ## `state.config` via CommandContext getter.
  VisualModeHandler(
    keyBindingRegistry: keyBindingRegistry,
    commandRegistry: commandRegistry,
    motionController: motionController,
  )

proc getSelectionRange*(
    selection: VisualSelection
): tuple[start, endPos: BufferPosition] {.inline.} =
  ## Get the normalized selection range (start is always before end)
  ## Returns (start, end) where start <= end

  if not selection.active:
    return (selection.start, selection.start)

  # Normalize so start is always before end
  if selection.start.line < selection.current.line:
    return (selection.start, selection.current)
  elif selection.start.line > selection.current.line:
    return (selection.current, selection.start)
  else:
    # Same line - compare columns
    if selection.start.column <= selection.current.column:
      return (selection.start, selection.current)
    else:
      return (selection.current, selection.start)

proc isPositionInSelection*(selection: VisualSelection, pos: BufferPosition): bool =
  ## Check if a position is within a character or line selection. A block
  ## covers screen cells, which only the line's text gives (`shownOn`), so
  ## none of its positions are decided here.
  if not selection.active:
    return false

  let (selStart, selEnd) = selection.getSelectionRange()

  # Check if position is within range
  if pos.line < selStart.line or pos.line > selEnd.line:
    return false

  case selection.kind
  of vskBlock:
    return false
  of vskLine:
    # Line selection: entire lines are selected
    return true # Already checked line range above
  of vskChar:
    # Character-wise selection
    if pos.line == selStart.line and pos.line == selEnd.line:
      # Selection is on a single line
      return pos.column >= selStart.column and pos.column <= selEnd.column
    elif pos.line == selStart.line:
      # Position is on start line
      return pos.column >= selStart.column
    elif pos.line == selEnd.line:
      # Position is on end line
      return pos.column <= selEnd.column
    else:
      # Position is on a middle line
      return true

proc executeCommand*(
    handler: VisualModeHandler,
    buffer: TextBuffer,
    state: EditorState,
    viewport: ViewPort,
    commandId: string,
    args: seq[string] = @[],
): VisualModeResult =
  ## Execute a command using the CommandRegistry
  let ctx = CommandContext(
    buffer: buffer,
    state: state,
    viewport: viewport,
    motionController: handler.motionController,
    keyBindingRegistry: handler.keyBindingRegistry,
  )

  let originalMode = state.mode
  let r = handler.commandRegistry.execute(ctx, commandId, args)
  if r.isOk:
    # Check if mode changed from a visual mode to something else
    let modeTransition =
      if not isVisualAllMode(state.mode) or state.mode != originalMode:
        some(state.mode)
      else:
        none(EditorMode)
    return VisualModeResult(kind: vmrHandled, modeTransition: modeTransition)
  else:
    return VisualModeResult(kind: vmrError, errorMessage: r.error)

proc escapeVisual*(state: EditorState, registry: KeyBindingRegistry, ctrlC: bool) =
  ## Escape or Ctrl-C in Visual mode, typed or replayed, as Vim's nv_esc: back
  ## to the mode Visual was entered from, which may be a viewer. After Ctrl-o,
  ## Ctrl-C also ends the wait to resume Insert; Escape keeps it.
  if registry != nil:
    discard state.pendingInput.cancelAll(registry)
  if ctrlC:
    state.insertResume = InsertResume()
  state.leaveVisual()

when not defined(moe.embedded):
  proc goesToTerminalJob*(state: EditorState, cmd: Command): bool =
    ## Whether `cmd` goes back to the job from Terminal-Normal: the ways into
    ## Insert of Vim's nv_edit, with `i` and `a` text objects after an operator
    ## and in Visual. The other edits are refused like any on a read-only buffer.
    if not state.activeWindow.hasTerminalJob:
      return false
    case cmd.kind
    of ctModeSwitch:
      cmd.targetMode == EditorMode.Insert
    of ctAction, ctOperator, ctTextObject, ctCustom:
      cmd.commandId in [
        "insert.append", "insert.append.end", "insert.first.non.blank",
        "visual.to.insert", "visual.block.append",
      ] or (
        cmd.commandId in ["textobject.inner", "textobject.around"] and
        state.pendingInput.pendingOperator.isNone and not state.mode.isVisualAllMode
      )
    else:
      false

proc handleVisualModeKey*(
    handler: VisualModeHandler,
    buffer: TextBuffer,
    state: EditorState,
    viewport: ViewPort,
    keyCombo: KeyCombo,
): VisualModeResult =
  ## Main entry point for handling Visual mode key presses
  ## Works for Visual, VisualBlock, and VisualLine modes
  ## Macro recording is captured centrally in `handler.handleKeyCombo`.

  let originalMode = state.mode

  # Handle pending text object - waiting for text object kind (w, ", (, etc.)
  # This handles viw, va", vi( etc. in Visual mode
  if state.pendingInput.pendingTextObject.isSome:
    if not keyCombo.isSpecial and keyCombo.modifiers == {}:
      # Map key to text object kind command (shared with the Normal handler)
      let textObjectCommandId = textObjectCommandIdFor(keyCombo.char)

      if textObjectCommandId.len > 0:
        let ctx = CommandContext(
          buffer: buffer,
          state: state,
          viewport: viewport,
          motionController: handler.motionController,
          keyBindingRegistry: handler.keyBindingRegistry,
        )

        let cmdResult = handler.commandRegistry.execute(ctx, textObjectCommandId, @[])

        if cmdResult.isOk:
          return VisualModeResult(kind: vmrHandled, modeTransition: none(EditorMode))
        else:
          return VisualModeResult(kind: vmrError, errorMessage: cmdResult.error)
      else:
        # Not a text object key - cancel pending state with feedback.
        state.pendingInput.cancelOperatorPending()
        state.statusMessage = "Not a text object: " & keyCombo.char
        return VisualModeResult(kind: vmrHandled, modeTransition: none(EditorMode))
    else:
      # Special key or key with modifiers: not a text object either, and used
      # up by the `i`/`a` it ends, as in Vim (`vi<Left>` does not move).
      state.pendingInput.cancelOperatorPending()
      return VisualModeResult(kind: vmrHandled, modeTransition: none(EditorMode))

  # Resolve the key through the shared built-in decode entry (`resolveBuiltin`)
  # — the same path the Normal dispatcher uses. For VisualBlock/VisualLine, fall
  # back to the shared Visual bindings, but only when the sub-mode genuinely had
  # nothing to say (`rrUnhandled`). Falling back on `rrWaiting` would drive
  # `processKey` a second time and complete a one-key-short sequence early
  # (e.g. a single `g` in VisualBlock firing `gg`).
  let endsPendingKeys = handler.keyBindingRegistry.hasPendingKeys
  var route = handler.keyBindingRegistry.resolveBuiltin(state.mode, keyCombo)
  if route.kind == rrUnhandled and endsPendingKeys:
    # A key that ends an operand wait or a sequence is used up there even when
    # invalid (`q<Down>`, `gx`), as in Normal mode, so it runs nothing else.
    return VisualModeResult(kind: vmrHandled, modeTransition: none(EditorMode))
  if route.kind == rrUnhandled and state.mode != EditorMode.Visual:
    route = handler.keyBindingRegistry.resolveBuiltin(EditorMode.Visual, keyCombo)

  when not defined(moe.embedded):
    # Charwise and linewise Visual have no `A` of their own.
    if (route.kind == rrCommand and state.goesToTerminalJob(route.command)) or (
      route.kind == rrUnhandled and keyCombo.isPlainChar("A") and
      state.activeWindow.hasTerminalJob
    ):
      handler.keyBindingRegistry.clearSequence()
      discard state.returnToTerminalJob()
      return VisualModeResult(kind: vmrHandled, modeTransition: none(EditorMode))

  case route.kind
  of rrWaiting:
    # Accumulating a multi-key sequence (gg/ge/zf) or waiting for an operand
    # (e.g. after pressing `r`).
    return VisualModeResult(kind: vmrWaitingForInput)
  of rrCommand:
    discard # Fall through to dispatch below.
  of rrCancelled:
    # Escape cleared a pending sequence; stay in visual mode.
    return VisualModeResult(kind: vmrUnhandled)
  else:
    # rrUnhandled: no user mapping found. The key ends the command being
    # built, so a count or register typed before it goes.
    handler.keyBindingRegistry.clearSequence()
    # ESC/C-c with no user mapping returns to previousMode.
    if keyCombo.isEscOrCtrlC:
      escapeVisual(state, handler.keyBindingRegistry, keyCombo.isCtrlC)
      return VisualModeResult(kind: vmrHandled, modeTransition: some(state.mode))
    return VisualModeResult(kind: vmrUnhandled)

  let cmd = route.command
  # Not all of them go through the command registry, which clears it too.
  state.clearFindCharHighlight(cmd)

  # Special-case action dispatch — mirrors the `of ctAction` arm in
  # `normal_handler.handleNormalModeKey` so all three mode handlers funnel
  # the exec.cmdline.* bridge through one place.
  if cmd.kind == ctAction:
    # Command mode command alias bridge: `exec.cmdline.<alias>` runs
    # `:<alias>` via the full command-line parser so safety checks
    # (modified-buffer guard etc.) fire. Visual mode has no in-progress
    # buffer transaction to commit, so just forward the alias to the
    # dispatcher.
    if cmd.isExecCmdline:
      return VisualModeResult(kind: vmrExecCommand, execLine: cmd.execLine)

  # Commands the registry does not run (window.*, file.*, quickrun, lsp.*)
  # go to the editor as in Normal mode.
  if cmd.kind in {ctAction, ctTextObject, ctOperator, ctCustom}:
    let passthrough = lookupPassthrough(cmd.commandId)
    if passthrough.isSome:
      if cmd.hasCount and passthrough.get.countError.len > 0:
        return
          VisualModeResult(kind: vmrError, errorMessage: passthrough.get.countError)
      if passthrough.get notin KeepsVisual + EndsVisualOnFocusChange:
        state.leaveVisual()
      return VisualModeResult(
        kind: vmrPassthrough,
        passthroughKind: passthrough.get,
        passthroughCount: if cmd.hasCount: cmd.count else: 0,
      )

  # An operator waiting since before Visual would take the next motion.
  if cmd.kind == ctModeSwitch and cmd.targetMode.isVisualAllMode:
    state.pendingInput.cancelOperatorPending()

  # As Vim's nv_visual, the key of the current kind ends Visual. Unlike Escape,
  # it keeps the column vertical moves want. A `mode_switch` mapping names the
  # mode to be in, so it does not toggle.
  if cmd.kind == ctModeSwitch and cmd.targetMode == originalMode and
      cmd.name.startsWith("switch-to-visual"):
    let wanted = state.wanted
    state.pendingInput.cancelAll(handler.keyBindingRegistry)
    state.leaveVisual()
    state.wanted = wanted
    return VisualModeResult(kind: vmrHandled, modeTransition: some(state.mode))

  let ctx = newCommandContext(
    buffer, state, viewport, handler.motionController, handler.keyBindingRegistry,
    cmd.register,
  )

  # Execute command through registry
  let cmdResult = handler.commandRegistry.executeCommand(ctx, cmd)

  if cmdResult.isErr:
    return VisualModeResult(kind: vmrError, errorMessage: cmdResult.error)

  # Check for mode transition (exiting any visual mode)
  let modeTransition =
    if not isVisualAllMode(state.mode) or state.mode != originalMode:
      some(state.mode)
    else:
      none(EditorMode)

  return VisualModeResult(kind: vmrHandled, modeTransition: modeTransition)
