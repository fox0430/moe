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

## LSP Call Hierarchy: three-stage cascade
## (prepare → incoming/outgoing) plus per-item incoming/outgoing requests
## driven from the call hierarchy.

import std/[json, options, tables]

import pkg/results

import
  types/editor_types,
  buffer_listings,
  viewer_mode,
  editor_lsp,
  lsp_integration,
  callhierarchy_viewer
import lsp/protocol/types as lspTypes

const CallHierarchyFeatures = {
  lrfCallHierarchyPrepareIncoming, lrfCallHierarchyPrepareOutgoing,
  lrfCallHierarchyIncoming, lrfCallHierarchyOutgoing,
}

proc cancelAllCallHierarchy*(e: Editor) =
  for f in CallHierarchyFeatures:
    cancelIfPending(e, f)

proc startCallHierarchyRequest(e: Editor, kind: CallHierarchyRequestKind): bool =
  ## Start an async call hierarchy request (2-stage: prepare -> incoming/outgoing)
  ## Returns true if request was started
  if not e.lsp.enabled:
    e.state.statusMessage = "LSP is not enabled"
    return false

  if not e.lspFeatureEnabled(e.activeBuffer(), callHierarchy):
    e.state.statusMessage = "LSP call hierarchy is disabled"
    return false

  let activeBuffer = e.activeBuffer()

  if not e.lsp.hasCallHierarchySupport(activeBuffer):
    e.state.statusMessage = "Call hierarchy not supported"
    return false

  cancelAllCallHierarchy(e)

  let feature =
    if kind == chrkPrepareIncoming:
      lrfCallHierarchyPrepareIncoming
    else:
      lrfCallHierarchyPrepareOutgoing
  let line = e.activeWindow.cursor.line
  let col = e.activeWindow.cursor.column

  let ctxRes = e.startContextualRequest(
    feature,
    proc(): Result[int, string] =
      e.lsp.startCallHierarchyPrepareRequest(activeBuffer, line, col),
    trigger = lrtUserAction,
  )
  if ctxRes.isErr:
    e.state.statusMessage = "LSP call hierarchy failed: " & ctxRes.error
    return false
  return true

proc showCallHierarchy(
    e: Editor, items: seq[lspTypes.CallHierarchyItem], viewKind: CallHierarchyViewKind
) =
  ## List `items`, in place of the calls the window lists already (Incoming ↔
  ## Outgoing): closing it still goes to where the first was opened from.
  let
    chState = newCallHierarchyViewerState(items, viewKind)
    modeState = ModeState(kind: mskCallHierarchy, callHierarchy: chState)
    view = chState.createCallHierarchyTextBuffer()
    win = e.activeWindow
  if win.viewerEntry.isSome and win.modeState.kind == mskCallHierarchy:
    win.modeState = modeState
    # The answer comes at any time: it ends a selection or a command begun on
    # the rows that go.
    e.showOtherListing(win, view, BufferPosition())
    win.viewport.resetViewportTop()
    win.viewport.leftCell = 0
  else:
    let entered = e.enterViewerMode(mskCallHierarchy, modeState, view, vpInPlace)
    if entered.isErr:
      e.state.statusMessage = "Failed to open call hierarchy: " & entered.error
      return

  let
    direction = if viewKind == chvkIncoming: "incoming" else: "outgoing"
    noun = if items.len == 1: "call" else: "calls"
  e.state.statusMessage = $items.len & " " & direction & " " & noun & " found"

proc handlePrepareResponse(
    e: Editor, prepareFeature: LspRequestFeature, resultOpt: Option[JsonNode]
) =
  ## Prepare completed: parse items, fire the second-stage request. The
  ## `del(prepareFeature)` already happened at the call site.
  if resultOpt.isNone:
    e.state.statusMessage = "No callable symbol at cursor"
    return

  let prepareItems = parseCallHierarchyPrepareResponse(resultOpt.get)
  if prepareItems.len == 0:
    e.state.statusMessage = "No callable symbol at cursor"
    return

  let item = prepareItems[0]
  let nextFeature =
    if prepareFeature == lrfCallHierarchyPrepareIncoming:
      lrfCallHierarchyIncoming
    else:
      lrfCallHierarchyOutgoing
  let ctxRes = e.startContextualRequest(
    nextFeature,
    proc(): Result[int, string] =
      if nextFeature == lrfCallHierarchyIncoming:
        e.lsp.startCallHierarchyIncomingCallsRequest(item)
      else:
        e.lsp.startCallHierarchyOutgoingCallsRequest(item),
    # Stage 2 targets item.uri, not the active buffer. Match the item-driven
    # semantics of requestCallHierarchy{Incoming,Outgoing}ForItem so a
    # mid-flight buffer switch doesn't silently drop the response.
    isItemDriven = true,
    trigger = lrtUserAction,
  )
  if ctxRes.isErr:
    e.state.statusMessage = "LSP call hierarchy failed: " & ctxRes.error

proc handleCallsResponse(
    e: Editor, ctx: LspRequestContext, resultOpt: Option[JsonNode]
) =
  ## Incoming/outgoing completed: convert items and list them.
  let feature = ctx.feature
  # A request from a viewer answers that viewer. However it ended, the answer
  # would land on whatever the window shows now.
  if ctx.viewerWindow != nil and (
    e.activeWindow != ctx.viewerWindow or
    ctx.viewerWindow.modeState.kind != mskCallHierarchy
  ):
    if ctx.viewerWindow.modeState.kind == mskCallHierarchy:
      e.state.statusMessage = "Call hierarchy result dropped: viewer lost focus"
    return

  # One from a text window would cover the listing shown now.
  if ctx.viewerWindow.isNil and e.activeWindow.showsListing:
    e.state.statusMessage = "Call hierarchy result dropped: a listing has the focus"
    return

  # The viewer it came from (toggling between Incoming and Outgoing) takes the
  # answer in any mode; a text window only where it can be covered.
  if e.state.overlay.isSome or
      (ctx.viewerWindow.isNil and not e.state.mode.isNormalOrVisualMode):
    return

  let (viewKind, emptyMsg) =
    if feature == lrfCallHierarchyIncoming:
      (chvkIncoming, "No incoming calls found")
    else:
      (chvkOutgoing, "No outgoing calls found")

  if resultOpt.isNone:
    e.state.statusMessage = emptyMsg
    return

  var items: seq[lspTypes.CallHierarchyItem] = @[]
  if feature == lrfCallHierarchyIncoming:
    let calls = parseCallHierarchyIncomingCallsResponse(resultOpt.get)
    if calls.len == 0:
      e.state.statusMessage = emptyMsg
      return
    for call in calls:
      items.add(call.`from`)
  else:
    let calls = parseCallHierarchyOutgoingCallsResponse(resultOpt.get)
    if calls.len == 0:
      e.state.statusMessage = emptyMsg
      return
    for call in calls:
      items.add(call.to)

  e.showCallHierarchy(items, viewKind)

proc pollLspCallHierarchy*(e: Editor) =
  ## Poll for pending call hierarchy request response
  ## Handles 2-stage request: prepare -> incoming/outgoing
  ##
  ## classifyResponse honours ctx.isItemDriven: for item-driven requests it
  ## skips the buffer/version guard (the viewer's synthetic buffer would
  ## otherwise trigger lrsGone). handleCallsResponse checks the mode, that no
  ## listing would be covered, and that a viewer's own request still finds it.
  e.pollOneShotLspResponse(CallHierarchyFeatures, "call hierarchy"):
    if feature in {lrfCallHierarchyPrepareIncoming, lrfCallHierarchyPrepareOutgoing}:
      handlePrepareResponse(e, feature, resultOpt)
    else:
      handleCallsResponse(e, ctx, resultOpt)

proc requestLspCallHierarchyIncoming*(e: Editor): bool =
  ## Request LSP incoming calls at current cursor position (async)
  ## Returns true if request was started
  e.startCallHierarchyRequest(chrkPrepareIncoming)

proc requestLspCallHierarchyOutgoing*(e: Editor): bool =
  ## Request LSP outgoing calls at current cursor position (async)
  ## Returns true if request was started
  e.startCallHierarchyRequest(chrkPrepareOutgoing)

proc storeItemDrivenPending(e: Editor, feature: LspRequestFeature, requestId: int) =
  ## Populate pending[feature] for a request that targets item.uri rather than
  ## the active buffer. The active buffer here is often the synthetic viewer
  ## buffer (no path), so classifyResponse's buffer/version guard doesn't
  ## apply; handleCallsResponse guards it by the viewer window instead.
  storeContextualRequest(
    e.state.lspCache, feature, e.activeBuffer, requestId, isItemDriven = true
  )
  if e.activeWindow.modeState.kind == mskCallHierarchy:
    e.state.lspCache.pending[feature].viewerWindow = e.activeWindow

proc requestCallHierarchyIncomingForItem*(
    e: Editor, item: lspTypes.CallHierarchyItem
): bool =
  ## Request incoming calls for a specific CallHierarchyItem (async)
  ## Used from the call hierarchy when user presses 'i'
  ## Returns true if request was started
  if not e.lsp.enabled:
    e.state.statusMessage = "LSP is not enabled"
    return false

  cancelAllCallHierarchy(e)
  let reqRes = e.lsp.startCallHierarchyIncomingCallsRequest(item)
  if reqRes.isErr:
    e.state.statusMessage = "LSP incoming calls failed: " & reqRes.error
    return false
  storeItemDrivenPending(e, lrfCallHierarchyIncoming, reqRes.get)
  return true

proc requestCallHierarchyOutgoingForItem*(
    e: Editor, item: lspTypes.CallHierarchyItem
): bool =
  ## Request outgoing calls for a specific CallHierarchyItem (async)
  ## Used from the call hierarchy when user presses 'o'
  ## Returns true if request was started
  if not e.lsp.enabled:
    e.state.statusMessage = "LSP is not enabled"
    return false

  cancelAllCallHierarchy(e)
  let reqRes = e.lsp.startCallHierarchyOutgoingCallsRequest(item)
  if reqRes.isErr:
    e.state.statusMessage = "LSP outgoing calls failed: " & reqRes.error
    return false
  storeItemDrivenPending(e, lrfCallHierarchyOutgoing, reqRes.get)
  return true
