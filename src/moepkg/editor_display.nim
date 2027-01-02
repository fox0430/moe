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

## Display toggle commands. Config-backed read accessors live in
## types/editor_types.nim.

import std/options

import types/editor_types, git_cache, macro_recording, pending_input, key_router

export GitRefreshMode

type
  ActiveGitStatus* = object ## Cached Git information for the active editor buffer.
    branch*: string
    added*, modified*, deleted*: int

  FrontendStatus* = object
    ## Frontend-neutral status values for an embedding host to display.
    modeLabel*: string
    recordingLabel*: string
    message*: string
    modeMessage*: string
      ## Vim's showmode message (`-- INSERT --`), for a host to show while
      ## `message` is empty.
    pendingKeys*: string
      ## The keys of a command not complete yet (`"a2y`). `message` does not
      ## carry them, so a host shows this to tell an operator is pending.
    git*: ActiveGitStatus

proc statusModeLabel*(e: Editor): string =
  ## Return the mode label displayed by the status line.
  ## An active command, search, or rename overlay takes precedence over the
  ## editor's underlying mode.
  if e.state.overlay.isSome:
    e.state.overlayModeLabel
  else:
    modeLabel(e.activeWindow.statusMode, e.state.resumedMode)

proc modeMessage*(e: Editor): string =
  ## Vim's showmode message (`-- INSERT --`), empty in the modes it does not
  ## name. Read from state on every draw, so it shows again once a message that
  ## covered it is gone.
  if e.state.hasOverlay:
    return ""
  let mode = e.activeWindow.mode
  case mode
  of EditorMode.Insert, EditorMode.Replace, EditorMode.Visual, EditorMode.VisualLine,
      EditorMode.VisualBlock, EditorMode.Terminal:
    "-- " & modeLabel(mode, e.state.resumedMode) & " --"
  of EditorMode.Normal:
    if e.state.resumesInsert:
      "-- " & e.state.resumedMode.resumeLabel & " --"
    else:
      ""
  else:
    ""

proc currentStatusMessage*(e: Editor): string =
  ## Return the question the next key answers, else the current transient
  ## status message.
  result = e.keyRouter.registry.question
  if result.len == 0:
    result = e.state.statusMessage

proc pendingKeys*(e: Editor): string =
  ## The keys typed for a command or a mapping not complete yet, as Vim's
  ## showcmd shows them. Keys typed at a prompt or to a terminal job are not,
  ## nor the first key of a sequence a viewer reads itself (`gg` in the file tree),
  ## but those a picker's Normal mode waits on are. Empty while a question is up:
  ## it already tells what the keys wait for.
  if e.state.isPickerOverlay and e.state.picker.normal:
    return e.state.picker.pendingKeys & e.keyRouter.heldKeysLabel
  if e.state.hasOverlay or e.keyRouter.registry.question.len > 0:
    return ""
  e.state.pendingInput.typedKeys(e.keyRouter.registry) & e.keyRouter.heldKeysLabel

proc activeGitStatus*(e: Editor): ActiveGitStatus =
  ## Return cached Git information for the active buffer without refreshing it.
  let
    buffer = e.activeBuffer
    counts = e.state.git.gitDiffCounts(buffer)
  ActiveGitStatus(
    branch: e.state.git.gitBranchName(buffer),
    added: counts.added,
    modified: counts.modified,
    deleted: counts.deleted,
  )

proc frontendStatus*(e: Editor): FrontendStatus =
  ## Return one consistent snapshot of the active editor status.
  FrontendStatus(
    modeLabel: e.statusModeLabel,
    recordingLabel: e.state.pendingInput.macroState.recordingLabel,
    message: e.currentStatusMessage,
    modeMessage: e.modeMessage,
    pendingKeys: e.pendingKeys,
    git: e.activeGitStatus,
  )

proc frontendGitStatusEnabled*(e: Editor): bool =
  ## Whether the editor maintains Git status for an embedding frontend.
  e.state.frontendSubscriptions.gitStatus

proc setFrontendGitStatusEnabled*(e: Editor, enabled: bool) =
  ## Enable or disable active-buffer Git status maintenance for a frontend.
  ## Enabling forces the diff cache stale so the next frame refreshes it.
  var subscriptions = e.state.frontendSubscriptions
  if subscriptions.gitStatus == enabled:
    return

  subscriptions.gitStatus = enabled
  e.state.frontendSubscriptions = subscriptions
  if enabled:
    e.state.git.requestGitRefresh(e.activeBuffer)

proc setFrontendGitRefreshMode*(e: Editor, mode: GitRefreshMode) =
  ## Choose periodic (default) or host-driven Git refresh scheduling.
  ## Event-driven mode still refreshes on edits, saves, reloads and first use.
  ## Continue calling tick to collect asynchronous results in either mode.
  e.state.git.setGitRefreshMode(mode)

proc notifyGitRepositoryChanged*(e: Editor, rootPath = "") =
  ## Notify Moe after a Git/worktree change observed by the embedding host.
  ## Pass the worktree root, or empty to invalidate every cached repository.
  ## Marshal watcher callbacks onto the editor thread before calling this.
  e.state.git.notifyGitRepositoryChanged(rootPath)

proc frontendGitStatusRevision*(e: Editor): uint64 =
  ## Completion revision for hosts to observe after tick, without callbacks.
  ## A change means what the cache shows changed: counts, tracked state or
  ## branch name. A refresh with the same answer leaves it alone. Use frontendStatus to
  ## read the active buffer; buffer activation can change it independently.
  e.state.git.revision

proc toggleStatusLine*(e: Editor) =
  e.showStatusLine = not e.showStatusLine

proc setStatusLineVisible*(e: Editor, visible: bool) =
  e.showStatusLine = visible

proc toggleLineWrap*(e: Editor) =
  e.lineWrap = not e.lineWrap

proc setLineWrap*(e: Editor, enabled: bool) =
  e.lineWrap = enabled

proc toggleMultiStatusLine*(e: Editor) =
  e.multiStatusLine = not e.multiStatusLine

proc setMultiStatusLine*(e: Editor, enabled: bool) =
  e.multiStatusLine = enabled

proc toggleSidebar*(e: Editor) =
  e.showSidebar = not e.showSidebar

proc setSidebarVisible*(e: Editor, visible: bool) =
  e.showSidebar = visible

proc toggleGitDiff*(e: Editor) =
  e.showGitDiff = not e.showGitDiff
  if e.showGitDiff:
    e.state.git.requestGitRefresh(e.activeBuffer)

proc setGitDiffVisible*(e: Editor, visible: bool) =
  e.showGitDiff = visible
  if visible:
    e.state.git.requestGitRefresh(e.activeBuffer)

proc toggleSyntaxChecker*(e: Editor) =
  e.showSyntaxChecker = not e.showSyntaxChecker

proc setSyntaxCheckerVisible*(e: Editor, visible: bool) =
  e.showSyntaxChecker = visible
