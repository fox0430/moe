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

## Passthrough commandId dispatch table
##
## Single source of truth for commandIds that translate 1:1 into a
## HandlerResult without needing editor/buffer state. Used by:
##   * normal_handler.nim — Normal mode ctAction / ctCustom branches
##   * handler_manager.nim:executeCommandDirect — Special mode runtime mapping
##   * handler_manager.nim:handleNormalMode — Normal mode result translation
##   * visual_handler.nim / mode_dispatchers.nim:handleVisualMode — Visual
##     mode bindings
##
## Stateful commandIds (changelist.*, bookmark.*, jump.*, editor.open.uri,
## insert.*) are NOT handled here and remain in normal_handler.nim with full
## editor context.

import std/[options, sequtils]

import ../key_bindings/[commands, registry]
import ../modes
from ../command_line/types import WindowNumberUnsupported
import ./handler_result

type PassthroughKind* = enum
  # window.*
  ptNextWindow
  ptPrevWindow
  ptMoveWindowLeft
  ptMoveWindowDown
  ptMoveWindowUp
  ptMoveWindowRight
  ptMaximizeWindowHeight
  ptIncreaseWindowHeight
  ptDecreaseWindowHeight
  ptIncreaseWindowWidth
  ptDecreaseWindowWidth
  ptEqualizeWindows
  ptSwapWindow
  ptNewWindow
  ptCloseWindow
  ptCloseWindowForce
  ptQuitWindow
  ptOnlyWindow
  ptSplitWindow
  ptVSplitWindow
  ptWindowToTabPage
  # tab.page.*
  ptTabPageNext
  ptTabPagePrev
  ptTabPageLastUsed
  # file.*
  ptSave
  ptSaveAndQuit
  ptSaveIfModifiedAndQuit
  ptQuitForce
  ptBufferDelete
  ptNewFile
  ptEnterFiler
  # quickrun
  ptQuickRun
  # viewer.quit
  ptViewerQuit
  # log.refresh
  ptLogRefresh
  # ViewOpeners
  ptShowFiler
  ptEnterHelpViewer
  ptEnterLogViewer
  ptEnterBufferManager
  ptEnterBookmarkManager
  ptEnterBackupManager
  ptEnterRecoveryManager
  ptEnterRecentFile
  ptEnterDebugViewer
  # editor.background
  ptBackground
  # lsp.* (ctCustom)
  ptLspGotoDefinition
  ptLspGotoDeclaration
  ptLspFindReferences
  ptLspCodeLensExecute
  ptLspCallHierarchyIncoming
  ptLspCallHierarchyOutgoing
  ptLspTypeDefinition
  ptLspImplementation
  ptLspHover
  ptLspRename
  ptLspSelectionRange
  ptLspDocumentLink
  ptLspDocumentSymbol
  # terminal
  ptTerminalQuit

const PicksWindowByCount* =
  {ptQuitWindow, ptOnlyWindow, ptCloseWindow, ptNextWindow, ptSwapWindow}
  ## Vim runs these on window N for `N<C-w>q`, `N<C-w>o`, `N<C-w>c`, `N<C-w>w`
  ## and `N<C-w>x`. Window numbers are not supported yet, so a count is
  ## refused rather than run on the current window.

const SizesNewWindowByCount* = {ptSplitWindow, ptVSplitWindow, ptNewWindow}
  ## Vim makes the new window N lines (or columns) for `N<C-w>s`. Refused
  ## until supported, not split at the default size.

const WindowSizeCountUnsupported* = "A window size count is not supported"

const MovesByCount* =
  {ptMoveWindowLeft, ptMoveWindowDown, ptMoveWindowUp, ptMoveWindowRight}
  ## Vim goes N windows over for `N<C-w>j`. Refused until supported.

const WindowMoveCountUnsupported* = "A window move count is not supported"

const ResizesByCount* = {
  ptMaximizeWindowHeight, ptIncreaseWindowHeight, ptDecreaseWindowHeight,
  ptIncreaseWindowWidth, ptDecreaseWindowWidth,
}
  ## Vim resizes by (or, for `N<C-w>_`, to) N for these. Refused until
  ## supported.

const WindowResizeCountUnsupported* = "A window resize count is not supported"

const EndsVisualOnFocusChange* = {
  ptNextWindow, ptPrevWindow, ptMoveWindowLeft, ptMoveWindowDown, ptMoveWindowUp,
  ptMoveWindowRight, ptTabPageNext, ptTabPagePrev, ptTabPageLastUsed, ptWindowToTabPage,
}
  ## Visual ends when the focus moves (`syncActiveWindow`), so with no window
  ## to go to the selection is kept, as in Vim.

proc countError*(k: PassthroughKind): string =
  ## Why `k` with a count is refused, empty when the count is fine.
  if k in PicksWindowByCount:
    WindowNumberUnsupported
  elif k in SizesNewWindowByCount:
    WindowSizeCountUnsupported
  elif k in MovesByCount:
    WindowMoveCountUnsupported
  elif k in ResizesByCount:
    WindowResizeCountUnsupported
  else:
    ""

const KeepsTyping* = {ptTabPageNext, ptTabPagePrev, ptTabPageLastUsed}
  ## Run from Insert and Replace, which go on in the tab page gone to, as Vim's
  ## CTRL-PageDown there.

const ViewOpeners*: seq[
  tuple[
    view: ModeStateKind,
    commandId: string,
    kind: PassthroughKind,
    opens: HandlerResultKind,
  ]
] = @[
  (mskFiler, "filer.show", ptShowFiler, hrShowFiler),
  (mskHelp, "help.open", ptEnterHelpViewer, hrEnterHelpViewer),
  (mskLogViewer, "log.open", ptEnterLogViewer, hrEnterLogViewer),
  (mskBufferManager, "buffer.manager.open", ptEnterBufferManager, hrEnterBufferManager),
  (
    mskBookmarkManager, "bookmark.manager.open", ptEnterBookmarkManager,
    hrEnterBookmarkManager,
  ),
  (mskBackupManager, "backup.manager.open", ptEnterBackupManager, hrEnterBackupManager),
  (
    mskRecoveryManager, "recovery.manager.open", ptEnterRecoveryManager,
    hrEnterRecoveryManager,
  ),
  (mskRecentFile, "recent.file.open", ptEnterRecentFile, hrRecentFile),
  (mskDebug, "debug.open", ptEnterDebugViewer, hrDebug),
] ## What `mode_switch <listing>` runs for a listing shown in Normal mode.

const LeavesTyping* = block:
  ## Run from Insert and Replace, which are left first as by Escape.
  var kinds: set[PassthroughKind]
  for opener in ViewOpeners:
    kinds.incl opener.kind
  kinds

const KeepsVisual* = {
  ptLspSelectionRange, ptMaximizeWindowHeight, ptIncreaseWindowHeight,
  ptDecreaseWindowHeight, ptIncreaseWindowWidth, ptDecreaseWindowWidth,
  ptEqualizeWindows,
}
  ## Run from Visual mode with the selection kept: selection range grows it,
  ## and resizing leaves it on as Vim's CTRL-W `+`, `_` and `=` do. Most others
  ## end Visual mode first, as a command typed after `:` does and as Vim's
  ## CTRL-W `s`, `q` and `c` do even when refused. Moving to another window
  ## ends it even on the same buffer, where Vim keeps it: Visual belongs to
  ## one window.

proc lookupPassthrough*(commandId: string): Option[PassthroughKind] =
  ## Return the canonical PassthroughKind for `commandId`, or none for
  ## commandIds that need editor state (handled elsewhere).
  case commandId
  of "window.next":
    some(ptNextWindow)
  of "window.prev":
    some(ptPrevWindow)
  of "window.move.left":
    some(ptMoveWindowLeft)
  of "window.move.down":
    some(ptMoveWindowDown)
  of "window.move.up":
    some(ptMoveWindowUp)
  of "window.move.right":
    some(ptMoveWindowRight)
  of "window.maximize-height":
    some(ptMaximizeWindowHeight)
  of "window.increase-height":
    some(ptIncreaseWindowHeight)
  of "window.decrease-height":
    some(ptDecreaseWindowHeight)
  of "window.increase-width":
    some(ptIncreaseWindowWidth)
  of "window.decrease-width":
    some(ptDecreaseWindowWidth)
  of "window.equalize":
    some(ptEqualizeWindows)
  of "window.swap":
    some(ptSwapWindow)
  of "window.new":
    some(ptNewWindow)
  of "window.close":
    some(ptCloseWindow)
  of "window.close.force":
    some(ptCloseWindowForce)
  of "window.quit":
    some(ptQuitWindow)
  of "window.only":
    some(ptOnlyWindow)
  of "window.split":
    some(ptSplitWindow)
  of "window.vsplit":
    some(ptVSplitWindow)
  of "window.to.tab.page":
    some(ptWindowToTabPage)
  of "tab.page.next":
    some(ptTabPageNext)
  of "tab.page.prev":
    some(ptTabPagePrev)
  of "tab.page.last.used":
    some(ptTabPageLastUsed)
  of "file.save":
    some(ptSave)
  of "file.save.and.quit":
    some(ptSaveAndQuit)
  of "file.save.if.modified.and.quit":
    some(ptSaveIfModifiedAndQuit)
  of "file.quit.force":
    some(ptQuitForce)
  of "file.close":
    some(ptBufferDelete)
  of "file.new":
    some(ptNewFile)
  of "filer.open":
    some(ptEnterFiler)
  of "quickrun":
    some(ptQuickRun)
  of "viewer.quit":
    some(ptViewerQuit)
  of "log.refresh":
    some(ptLogRefresh)
  of "editor.background":
    some(ptBackground)
  of "lsp.goto.definition":
    some(ptLspGotoDefinition)
  of "lsp.goto.declaration":
    some(ptLspGotoDeclaration)
  of "lsp.find.references":
    some(ptLspFindReferences)
  of "lsp.codelens.execute":
    some(ptLspCodeLensExecute)
  of "lsp.callhierarchy.incoming":
    some(ptLspCallHierarchyIncoming)
  of "lsp.callhierarchy.outgoing":
    some(ptLspCallHierarchyOutgoing)
  of "lsp.goto.type.definition":
    some(ptLspTypeDefinition)
  of "lsp.goto.implementation":
    some(ptLspImplementation)
  of "lsp.hover":
    some(ptLspHover)
  of "lsp.rename":
    some(ptLspRename)
  of "lsp.selection.range":
    some(ptLspSelectionRange)
  of "lsp.document.link":
    some(ptLspDocumentLink)
  of "lsp.document.symbol":
    some(ptLspDocumentSymbol)
  else:
    for opener in ViewOpeners:
      if opener.commandId == commandId:
        return some(opener.kind)
    none(PassthroughKind)

func opens(k: PassthroughKind): HandlerResultKind =
  for opener in ViewOpeners:
    if opener.kind == k:
      return opener.opens

proc toHandlerResult*(k: PassthroughKind, count = 0): HandlerResult =
  ## Translate a PassthroughKind into its canonical HandlerResult. `count` is
  ## the one typed before the key, 0 for none, for the commands that take one.
  case k
  of ptTerminalQuit:
    HandlerResult(kind: hrTerminalQuit)
  of LeavesTyping:
    HandlerResult(kind: k.opens)
  of ptNextWindow:
    HandlerResult(kind: hrNextWindow)
  of ptPrevWindow:
    HandlerResult(kind: hrPrevWindow)
  of ptMoveWindowLeft:
    HandlerResult(kind: hrMoveWindowLeft)
  of ptMoveWindowDown:
    HandlerResult(kind: hrMoveWindowDown)
  of ptMoveWindowUp:
    HandlerResult(kind: hrMoveWindowUp)
  of ptMoveWindowRight:
    HandlerResult(kind: hrMoveWindowRight)
  of ptMaximizeWindowHeight:
    HandlerResult(kind: hrMaximizeWindowHeight)
  of ptIncreaseWindowHeight:
    HandlerResult(kind: hrIncreaseWindowHeight)
  of ptDecreaseWindowHeight:
    HandlerResult(kind: hrDecreaseWindowHeight)
  of ptIncreaseWindowWidth:
    HandlerResult(kind: hrIncreaseWindowWidth)
  of ptDecreaseWindowWidth:
    HandlerResult(kind: hrDecreaseWindowWidth)
  of ptEqualizeWindows:
    HandlerResult(kind: hrEqualizeWindows)
  of ptSwapWindow:
    HandlerResult(kind: hrSwapWindow)
  of ptNewWindow:
    HandlerResult(kind: hrNew)
  of ptCloseWindow:
    HandlerResult(kind: hrCloseWindow)
  of ptCloseWindowForce:
    # ZQ, which is `:q!`.
    HandlerResult(kind: hrCloseWindow, forceClose: true, asQuit: true)
  of ptQuitWindow:
    HandlerResult(kind: hrCloseWindow, forceClose: false, asQuit: true)
  of ptOnlyWindow:
    HandlerResult(kind: hrOnlyWindow)
  of ptSplitWindow:
    HandlerResult(kind: hrHSplit, hsplitFilename: none(string))
  of ptVSplitWindow:
    HandlerResult(kind: hrVSplit, vsplitFilename: none(string))
  of ptWindowToTabPage:
    HandlerResult(kind: hrTabPage, tabPageOp: tpMoveWindow, tabPageCount: count)
  of ptTabPageNext:
    HandlerResult(kind: hrTabPage, tabPageOp: tpGo, tabPageCount: count)
  of ptTabPagePrev:
    HandlerResult(kind: hrTabPage, tabPageOp: tpBack, tabPageCount: count)
  of ptTabPageLastUsed:
    HandlerResult(kind: hrTabPage, tabPageOp: tpLastUsed)
  of ptSave:
    HandlerResult(kind: hrSave, saveFilename: none(string), forceSave: false)
  of ptSaveAndQuit:
    HandlerResult(
      kind: hrSaveAndQuit, saveAndQuitFilename: none(string), forceQuitAfterSave: false
    )
  of ptSaveIfModifiedAndQuit:
    HandlerResult(
      kind: hrSaveAndQuit,
      saveAndQuitFilename: none(string),
      forceQuitAfterSave: false,
      writeOnlyIfModified: true,
    )
  of ptQuitForce:
    HandlerResult(kind: hrQuit)
  of ptBufferDelete:
    HandlerResult(kind: hrBufferDelete, forceBufferDelete: false)
  of ptNewFile:
    HandlerResult(kind: hrEnew)
  of ptEnterFiler:
    HandlerResult(kind: hrEnterFiler, enterFilerPath: none(string))
  of ptQuickRun:
    HandlerResult(kind: hrQuickRun)
  of ptViewerQuit:
    HandlerResult(kind: hrViewerQuit)
  of ptLogRefresh:
    HandlerResult(kind: hrLogViewerRefresh)
  of ptBackground:
    HandlerResult(kind: hrBackground)
  of ptLspGotoDefinition:
    HandlerResult(kind: hrLspGotoDefinition)
  of ptLspGotoDeclaration:
    HandlerResult(kind: hrLspGotoDeclaration)
  of ptLspFindReferences:
    HandlerResult(kind: hrLspFindReferences)
  of ptLspCodeLensExecute:
    HandlerResult(kind: hrLspCodeLensExecute)
  of ptLspCallHierarchyIncoming:
    HandlerResult(kind: hrLspCallHierarchyIncoming)
  of ptLspCallHierarchyOutgoing:
    HandlerResult(kind: hrLspCallHierarchyOutgoing)
  of ptLspTypeDefinition:
    HandlerResult(kind: hrLspTypeDefinition)
  of ptLspImplementation:
    HandlerResult(kind: hrLspImplementation)
  of ptLspHover:
    HandlerResult(kind: hrLspHover)
  of ptLspRename:
    HandlerResult(kind: hrLspRename, hrLspNewName: "")
  of ptLspSelectionRange:
    HandlerResult(kind: hrLspSelectionRange)
  of ptLspDocumentLink:
    HandlerResult(kind: hrLspDocumentLink)
  of ptLspDocumentSymbol:
    HandlerResult(kind: hrLspDocumentSymbol)

proc namedPassthrough(name: string): Option[HandlerResult] =
  let commandId = actionCommandId(name)
  if commandId.isNone:
    return none(HandlerResult)
  let passthrough = lookupPassthrough(commandId.get)
  if passthrough.isNone:
    return none(HandlerResult)
  some(passthrough.get.toHandlerResult())

proc windowGKeyToHandlerResult*(key: KeyCombo): Option[HandlerResult] =
  ## `windowSecondKeyToHandlerResult` for the key after `C-w g`.
  for c in TabPageCommands:
    if parseKeyCombo(c.key) == some(key):
      return namedPassthrough(c.name)
  none(HandlerResult)

proc tabPageKeyToHandlerResult*(key: KeyCombo): Option[HandlerResult] =
  ## HandlerResult for a `TabPageKeys` key, none for any other.
  for c in TabPageKeys:
    if parseKeyCombo(c.key) == some(key):
      return namedPassthrough(c.name)
  none(HandlerResult)

proc windowSecondKeyToHandlerResult*(key: KeyCombo): Option[HandlerResult] =
  ## HandlerResult for a `C-w <key>` second key, resolved through the same
  ## command names as the Normal-mode bindings. None for unknown keys.
  for c in WindowSecondKeyCommands:
    if windowSecondKeys(c.key).anyIt(parseKeyCombo(it) == some(key)):
      return namedPassthrough(c.name)
  none(HandlerResult)
