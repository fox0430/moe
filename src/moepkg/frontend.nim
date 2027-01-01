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

## Public convenience facade for embedding Moe in a non-terminal frontend.
##
## Hosts can construct and drive an `Editor`, translate native input through
## the frontend-neutral handlers, and read `FrontendStatus` without depending
## on Moe's terminal application entry point.
##
## Call `setFrontendGitStatusEnabled(true)` once when the host displays Git
## status, then call `tick` each frame before reading `frontendStatus`.
## Hosts with filesystem/Git watchers can select `grmEventDriven` using
## `setFrontendGitRefreshMode`, then call `notifyGitRepositoryChanged` on the
## editor thread. `frontendGitStatusRevision` changes only when the shown
## values do; a refresh or notification with the same answer leaves it as is.
##
## External work (`[Hook]` commands, builds, syntax checks, filters, `:!`)
## runs on the event loop and the pending queue, which only the terminal
## frontend drives; a host here does not, so a quit it acts on waits for
## nothing. `BufWritePre` hooks are the exception: a write runs them where it
## is and waits. Set `Editor.blockingWait` to draw and take Ctrl-C meanwhile.
## Its `breakcheck` is called from inside key handling while a replay runs
## long; a host that cannot read input then leaves it nil, and a replay that
## runs itself stops at a depth instead of at a Ctrl-C. Give back what either
## takes in `finish`. A write in a replay waits inside it, so a Ctrl-C read there
## is to drop what `breakcheck` took before it too.
##
## `activateBuffer` keeps its `bool` shape for hosts already built against it.
## `tryActivateBuffer` is the same call with the reason it failed — a buffer that
## no longer exists, or the FileTree sidebar refusing another tab. Either is a
## jump, as the tab line's switch is: Ctrl-o comes back. Pass `asJump = false`
## for a switch the user did not ask for, such as restoring a layout.
##
## `listedBufferInfos` is the tab line's list: every buffer by number, the
## same from any window. The active window's tab is marked while that window
## shows it, so none is while a viewer covers it or the FileTree has focus.

import
  config, editor, editor_frame, editor_display, editor_buffers, frontend_input, handler
import command_handlers/handler_result
from picker/catalog import PickerSourceKind
from types/editor_types import
  BlockingWait, Breakcheck, HostResultFilter, hostResultRequestCount,
  takeHostResultRequest

export
  handler_result.HandlerResult, handler_result.HandlerResultKind,
  handler_result.TerminalSwitch, catalog.PickerSourceKind
export
  BlockingWait, Breakcheck, HostResultFilter, hostResultRequestCount,
  takeHostResultRequest

export config.EditorConfig, config.newEditorConfig
export editor.Editor, editor.newEditor
export editor_frame.tick
export
  editor_display.FrontendStatus, editor_display.ActiveGitStatus,
  editor_display.frontendStatus, editor_display.frontendGitStatusEnabled,
  editor_display.setFrontendGitStatusEnabled, editor_display.GitRefreshMode,
  editor_display.setFrontendGitRefreshMode, editor_display.notifyGitRepositoryChanged,
  editor_display.frontendGitStatusRevision
export
  editor_buffers.OpenBufferInfo, editor_buffers.filePath,
  editor_buffers.listedBufferInfos, editor_buffers.activateBuffer,
  editor_buffers.tryActivateBuffer, editor_buffers.closeBuffer,
  editor_buffers.deleteCurrentBuffer
{.push warning[Deprecated]: off.}
export editor_buffers.activeWindowBuffers, editor_buffers.moveBuffer
{.pop.}
export
  frontend_input.GridRegion, frontend_input.PointerButton, frontend_input.PointerAction,
  frontend_input.PointerInput, frontend_input.ScrollInput, frontend_input.ScrollOutcome
export
  handler.handleKeyCombo, handler.handleTextInput, handler.handleEvent,
  handler.releaseExternalResources
