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

## Command registry core: types, primitive registry operations, common helpers.

import std/[tables, options, strutils, unicode]

import pkg/results

import
  ../[
    types, motion, key_bindings, config, logger, notification_popup, unicode_utils,
    fold_open, register_names, visual_selection, modes, message_log,
  ]
import ../buffer/[core, undo]
from ../command_handlers/visual_commands import
  VisopBlock, forVisop, keepsRegisters, selectionStart, takenBy

type
  ## Built-in command identifiers
  BuiltinCommandId* = enum
    bcNone = ""
    # Motion commands
    bcMotionLeft = "motion.left"
    bcMotionRight = "motion.right"
    bcMotionBackspace = "motion.backspace"
    bcMotionUp = "motion.up"
    bcMotionDown = "motion.down"
    bcMotionHome = "motion.home"
    bcMotionFirstNonBlank = "motion.firstnonblank"
    bcMotionEnd = "motion.end"
    bcMotionFirstLine = "motion.firstline"
    bcMotionLastLine = "motion.lastline"
    bcMotionWord = "motion.word"
    bcMotionWordBack = "motion.word.back"
    bcMotionWordEnd = "motion.word.end"
    bcMotionViewportHigh = "motion.viewport.high"
    bcMotionViewportMiddle = "motion.viewport.middle"
    bcMotionViewportLow = "motion.viewport.low"
    bcMotionMatchBracket = "motion.match.bracket" # % - jump to matching bracket
    bcMotionScreenColumn = "motion.screen.column" # | - to screen column
    # Scroll commands
    bcScrollCursorTop = "scroll.cursor.top"
    bcScrollCursorCenter = "scroll.cursor.center"
    bcScrollCursorBottom = "scroll.cursor.bottom"
    bcScrollCursorTopFirstNonBlank = "scroll.cursor.top.firstnonblank"
    bcScrollCursorCenterFirstNonBlank = "scroll.cursor.center.firstnonblank"
    bcScrollCursorBottomFirstNonBlank = "scroll.cursor.bottom.firstnonblank"
    bcScrollLineDown = "scroll.line.down"
    bcScrollLineUp = "scroll.line.up"
    bcScrollPageDown = "scroll.page.down"
    bcScrollPageUp = "scroll.page.up"
    bcScrollHalfPageDown = "scroll.halfpage.down"
    bcScrollHalfPageUp = "scroll.halfpage.up"
    # Mode switching commands
    bcModeNormal = "mode.normal"
    bcModeInsert = "mode.insert"
    bcModeCommand = "mode.command"
    # Edit operations
    bcEditUndo = "edit.undo"
    bcEditRedo = "edit.redo"
    bcEditCut = "edit.cut"
    bcEditCopy = "edit.copy"
    bcEditPaste = "edit.paste"
    bcEditIncrementNumber = "edit.increment"
    bcEditDecrementNumber = "edit.decrement"
    # Insert mode operations
    bcInsertChar = "insert.char"
    bcInsertBackspace = "insert.backspace"
    bcInsertDelete = "insert.delete"
    bcInsertNewline = "insert.newline"
    bcInsertLineBelow = "insert.line.below"
    bcInsertLineAbove = "insert.line.above"
    bcInsertAppend = "insert.append"
    bcInsertAppendEnd = "insert.append.end"
    bcInsertFirstNonBlank = "insert.first.non.blank"
    # Visual mode operations
    bcVisualDelete = "visual.delete"
    bcVisualDeleteLines = "visual.delete.lines"
    bcVisualDeleteToEnd = "visual.delete.to.end"
    bcVisualYank = "visual.yank"
    bcVisualYankLines = "visual.yank.lines"
    bcVisualIndent = "visual.indent"
    bcVisualDedent = "visual.dedent"
    bcVisualLowercase = "visual.lowercase"
    bcVisualUppercase = "visual.uppercase"
    bcVisualToggleCase = "visual.togglecase"
    bcVisualJoinLines = "visual.joinlines"
    bcVisualToInsertMode = "visual.to.insert"
    bcVisualBlockAppend = "visual.block.append"
    bcVisualChange = "visual.change"
    bcVisualChangeLines = "visual.change.lines"
    bcVisualChangeToEnd = "visual.change.to.end"
    bcVisualFilter = "visual.filter"
    bcVisualSwapSelection = "visual.swap.selection"
    bcVisualPaste = "visual.paste"
    bcVisualReselect = "visual.reselect"
    bcVisualIncrementNumber = "visual.increment"
    bcVisualDecrementNumber = "visual.decrement"
    bcVisualIncrementProgressive = "visual.increment.progressive"
    bcVisualDecrementProgressive = "visual.decrement.progressive"
    # Fold operations
    bcFoldOpen = "fold.open" # zo - open fold at cursor
    bcFoldClose = "fold.close" # zc - close fold at cursor
    bcFoldToggle = "fold.toggle" # za - toggle fold at cursor
    bcFoldOpenRecursive = "fold.open.recursive" # zO - open folds recursively
    bcFoldCloseRecursive = "fold.close.recursive" # zC - close folds recursively
    bcFoldToggleRecursive = "fold.toggle.recursive" # zA - toggle recursively
    bcFoldOpenAll = "fold.open.all" # zR - open all folds
    bcFoldCloseAll = "fold.close.all" # zM - close all folds
    bcFoldNone = "fold.none" # zn - reset foldenable
    bcFoldNormal = "fold.normal" # zN - set foldenable
    bcFoldInvert = "fold.invert" # zi - invert foldenable
    bcFoldReduce = "fold.reduce" # zr - add [count] to foldlevel
    bcFoldMore = "fold.more" # zm - subtract [count] from foldlevel
    bcFoldCreate = "fold.create" # zf - create fold from selection
    bcFoldDelete = "fold.delete" # zd - delete fold at cursor
    bcFoldDeleteAll = "fold.delete.all" # zD - delete all folds

  ## Command ID can be builtin or custom
  CommandIdKind* = enum
    ckBuiltin
    ckCustom

  CommandId* = object
    case kind*: CommandIdKind
    of ckBuiltin:
      builtin*: BuiltinCommandId
    of ckCustom:
      custom*: string

  ## Context needed to execute commands.
  ## Config sections are pulled live from `state.config` via getters below, so
  ## a reload by `applyConfigSettings` is picked up on the next command.
  CommandContext* = ref object
    buffer*: core.TextBuffer
    state*: EditorState
    viewport*: ViewPort
    motionController*: MotionController
    keyBindingRegistry*: key_bindings.KeyBindingRegistry
    register*: Option[char]
      ## Register named by `"x` for this command, or for the operator it ends
    count*: int ## The count typed before the command, 0 when none (Vim's count0)
    typedKeys*: string ## The keys that gave the command, as shown

  ## Function signature for command handlers
  CommandHandler* =
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] {.closure.}

  MotionTarget* = object ## Where a motion takes a waiting operator
    start*: BufferPosition
      ## Where the operated text starts: the operator's own
      ## place for a motion, the object's start for a text object or gn
    finish*: BufferPosition
    motionType*: MotionType
    empty*: bool ## An object with nothing inside (`dit` on `<a></a>`)
    area*: bool
      ## A text object's or gn's span, taken as Visual mode takes it: an end
      ## at the end of a line takes its line break, even on an empty line
    useRegOne*: bool
      ## A delete up to it goes to register 1 even within a line, as after
      ## Vim's `%`, `}`, `` ` ``, `n` and `*`

  TargetFinder* = proc(
    ctx: CommandContext, op: PendingOperator, count: int, countGiven: bool
  ): Result[Option[MotionTarget], string] {.closure.}
    ## Where a command takes a waiting operator: none when it acts over nothing
    ## (Vim beeps), err with a message

  RegisterWrite* = enum
    ## Whether a command writes the register it names, and in Visual over what:
    ## a read-only register refuses it before it acts. A command `.` runs again
    ## (`x`, a Visual `d`) or that goes on into Insert (`c`) refuses it itself.
    rwNone
    rwSelection ## The selection as it is (`y`, the clipboard's cut)
    rwKeepBlock ## Its whole lines, a block as it is (`Y`)

  ## Command information stored in registry
  RegisteredCommand* = object
    id*: CommandId
    name*: string
    description*: string
    handler*: CommandHandler
    minArgs*: int
    maxArgs*: int
    writes*: RegisterWrite

  ## Central command registry
  CommandRegistry* = ref object
    commands*: Table[string, RegisteredCommand]
    builtinCommands*: array[BuiltinCommandId, RegisteredCommand]
      ## Fast access for builtins
    targets*: Table[string, TargetFinder]
      ## Commands a waiting operator acts over (`dn`, `dgn`), by command id

proc newCommandContext*(
    buffer: core.TextBuffer,
    state: EditorState,
    viewport: ViewPort,
    motionController: MotionController,
    keyBindingRegistry: key_bindings.KeyBindingRegistry,
    register = none(char),
): CommandContext =
  ## Context for a command `"x` named `register` for. A command that ends an
  ## operator takes the operator's register instead (`"adw`), where the
  ## operator acts.
  CommandContext(
    buffer: buffer,
    state: state,
    viewport: viewport,
    motionController: motionController,
    keyBindingRegistry: keyBindingRegistry,
    register: register,
  )

proc recordChange*(ctx: CommandContext, change: LastEditCommand) =
  ## Remember `change` for `.`, with the register it used (`"add` then `.`
  ## deletes into a again).
  var change = change
  change.register = ctx.register
  ctx.state.editState.lastEditCommand = some(change)

proc count1*(ctx: CommandContext): int {.inline.} =
  ## The count typed before the command, 1 when none (Vim's count1)
  max(1, ctx.count)

proc cursor*(ctx: CommandContext): var BufferPosition {.inline.} =
  ## Cursor position forwarded to EditorState (which delegates to activeWindow)
  ctx.state.cursor

proc `cursor=`*(ctx: CommandContext, pos: BufferPosition) {.inline.} =
  ctx.state.cursor = pos

proc moveByMotion*(ctx: CommandContext, cmd: MotionCommand) =
  ## Move the cursor by `cmd` as a Normal or Visual mode command, which beeps
  ## when the motion fails, as Vim's clearopbeep.
  let landing = ctx.motionController.moveCursorByMotion(
    ctx.state, cmd, openFolds = ctx.state.opensFolds
  )
  if landing.failed:
    ctx.state.beep()

proc clipboardConfig*(ctx: CommandContext): ClipboardConfig =
  ctx.state.config.clipboard

proc smoothScrollConfig*(ctx: CommandContext): SmoothScrollConfig =
  ctx.state.config.smoothScroll

proc notificationConfig*(ctx: CommandContext): NotificationConfig =
  ctx.state.config.notification

proc notify*(ctx: CommandContext, msg: string, level: NotificationLevel = nlInfo) =
  ## Send a notification via popup or status line based on config. Always logged.
  if ctx.notificationConfig.popupNotifications:
    ctx.state.notificationPopup.addNotification(msg, level)
    addMessageLog(msg)
  else:
    ctx.state.statusMessage = msg

# Helper functions for CommandId
proc `$`*(id: CommandId): string =
  case id.kind
  of ckBuiltin:
    return $id.builtin
  of ckCustom:
    return id.custom

proc `==`*(a, b: CommandId): bool =
  if a.kind != b.kind:
    return false
  case a.kind
  of ckBuiltin:
    return a.builtin == b.builtin
  of ckCustom:
    return a.custom == b.custom

proc builtin*(id: BuiltinCommandId): CommandId =
  ## Create a CommandId from a builtin command
  CommandId(kind: ckBuiltin, builtin: id)

proc custom*(id: string): CommandId =
  ## Create a CommandId from a custom command string
  CommandId(kind: ckCustom, custom: id)

proc newCommandRegistry*(): CommandRegistry =
  ## Create a new command registry
  result = CommandRegistry(commands: initTable[string, RegisteredCommand]())
  # Initialize builtin commands array with empty entries
  for i in BuiltinCommandId:
    result.builtinCommands[i] = RegisteredCommand(
      id: builtin(i), name: "", description: "", handler: nil, minArgs: 0, maxArgs: 0
    )

proc register*(
    registry: CommandRegistry,
    id: CommandId,
    name: string,
    description: string,
    handler: CommandHandler,
    minArgs = 0,
    maxArgs = 100,
    writes = rwNone,
) =
  ## Register a new command
  let cmd = RegisteredCommand(
    id: id,
    name: name,
    description: description,
    handler: handler,
    minArgs: minArgs,
    maxArgs: maxArgs,
    writes: writes,
  )

  # Store in appropriate location
  let idStr = $id
  registry.commands[idStr] = cmd

  # Also store in builtin array for fast access
  if id.kind == ckBuiltin and id.builtin != bcNone:
    registry.builtinCommands[id.builtin] = cmd

proc searchMatchTarget*(op: PendingOperator, match: BufferPosition): MotionTarget =
  ## A search as a motion (`d/foo`, `dn`): the operator takes up to the match,
  ## not including it, as Vim's normal_search.
  MotionTarget(
    start: op.startPos, finish: match, motionType: mtExclusive, useRegOne: true
  )

proc registerTarget*(registry: CommandRegistry, id: string, finder: TargetFinder) =
  ## Let a waiting operator act over the command `id` (`dn`), up to `finder`'s
  ## place.
  registry.targets[id] = finder

proc refusesRegister*(ctx: CommandContext, operand: VisualSelection): bool =
  ## Whether the register this command names is one a yank or a delete cannot
  ## write: Vim beeps and does nothing but leave Visual, the cursor where the
  ## operator over `operand` would have started. A change still goes into
  ## Insert there, as Vim's op_change after op_delete refused.
  result = ctx.register.isSome and not ctx.register.get.isWritableRegisterName
  if not result:
    return
  ctx.state.beep()
  if ctx.state.mode.isVisualAllMode:
    let top = ctx.buffer.selectionStart(operand, ctx.state.tabStop)
    # Leaving Visual saves the area `'<` and `'>` name, so the cursor moves after.
    ctx.state.leaveVisual()
    ctx.state.placeAfterCommand(ctx.buffer, top)
  # Vim's operators drop curswant, refused or not.
  ctx.state.preferredColumn = -1

proc refusesRegister*(
    ctx: CommandContext, operand: VisualSelection, area: BlockArea, change = false
): bool =
  ## `refusesRegister` for a Visual delete or change over `operand`, the cells
  ## of `area` when blockwise: one that leaves the registers as they were never
  ## gets to the register, as in Vim's op_delete.
  ctx.register.isSome and not ctx.register.get.isWritableRegisterName and
    not ctx.buffer.takenBy(operand, area, ctx.state.tabStop).keepsRegisters(change) and
    ctx.refusesRegister(operand)

proc refusesRegister*(ctx: CommandContext, writes = rwSelection): bool =
  ## `refusesRegister` over what `writes` says of the selection in Visual.
  let operand =
    if not ctx.state.mode.isVisualAllMode:
      VisualSelection()
    else:
      case writes
      of rwNone, rwSelection:
        ctx.state.operandSelection
      of rwKeepBlock:
        ctx.state.operandSelection.forVisop(vbKeep)
  ctx.refusesRegister(operand)

proc findCommand*(registry: CommandRegistry, id: CommandId): Option[RegisteredCommand] =
  ## Find a command by CommandId
  # Fast path for builtin commands
  if id.kind == ckBuiltin and id.builtin != bcNone:
    let cmd = registry.builtinCommands[id.builtin]
    if not cmd.handler.isNil:
      return some(cmd)

  # General path
  let idStr = $id
  if idStr in registry.commands:
    return some(registry.commands[idStr])

  return none(RegisteredCommand)

proc findCommand*(registry: CommandRegistry, idStr: string): Option[RegisteredCommand] =
  ## Find a command by string ID
  if idStr in registry.commands:
    return some(registry.commands[idStr])

  return none(RegisteredCommand)

proc execute*(
    registry: CommandRegistry,
    ctx: CommandContext,
    commandId: CommandId,
    args: seq[string] = @[],
): Result[(), string] =
  ## Execute a command by CommandId
  let cmd = registry.findCommand(commandId)
  if cmd.isNone:
    return Result[(), string].err "Command not found"

  let command = cmd.get
  if args.len < command.minArgs:
    return Result[(), string].err "Too few arguments: expected at least " &
      $command.minArgs & ", got " & $args.len
  if args.len > command.maxArgs:
    return Result[(), string].err "Too many arguments: expected at most " &
      $command.maxArgs & ", got " & $args.len

  if command.writes != rwNone and ctx.refusesRegister(command.writes):
    return ok(())
  return
    try:
      command.handler(ctx, args)
    except TransactionRollbackError as exc:
      # Surface a failed rollback (untrustworthy buffer) as a status message
      # instead of letting it escape to the crash handler.
      Result[(), string].err(exc.msg & " (buffer state may be inconsistent)")

proc execute*(
    registry: CommandRegistry,
    ctx: CommandContext,
    commandIdStr: string,
    args: seq[string] = @[],
): Result[(), string] =
  ## Execute a command by string ID (for backward compatibility)
  let cmd = registry.findCommand(commandIdStr)
  if cmd.isNone:
    return Result[(), string].err "Command not found"

  let command = cmd.get
  if args.len < command.minArgs:
    return Result[(), string].err "Too few arguments: expected at least " &
      $command.minArgs & ", got " & $args.len
  if args.len > command.maxArgs:
    return Result[(), string].err "Too many arguments: expected at most " &
      $command.maxArgs & ", got " & $args.len

  if command.writes != rwNone and ctx.refusesRegister(command.writes):
    return ok(())
  return
    try:
      command.handler(ctx, args)
    except TransactionRollbackError as exc:
      # Surface a failed rollback (untrustworthy buffer) as a status message
      # instead of letting it escape to the crash handler.
      Result[(), string].err(exc.msg & " (buffer state may be inconsistent)")

proc findAllCharPositions*(
    buffer: TextBuffer, line: int, targetChar: string
): seq[int] =
  ## Find all column positions of targetChar on the given line.
  ## Used for f/F/t/T match highlighting.
  if line >= 0 and line < buffer.len:
    let lineContent = buffer.getLine(line)
    var charIdx = 0
    for (rune, _) in lineContent.chars:
      if $rune == targetChar:
        result.add(charIdx)
      charIdx.inc

# Helper function to parse count from arguments safely
proc parseCount*(
    args: seq[string], default: int = 1, minVal: int = 1, maxVal: int = MaxNumericPrefix
): int =
  ## Parse count from arguments with validation
  ## - Returns default if no args or parsing fails
  ## - Clamps value to [minVal, maxVal] range, the largest count typing allows
  ##   by default
  ## - Ensures positive counts for motions
  logDebug("parse", "parseCount called with args.len=" & $args.len & ", args=" & $args)
  if args.len > 0 and args[0].len > 0:
    try:
      let val = parseInt(args[0])
      # Clamp to valid range
      let parsedCount =
        if val < minVal:
          minVal
        elif val > maxVal:
          maxVal
        else:
          val
      logDebug("parse", "parseCount returning: " & $parsedCount)
      return parsedCount
    except ValueError:
      logDebug("parse", "parseCount returning default (parse error): " & $default)
      return default
  else:
    logDebug("parse", "parseCount returning default (no args): " & $default)
    return default

proc givenCount*(ctx: CommandContext, args: seq[string], default = 1): int =
  ## A mapping's own count (`args[0]`), else the count typed before the
  ## command, else `default`
  if args.len > 0:
    parseCount(args, default)
  elif ctx.count > 0:
    ctx.count
  else:
    default

proc countGiven*(ctx: CommandContext, args: seq[string]): bool =
  args.len > 0 or ctx.count > 0

proc amountTimesCount*(ctx: CommandContext, args: seq[string]): int =
  ## A mapping's own amount (`args[0]`, 1 if none) times the count typed
  ## before the command
  countTimes(parseCount(args), ctx.count1)

# Helper function to parse boolean argument
proc parseBoolArg*(
    args: seq[string], index: int = 0, default: bool = false
): bool {.used.} =
  ## Parse boolean argument (true/false, yes/no, 1/0)
  if args.len > index:
    let arg = args[index].toLowerAscii()
    case arg
    of "true", "yes", "1", "on":
      return true
    of "false", "no", "0", "off":
      return false
    else:
      return default
  else:
    return default

## Jump list management functions
proc recordJump*(state: EditorState, pos: BufferPosition) =
  ## Record `pos` as a jump point. Callers that have already moved the cursor
  ## (incremental search) pass the position the jump started from.
  var here = state.jumpHere
  here.line = pos.line
  here.column = pos.column
  state.jumpList.addJump(here)

proc recordJump*(state: EditorState) =
  ## Record current cursor position as a jump point
  ## This should be called before jumping to a different location
  state.recordJump(state.cursor)
