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

## Visual mode command handlers and registration.

import std/options

import pkg/results

import
  ../[types, modes, visual_block, visual_selection, register_names, read_only_registers]
import ../buffer/core
import ../command_handlers/visual_commands

import core, insert_entry

## Visual mode command handlers (wrappers for visual_commands functions)

template keepingLineEndForGv(ctx: CommandContext, sel: VisualSelection, body) =
  ## Run `body` with the area `gv` selects saved to the line ends when `sel`
  ## goes to them, as after `D` or `C` in Visual Block in Vim.
  if sel.kind == vskBlock and sel.extendsToLineEnd:
    let
      win = ctx.state.activeWindow
      replaced = win.saveLastVisualAhead()
    if ctx.buffer.lastVisual.isSome:
      ctx.buffer.lastVisual.get.wanted = WantedColumn(cell: LineEnd)
    try:
      body
    finally:
      win.settleLastVisual(replaced)
  else:
    body

proc operateOn(
    ctx: CommandContext,
    op: VisualOperator,
    sel: VisualSelection,
    area: BlockArea,
    count = 1,
): Result[(), string] =
  if not sel.active:
    return ok(())
  let shape = ctx.buffer.visualShape(sel, area, ctx.state.tabStop)
  # As `c`, an operator that fails says so in the status line only. One whose
  # register refused it is what `.` repeats, as in Vim.
  if (op == voDelete and ctx.refusesRegister(sel, area)) or
      runVisualOperator(ctx.buffer, ctx.state, op, sel, area, count, ctx.register).isOk:
    ctx.recordChange(
      LastEditCommand(
        kind: lecVisualOperator,
        visualOperator: op,
        visualShape: shape,
        visualCount: count,
      )
    )
  Result[(), string].ok ()

proc handleVisualOperator*(
    ctx: CommandContext, op: VisualOperator, count = 1
): Result[(), string] =
  ## Act with `op` over the selection. `.` acts again over an area of the
  ## same size at the cursor, with the same count; an operator that fails
  ## leaves what `.` repeats as it was.
  let (sel, area) = ctx.buffer.operandArea(ctx.state)
  ctx.operateOn(op, sel, area, count)

proc handleVisualOperator*(
    ctx: CommandContext, op: VisualOperator, inBlock: VisopBlock
): Result[(), string] =
  ## Act with `op` over the selection's whole lines, and a block as `inBlock`
  ## says.
  let (sel, area) = ctx.buffer.operandArea(ctx.state, inBlock)
  ctx.keepingLineEndForGv(sel):
    result = ctx.operateOn(op, sel, area)

proc handleVisualYank*(ctx: CommandContext, lines = false): Result[(), string] =
  ## Yank (copy) visual selection
  visualYank(ctx.buffer, ctx.state, ctx.register, lines)
  ctx.cursor = ctx.state.cursor
  Result[(), string].ok ()

proc startVisualInsert(
    ctx: CommandContext, kind: InsertEntryKind, sel: VisualSelection, area: BlockArea
) =
  # `.` inserts over a block as big at the cursor, as Vim's redo_VIsual, and
  # at the cursor only after a Visual that was not blockwise.
  if ctx.state.mode != EditorMode.Insert:
    return
  if sel.active and sel.kind == vskBlock:
    var entry = InsertEntry(kind: kind)
    entry.shape = ctx.buffer.visualShape(sel, area, ctx.state.tabStop)
    ctx.enterInsert(entry, 1)
  else:
    ctx.enterInsert(InsertEntry(kind: ieInsert), 1)

proc handleVisualToInsertMode*(ctx: CommandContext): Result[(), string] =
  ## Switch from visual mode to insert mode
  let (sel, area) = ctx.buffer.operandArea(ctx.state)
  visualToInsertMode(ctx.buffer, ctx.state, sel, area)
  ctx.cursor = ctx.state.cursor
  ctx.startVisualInsert(ieVisualInsert, sel, area)
  Result[(), string].ok ()

proc handleVisualBlockAppend*(ctx: CommandContext): Result[(), string] =
  ## Append after visual block selection (A command)
  let (sel, area) = ctx.buffer.operandArea(ctx.state)
  visualBlockAppend(ctx.buffer, ctx.state, sel, area)
  ctx.cursor = ctx.state.cursor
  ctx.startVisualInsert(ieVisualAppend, sel, area)
  Result[(), string].ok ()

proc changeOver(
    ctx: CommandContext, sel: VisualSelection, area: BlockArea
): Result[(), string] =
  let entry = InsertEntry(
    kind: ieVisualChange, shape: ctx.buffer.visualShape(sel, area, ctx.state.tabStop)
  )
  let start = ctx.buffer.selectionStart(sel, ctx.state.tabStop)
  if ctx.refusesRegister(sel, area, change = true):
    # Typing can start past the last character, where Normal's cursor cannot.
    ctx.cursor = start
    return ctx.changeRefused(entry, sel.changedBlock(area))
  visualChange(ctx.buffer, ctx.state, sel, area, ctx.register)
  ctx.cursor = ctx.state.cursor
  if ctx.state.mode == EditorMode.Insert:
    ctx.enterInsert(entry, 1)
  ok(())

proc handleVisualChange*(ctx: CommandContext): Result[(), string] =
  ## Delete selection and enter insert mode. `.` changes an area of the same
  ## size at the cursor.
  let (sel, area) = ctx.buffer.operandArea(ctx.state)
  ctx.changeOver(sel, area)

proc handleVisualChange*(ctx: CommandContext, inBlock: VisopBlock): Result[(), string] =
  ## Change the selection's whole lines, and a block as `inBlock` says.
  let (sel, area) = ctx.buffer.operandArea(ctx.state, inBlock)
  ctx.keepingLineEndForGv(sel):
    result = ctx.changeOver(sel, area)

proc handleVisualSwapSelection*(ctx: CommandContext): Result[(), string] =
  ## Swap cursor between start and end of selection
  visualSwapSelection(ctx.buffer, ctx.state)
  ctx.cursor = ctx.state.cursor
  Result[(), string].ok ()

proc deleteForPut(
    ctx: CommandContext, keepRegisters, forInsert: bool
): Result[Option[bool], string] =
  ## Delete the selection before what goes in where it was, as Vim's nv_put
  ## for a register it does not put as text: whether that goes after the
  ## cursor, as the delete left it short of there. None with no selection.
  ## `forInsert` as in `visualDelete`.
  let (sel, area) = ctx.buffer.operandArea(ctx.state)
  if not sel.active:
    return ok(none(bool))
  let start =
    case sel.kind
    of vskBlock:
      area.topLeft
    of vskLine:
      BufferPosition(line: min(sel.start.line, sel.current.line), column: 0)
    of vskChar:
      sel.getSelectionRange()[0]
  let deleted = visualDelete(
    ctx.buffer,
    ctx.state,
    sel,
    area,
    if keepRegisters:
      some('_')
    else:
      none(char),
    forInsert = forInsert,
  )
  if deleted.isErr:
    return err(deleted.error)
  ok(
    some(
      if sel.kind == vskLine:
        ctx.cursor.line < start.line
      else:
        ctx.cursor.column < start.column
    )
  )

proc handleVisualPaste*(
    ctx: CommandContext, args: seq[string], cursorAfter: bool = false, before = false
): Result[(), string] =
  ## Paste over selection (p) as many times as the given count says.
  ## `cursorAfter` is gp/gP, `before` is P/gP; P also keeps the registers.
  let keepRegisters = before and not cursorAfter
  if ctx.register.isSome and ctx.register.get.isReadOnlyRegisterName:
    # `.` is typed again, not put. A read-only register that holds nothing
    # fails only after the selection went, as Vim's nv_put.
    let name = ctx.register.get
    let missing = ctx.state.readOnlyRegisterError(ctx.buffer, name)
    if name == '.' or missing.isSome:
      let
        anchor = ctx.state.activeWindow.visualSelection.start
        kind = ctx.state.operandSelection.kind
        wanted = ctx.state.wanted
        forward = ?ctx.deleteForPut(keepRegisters, forInsert = missing.isNone)
      if forward.isSome:
        # `gv` selects from where the delete left the cursor: to where Visual
        # started for `.`, as Vim's, else only where the text would have gone,
        # as after `visualPaste`.
        ctx.buffer.lastVisual = some(
          VisualArea(
            start: if missing.isNone: anchor else: ctx.cursor,
            cursor: ctx.cursor,
            kind: kind,
            wanted: wanted,
          )
        )
      if missing.isSome:
        return err(missing.get)
      if forward.isSome:
        return ctx.putInserted(forward.get, ctx.givenCount(args), cursorAfter)
      return ok(())
  result = visualPaste(
    ctx.buffer,
    ctx.state,
    ctx.clipboardConfig,
    cursorAfter,
    ctx.register,
    keepRegisters = keepRegisters,
    before = before,
    count = ctx.givenCount(args),
  )
  ctx.cursor = ctx.state.cursor

proc handleVisualReselect*(ctx: CommandContext): Result[(), string] =
  ## Swap the selection with the last Visual area (gv in Visual mode)
  let r = reselectVisual(ctx.buffer, ctx.state)
  if r.isErr:
    return Result[(), string].err r.error
  ctx.cursor = ctx.state.cursor
  Result[(), string].ok ()

proc registerVisualCommands*(registry: CommandRegistry) =
  ## Register all visual mode commands.

  registry.register(
    builtin(bcVisualDelete),
    "Visual Delete",
    "Delete visual selection",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      handleVisualOperator(ctx, voDelete),
    0,
    0,
  )

  registry.register(
    builtin(bcVisualDeleteLines),
    "Visual Delete Lines",
    "Delete the selected lines, or the block in Visual Block (X command)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      handleVisualOperator(ctx, voDelete, vbKeep),
    0,
    0,
  )

  registry.register(
    builtin(bcVisualDeleteToEnd),
    "Visual Delete To End",
    "Delete the selected lines, or the block to each line's end in Visual Block " &
      "(D command)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      handleVisualOperator(ctx, voDelete, vbToLineEnd),
    0,
    0,
  )

  registry.register(
    builtin(bcVisualYank),
    "Visual Yank",
    "Yank (copy) visual selection",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      handleVisualYank(ctx),
    0,
    0,
    writes = rwSelection,
  )

  registry.register(
    builtin(bcVisualYankLines),
    "Visual Yank Lines",
    "Yank (copy) the selected lines, or the block in Visual Block",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      handleVisualYank(ctx, lines = true),
    0,
    0,
    writes = rwKeepBlock,
  )

  registry.register(
    builtin(bcVisualIndent),
    "Visual Indent",
    "Indent visual selection",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      handleVisualOperator(ctx, voIndent, ctx.givenCount(args)),
    0,
    1,
  )

  registry.register(
    builtin(bcVisualDedent),
    "Visual Dedent",
    "Dedent visual selection",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      handleVisualOperator(ctx, voDedent, ctx.givenCount(args)),
    0,
    1,
  )

  registry.register(
    builtin(bcVisualLowercase),
    "Visual Lowercase",
    "Convert visual selection to lowercase",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      handleVisualOperator(ctx, voLowerCase),
    0,
    0,
  )

  registry.register(
    builtin(bcVisualUppercase),
    "Visual Uppercase",
    "Convert visual selection to uppercase",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      handleVisualOperator(ctx, voUpperCase),
    0,
    0,
  )

  registry.register(
    builtin(bcVisualToggleCase),
    "Visual Toggle Case",
    "Toggle case of visual selection",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      handleVisualOperator(ctx, voToggleCase),
    0,
    0,
  )

  registry.register(
    builtin(bcVisualJoinLines),
    "Visual Join Lines",
    "Join lines in visual selection",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      handleVisualOperator(ctx, voJoin),
    0,
    0,
  )

  registry.register(
    builtin(bcVisualToInsertMode),
    "Visual To Insert Mode",
    "Switch from visual mode to insert mode (I command)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      handleVisualToInsertMode(ctx),
    0,
    0,
  )

  registry.register(
    builtin(bcVisualBlockAppend),
    "Visual Block Append",
    "Append after visual block selection (A command)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      handleVisualBlockAppend(ctx),
    0,
    0,
  )

  registry.register(
    builtin(bcVisualChange),
    "Visual Change",
    "Delete selection and enter insert mode (c command)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      handleVisualChange(ctx),
    0,
    0,
  )

  registry.register(
    builtin(bcVisualChangeLines),
    "Visual Change Lines",
    "Change the selected lines (R command)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      handleVisualChange(ctx, vbLines),
    0,
    0,
  )

  registry.register(
    builtin(bcVisualChangeToEnd),
    "Visual Change To End",
    "Change the selected lines, or the block to each line's end in Visual Block " &
      "(C command)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      handleVisualChange(ctx, vbToLineEnd),
    0,
    0,
  )

  registry.register(
    builtin(bcVisualFilter),
    "Visual Filter",
    "Filter the selected lines through a command (! command)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      visualFilter(ctx.buffer, ctx.state)
      ok(()),
    0,
    0,
  )

  registry.register(
    builtin(bcVisualSwapSelection),
    "Visual Swap Selection",
    "Swap cursor between start and end of selection (o command)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      handleVisualSwapSelection(ctx),
    0,
    0,
  )

  registry.register(
    builtin(bcVisualPaste),
    "Visual Paste",
    "Paste over selection (p command)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      handleVisualPaste(ctx, args),
    0,
    1, # A mapping's own count
  )

  registry.register(
    custom("visual.paste.before"),
    "Visual Paste Before",
    "Paste over selection, keeping the registers (P command)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      handleVisualPaste(ctx, args, before = true),
    0,
    1, # A mapping's own count
  )

  registry.register(
    builtin(bcVisualReselect),
    "Visual Reselect",
    "Exchange the selection with the previous visual area (gv command)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      handleVisualReselect(ctx),
    0,
    0,
  )

  registry.register(
    builtin(bcVisualIncrementNumber),
    "Visual Increment Number",
    "Add [count] times the argument (1 if none) to the first number on each selected line (Ctrl-A)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      handleVisualOperator(ctx, voIncrement, ctx.amountTimesCount(args)),
    0,
    1,
  )

  registry.register(
    builtin(bcVisualDecrementNumber),
    "Visual Decrement Number",
    "Subtract [count] times the argument (1 if none) from the first number on each selected line (Ctrl-X)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      handleVisualOperator(ctx, voDecrement, ctx.amountTimesCount(args)),
    0,
    1,
  )

  registry.register(
    builtin(bcVisualIncrementProgressive),
    "Visual Increment Progressive",
    "Add N, 2*N, ... to the numbers on the selected lines, N being [count] times the argument (1 if none) (g Ctrl-A)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      handleVisualOperator(ctx, voIncrementProgressive, ctx.amountTimesCount(args)),
    0,
    1,
  )

  registry.register(
    builtin(bcVisualDecrementProgressive),
    "Visual Decrement Progressive",
    "Subtract N, 2*N, ... from the numbers on the selected lines, N being [count] times the argument (1 if none) (g Ctrl-X)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      handleVisualOperator(ctx, voDecrementProgressive, ctx.amountTimesCount(args)),
    0,
    1,
  )

  registry.register(
    custom("visual.paste.end"),
    "Visual Paste End",
    "Paste over selection and leave cursor after pasted text (gp)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      handleVisualPaste(ctx, args, cursorAfter = true),
    0,
    1, # A mapping's own count
  )

  registry.register(
    custom("visual.paste.before.end"),
    "Visual Paste Before End",
    "Paste over selection and leave cursor after pasted text (gP)",
    proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
      handleVisualPaste(ctx, args, cursorAfter = true, before = true),
    0,
    1, # A mapping's own count
  )
