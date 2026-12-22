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

## The commands on tab pages: `:tabnext` and the like, `gt`, CTRL-W T.

import std/[math, options, strutils]

import pkg/results

import ../[editor, types, status_line]

import ../types/window_manager_types

import handler_result, list_ops, window_ops

const
  MaxCount = int32.high.int div 2
    ## Leaves room to add a tab page number in a 32-bit int.
  InvalidArgument = "E475: Invalid argument: "
  LastUsedGone = "E475: Invalid value for argument #"
  CannotCloseLast = "E784: Cannot close last tab page"
  AlreadyOnlyOne = "Already only one tab page"

proc parseCount(text: string): Option[int] =
  ## The number `text` is, clamped to what fits, or none.
  if text.len == 0 or not text.allCharsInSet(Digits):
    return none(int)
  try:
    some(min(parseInt(text), MaxCount))
  except ValueError:
    some(MaxCount)

proc tabPageNumber(
    e: Editor, arg: string, default: int, moves = false
): Result[int, string] =
  ## The tab page `arg` names, from 1, as Vim's get_tabpage_arg: `2`, `+1`,
  ## `-1`, `$` or `#`, `default` for none. With `moves`, the one `:tabmove`
  ## goes after: 0 is allowed, and going left skips the tab page passed.
  let current = e.tabPageIndex + 1
  if arg.len == 0:
    return ok(default)
  var number: int
  case arg[0]
  of '+', '-':
    let step =
      if arg.len == 1:
        some(1)
      else:
        parseCount(arg[1 .. ^1])
    if step.isNone or step.get == 0:
      return err(InvalidArgument & arg)
    number =
      if arg[0] == '+':
        current + step.get
      elif moves:
        current - step.get - 1
      else:
        current - step.get
  of '$', '#':
    if arg.len > 1:
      return err(InvalidArgument & arg)
    if arg == "$":
      number = e.tabPages.len
    elif e.lastTabPage.isNil:
      return err(LastUsedGone)
    else:
      number = e.tabPages.find(e.lastTabPage) + 1
  else:
    let typed = parseCount(arg)
    if typed.isNone:
      return err(InvalidArgument & arg)
    number = typed.get
  if number < (if moves: 0 else: 1) or number > e.tabPages.len:
    return err(InvalidArgument & arg)
  ok(number)

proc goLeft(e: Editor, steps: int) =
  ## Go `steps` tab pages to the left, wrapping around.
  e.goToTabPage(e.tabPages[floorMod(e.tabPageIndex - steps, e.tabPages.len)])

proc tabPageListing(e: Editor): seq[string] =
  ## The lines of `:tabs`, as Vim's: `>` the current window, `+` a change.
  for i, page in e.tabPages:
    result.add "Tab page " & $(i + 1)
    for win in page.windows:
      let changed =
        win.buffer.isModified and win.buffer.displayName.isNone and
        not win.buffer.isUtilityBuffer
      result.add (if win == e.activeWindow: "> " else: "  ") &
        (if changed: "+ " else: "  ") & win.windowName

proc runTabPageOp(e: Editor, r: HandlerResult): Result[(), string] =
  ## An error with no text only beeps.
  let last = e.tabPages.len
  case r.tabPageOp
  of tpGo:
    if r.tabPageCount > last:
      return err("")
    if r.tabPageCount > 0:
      e.goToTabPage(e.tabPages[r.tabPageCount - 1])
    else:
      e.goLeft(-1)
  of tpBack:
    e.goLeft(max(1, r.tabPageCount))
  of tpLastUsed:
    if e.lastTabPage.isNil:
      return err("")
    e.goToTabPage(e.lastTabPage)
  of tpMoveWindow:
    return e.moveWindowToTabPage(r.tabPageCount)
  of tpNext:
    let number = ?e.tabPageNumber(r.tabPageArg, (e.tabPageIndex + 1) mod last + 1)
    e.goToTabPage(e.tabPages[number - 1])
  of tpPrevious:
    let steps =
      if r.tabPageArg.len == 0:
        some(1)
      else:
        parseCount(r.tabPageArg)
    if steps.isNone or steps.get == 0:
      return err(InvalidArgument & r.tabPageArg)
    e.goLeft(steps.get)
  of tpFirst:
    e.goToTabPage(e.tabPages[0])
  of tpLast:
    e.goToTabPage(e.tabPages[^1])
  of tpClose:
    if last == 1:
      return err(CannotCloseLast)
    let number = ?e.tabPageNumber(r.tabPageArg, e.tabPageIndex + 1)
    e.closeTabPage(e.tabPages[number - 1])
  of tpOnly:
    if last == 1:
      # Vim says so with no error.
      e.state.statusMessage = AlreadyOnlyOne
      return ok(())
    let number = ?e.tabPageNumber(r.tabPageArg, e.tabPageIndex + 1)
    e.goToTabPage(e.tabPages[number - 1])
    let others = e.tabPages
    for page in others:
      if page != e.currentTabPage:
        e.closeTabPage(page)
  of tpMove:
    let after = ?e.tabPageNumber(r.tabPageArg, last, moves = true)
    # `after` counts the current tab page, which moves out from under it.
    e.moveTabPage(
      if after > e.tabPageIndex:
        after - 1
      else:
        after
    )
  of tpList:
    e.showListing(e.tabPageListing)
  ok(())

proc processTabPageResult*(e: Editor, r: HandlerResult): bool =
  ## Run `hrTabPage`. Returns true to continue.
  let ran = e.runTabPageOp(r)
  if ran.isErr:
    if ran.error.len > 0:
      e.state.statusMessage = ran.error
    # As a Vim error, it ends the mapping that ran it.
    e.state.beep()
  true
