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

import std/[options, monotimes, times, tables, strutils]

import celina_backend as celina

import
  modes,
  buffer,
  language_indent,
  types/registers_types,
  types/filer_types,
  types/filetree_types,
  types/log_viewer_types,
  types/help_viewer_types,
  types/command_completion_types,
  message_log,
  logger,
  types/buffer_manager_types,
  types/bookmark_manager_types,
  types/backup_manager_types,
  types/recovery_manager_types,
  types/diff_viewer_types,
  types/config_mode_types,
  types/references_viewer_types,
  types/documentsymbol_viewer_types,
  types/callhierarchy_viewer_types,
  types/hover_popup_types,
  types/notification_popup_types,
  primitives,
  types/syntax_checker_types,
  types/recent_file_mode_types,
  types/git_cache_types,
  types/key_combo_types,
  types/background_process_types,
  types/picker_types,
  picker/[matching, preview_matches],
  types/redraw_types,
  config,
  config_sources,
  jump_list

when not defined(moe.embedded):
  import types/terminal_mode_types
  from terminal/ansi_parser import snapshotLen

from lsp/protocol/types import SemanticTokensLegend
from command_line/range_parser import ExLineRange
from cursor_util import clampCursorToLastChar, adjustCursorAfterInsertExit
from unicode_utils import charLen

export
  buffer.LineMarkerKind, registers_types, command_completion_types, filer_types,
  filetree_types, log_viewer_types, help_viewer_types, buffer_manager_types,
  bookmark_manager_types, backup_manager_types, recovery_manager_types,
  diff_viewer_types, config_mode_types, references_viewer_types,
  documentsymbol_viewer_types, callhierarchy_viewer_types, hover_popup_types,
  notification_popup_types, primitives, syntax_checker_types, recent_file_mode_types,
  key_combo_types, picker_types, redraw_types, config.BracketSplitMode, jump_list

when not defined(moe.embedded):
  export terminal_mode_types

type
  SidebarItem* = object ## Single cell in the sidebar
    text*: string ## Display text (e.g., "+", "~", ">>")
    kind*: Option[LineMarkerKind] ## none = empty cell
    style*: Style ## Rendering style

  Sidebar* = object
    ## Sidebar displayed on the left side of editor window
    ## Used for git diff, syntax errors, etc.
    width*: int ## Width of sidebar in characters
    buffer*: seq[seq[SidebarItem]] ## Per-line sidebar content [y][x]

  ViewPort* = ref object
    topLine*: int
    topWrapOffset*: int
      ## Leading wrap segments of `topLine` skipped (wrap mode only, else 0).
    detachedFromCursor*: bool
      ## True while pointer scrolling controls the viewport independently of
      ## the logical cursor. Cursor or programmatic viewport movement clears it.
    cursorLeftBehind*: bool
      ## Pointer scrolling left the cursor where it was, maybe out of view.
      ## Unlike `detachedFromCursor`, which a key clears before it runs, this
      ## stays until the viewport is scrolled to the cursor.
    leftCell*: int
      ## Cells of every line scrolled off the left, counted from the line
      ## start (Vim's w_leftcol). 0 with line wrap.
    width*: int
    height*: int
    x*: int # Screen position X
    y*: int # Screen position Y
    halfPage: tuple[rows, height: int]
      ## The rows a count gave Ctrl-D/Ctrl-U (Vim's 'scroll') and the height
      ## then. Read through `halfPageRows`.

  ViewState* = tuple[topLine, topWrapOffset, leftCell: int]
    ## What a viewport shows, saved to put back later (Vim's viewstate_T).

  ScrollAnimation* = object
    ## A page scroll shown on its way: the cursor goes to the window's edge
    ## the scroll goes to, then stays on it while the window scrolls to where
    ## the scroll put its top. When the top stays, the cursor goes to where the
    ## scroll put it. Launched so that friction and air drag stop it there.
    ## Holds the window and the buffer only while active, so they can go once
    ## closed.
    active*: bool
    window*: EditorWindow # Whose cursor goes along
    viewport*: ViewPort
    buffer*: TextBuffer
    version*: int # The buffer's content version as the scroll began
    forward*: bool # The top goes down
    target*: tuple[line, offset: int] # Where the top ends
    shown*: tuple[line, offset: int] # Where the top is now
    topRows*: int # Rows from where the top began to `target`
    topWalked*: int # Rows the top has gone
    cursor*: BufferPosition # Where the cursor ends
    cursorStart*: BufferPosition # Where the cursor was
    edge*: tuple[line, offset: int] # Where the cursor goes before the top moves
    cursorRows*: int # Rows the cursor goes to `edge`
    cursorForward*: bool # The cursor goes down
    cursorSpot*: tuple[line, offset: int] # The row the cursor is on now
    cursorWalked*: int # Rows the cursor has gone
    shownCursor*: BufferPosition # Where the cursor is now
    height*: int # Rows of text the window shows
    speed*, friction*, airDrag*: float # Rows a second, and how they slow
    duration*: float # Seconds until it stops
    elapsed*: float # Seconds of the way shown
    lastFrame*: MonoTime

  WindowDisplayState* = object
    ## Editor-wide window/buffer display & redraw bookkeeping.
    viewportReservedLines*: int = -1
      ## Reserved rows outside text area. `-1` is unset; `0` is valid. Use `motionReservedLines`.
    scrollAnimation*: ScrollAnimation # Current scroll animation state

  CursorPosition* = object
    x*: int
    y*: int

  CellSpot* = object
    ## Where a character of a line is drawn: its row of the wrapped line (0
    ## without wrap) and the first and last cell it covers, counted from the
    ## row start. Past the end, the one cell after the text.
    row*, first*, last*: int
    tab*: bool

  CellSpotKey* = object ## What a `CellSpot` depends on.
    bufferId*: BufferId
    contentVersion*, line*, column*, maxWidth*, tabStop*: int
    lineWrap*: bool

  WrapCountCache* = ref object
    ## Per-window memoization of `calculateWrapCount` results. Bumping
    ## `currentGen` on any key-field mismatch gives O(1) invalidation —
    ## an entry is fresh iff `gens[line] == currentGen`. Also the `CellSpot`
    ## last asked for, under its own key.
    counts*: seq[int]
    gens*: seq[int]
    currentGen*: int
    bufferId*: BufferId
    bufferContentVersion*: int
    viewportWidth*: int
    tabStop*: int
    spotKey*: Option[CellSpotKey]
    spot*: CellSpot

  ModeState* = object
    ## Per-window mode-specific state, replacing the previous bundle of
    ## `Option[XxxState]` fields on `EditorWindow`. At most one mode owns the
    ## window at a time, so a tagged union enforces the exclusivity that was
    ## previously a convention.
    case kind*: ModeStateKind
    of mskNone: discard
    of mskFiler: filer*: FilerState
    of mskFileTree: fileTree*: FileTreeState
    of mskLogViewer: logViewer*: LogViewerState
    of mskHelp: help*: HelpViewerState
    of mskBufferManager: bufferManager*: BufferManagerState
    of mskBookmarkManager: bookmarkManager*: BookmarkManagerState
    of mskBackupManager: backupManager*: BackupManagerState
    of mskRecoveryManager: recoveryManager*: RecoveryManagerState
    of mskDiffViewer:
      diffViewer*: DiffViewerState
      diffReturn*: BackupManagerState
        ## The backup manager the diff was opened from, resumed on quit. Held
        ## here so tearing down the window's state drops it too.
      diffReturnCursor*: BufferPosition ## The cursor in it
    of mskDebug: discard
    of mskConfig: config*: ConfigModeState
    of mskReferences: references*: ReferencesViewerState
    of mskDocumentSymbol: documentSymbol*: DocumentSymbolViewerState
    of mskCallHierarchy: callHierarchy*: CallHierarchyViewerState
    of mskRecentFile: recentFile*: RecentFileModeState
    of mskTerminal:
      when defined(moe.embedded):
        discard
      else:
        terminal*: TerminalState

  ViewerPlacement* = enum
    ## Where a viewer's listing goes or a jump lands: the active window, or a
    ## new split of it. A viewer covers the window's tab either way, and closes
    ## its split on exit.
    vpInPlace ## Covered the active window
    vpVSplit
    vpHSplit

  ViewerEntry* = object
    ## What a viewer entry has to undo on exit. `kind` makes the record
    ## self-identifying so an unrelated teardown cannot consume it.
    kind*: ModeStateKind
    placement*: ViewerPlacement
    returnMode*: EditorMode
    returnState*: ModeState
      ## `returnMode`'s variant (a Terminal session, a FileTree), taken with it
      ## so the two resume as one unit. The view is derived from it and the
      ## tab on exit, so no buffer the viewer covered is kept here.
    returnTab*: BufferId
      ## The tab the viewer covered. What it covered resumes only while the
      ## window is still on it.
    originCursor*: BufferPosition
    originTopLine*: int
    originTopWrapOffset*: int
    originLeftCell*: int
    listing*: BufferId
      ## What the window's jumps in the viewer go by: the view it opened with,
      ## kept as the view is redrawn, as Vim's buffer number through a rewrite.

  EditorWindow* = ref object
    ## Represents a split window with its own buffer and viewport
    viewBuffer*: TextBuffer
      # What the window draws; a mode may swap in an unregistered view
      # (Terminal-Normal snapshot, Filer listing). Read it as `win.buffer`.
    tabBufferId*: BufferId
      # The tab the window is parked on. Changes on a tab switch only.
    alternateBufferId*: BufferId
      # The tab the window was on before, or the file `:split file` or a picker's
      # split opened from it, as Vim's w_alt_fnum: what `:b #` goes to. A split
      # starts from the alternate or the tab of the window split. Unassigned when
      # there is none; may name a deleted buffer.
    leftTabs*: seq[BufferId]
      # The tabs the window left, the last one first: what `:tgterm` goes by. A
      # split starts with its origin's, terminals aside. May name deleted
      # buffers.
    jumps*: JumpListState
      # The window's own Ctrl-o / Ctrl-i list, as Vim's w_jumplist: a split
      # starts with a copy of its origin's.
    viewport*: ViewPort
    cursor*: BufferPosition # Window-local cursor position
    visualAnchor*: BufferPosition
      # Where the window's Visual selection started; the cursor is its other end.
    holdLastVisual: bool
      # Set from `saveLastVisualAhead` to `settleLastVisual`. The area was saved
      # for `gv` before the edit moved it, so leaving Visual keeps it.
    insertStart*: InsertStart
      # Where the window's Insert typing starts, from the cursor on entering Insert.
    mode*: EditorMode
      # Current mode for this window. Enter a Visual mode through `setMode`,
      # which puts the anchor on the cursor.
    previousMode*: EditorMode # Previous mode for ESC handling
    curswant: WantedColumn # Read through `wanted` and `preferredColumn`
    wantedColumnSince: WindowSpot
      # Where the window stood when its command began or it last kept a column.
    keptAfterIndent: Option[WindowSpot]
      # Where leaving Insert took the auto-indent off under the cursor and kept
      # the column after it, for parking the cursor to leave alone.
    shownOnTab: Option[ShownOnTab]
      # The cell a cursor on a tab showed on as a command began.
    aimedShown: Option[AimedShown]
      # How the cursor showed as the first command since the column vertical
      # moves want was dropped began. Read through `aimsAtTabEnd` and
      # `aimInFold`.
    placedOnInsertExit: Option[WindowSpot]
      # Where leaving Insert put the cursor itself, for the step back to leave
      # alone.
    screenCursor*: CursorPosition # Screen cursor position (x/y)
    modeState*: ModeState # Per-window mode-specific state (variant)
    viewerEntry*: Option[ViewerEntry]
      # Set by enterViewerMode, consumed by leaveViewerMode.
    fixedWidth*: Option[int] # Fixed width for sidebar windows (skips equalize)
    wrapCountCache*: WrapCountCache

  WindowSpot = object
    cursor: BufferPosition
    buffer: TextBuffer
    version: int

  ShownOnTab = object
    spot: WindowSpot
    view: WindowView
    tabEnd: bool # On the tab's last cell, else its first

  AimedShown = object
    cursor: BufferPosition
    buffer: TextBuffer
    tabEnd: bool # On a tab's last cell, else its first
    foldCell: Option[int] # In a closed fold, the window's left cell

  WindowView = object
    ## What a window shows and how: Vim works out again the cell a cursor on a
    ## tab shows on when any of it changes.
    topLine, topWrapOffset, leftCell, width, height: int
    typing: bool # In Insert or Replace

  SearchSpec* = object
    ## One executed search: the pattern and the options it ran with. n/N, gn,
    ## an empty `/` and the highlighter all replay this value, so they cannot
    ## disagree about what counts as a match.
    pattern*: string
    noSmartcase*: bool
      # Vim's no_scs: * and # leave 'smartcase' out, and so does n after them
    direction*: SearchDirection # The way it went, which n goes too

  PromptWait* = enum
    ## What the prompt's next key is read as instead of being run.
    pwNone
    pwRegister # After Ctrl-R: a register, or Ctrl-R for pwRegisterLiterally
    pwRegisterLiterally # After Ctrl-R Ctrl-R: a register
    pwLiteral # After Ctrl-V: a key as it is, or a character's code

  LiteralCode* = object ## What Ctrl-V has read of a code, as Vim's get_literal.
    hex*, octal*: bool
    unicodeDigits*: int # 4 after `u`, 8 after `U`, else 0
    value*: int
    digits*: int

  PromptLine* = object
    ## The line typed at the `:`, `/` or `?` prompt, or at the LSP rename's,
    ## as Vim's ccline. One prompt is open at a time, so they share it.
    text*: string # Without the prompt's own `:`, `/` or `?`
    cursor*: int # Character index into text
    entry*: Option[int]
      # The history entry the line came from (0 is the newest), as Vim's
      # hiscnt: an edit keeps it, so Up and Down go on from there.
    lookfor*: Option[string]
      # What Up and Down look for: the text before the cursor when they began.
      # Any other key but Left and Right drops it.
    wait*: PromptWait
    literal*: LiteralCode
    wordAt*: Option[BufferPosition]
      # Where Ctrl-R Ctrl-W reads while 'incsearch' shows a match or `:s` a
      # preview, as neither leaves the cursor where Vim's stays.
    typed*: bool
      # A key was typed at it, as Vim's some_key_typed: not when a mapping or
      # a register ran it to the end. The `:` line and a picker also count
      # the editor waiting for a key, and are the prompts that read it, to go
      # into the history.

  SearchState* = object ## Search-related state grouped together for better organization
    last*: SearchSpec # Last executed search, replayed by n/N and an empty `/`
    direction*: SearchDirection
      # The way the search being typed goes (/ or ?). Leaving the prompt keeps
      # the last search's own.
    history*: seq[string] # Search history (most recent first)
    startPos*: BufferPosition # Cursor position when search mode started (for incsearch)
    startView*: Option[ViewState]
      # What the window showed then, put back before each incsearch match
    count*: int # The count typed before / or ?: which match the search goes to
    countGiven*: bool # Whether one was typed, before a waiting operator too
    # Search behavior settings
    ignorecase*: bool # Ignore case in search patterns
    smartcase*: bool # Override ignorecase if pattern contains uppercase
    incsearch*: bool # Show search matches as you type
    hlsearch*: bool # Highlight all search matches in the buffer
    hlsearchTempDisabled*: bool # Matches hidden until the next search (:nohlsearch)

  CommandState* = object ## Command mode (ex-mode) state grouped together
    history*: seq[string] # Command history (most recent first)
    lastRun*: string
      # The last line run this session, as Vim's last_cmdline: what `":` and `@:`
      # take, not the history read from disk

  MacroRecording* = object ## One `q<reg>...q` session
    register*: char # Register (a-z) being recorded to
    keys*: seq[string] # Typed keys so far
    fetched*: int
      ## How many of `keys` the last read took, as Vim's last_recorded_len:
      ## the key that stops the session drops them.
    fetchGoesOn*: bool
      ## The last read only put a mapping in place of the keys it took, so
      ## the next one goes on with it, as Vim's vgetc loops over mappings.

  MacroState* = object ## Macro recording and playback state grouped together
    recording*: Option[MacroRecording]
    registers*: Table[char, seq[string]] # Saved macros by register
    lastRegister*: Option[char] # Last executed macro register for @@
    playbackDepth*: int # Current macro recursion depth
    executingDepth*: int # Registers (`@x`) being run, like Vim's reg_executing

  LastFindChar* = object
    ## Last f/F/t/T motion, replayed by ; (same direction) and , (reversed)
    motion*: Motion # FindChar / FindCharBackward / TillChar / TillCharBackward
    targetChar*: string

  EditState* = object ## Edit operation state grouped together
    lastEditCommand*: Option[LastEditCommand] # Last change command for . (repeat)
    insertRecord*: InsertRecord # What `.` repeats for lecInsert
    changeBefore*: tuple[command: Option[LastEditCommand], record: InsertRecord]
      # What `.` repeated before the Insert record started, which Ctrl-o reads
    lastInserted*: Option[seq[TypedInput]]
      # What Ctrl-A and Ctrl-@ type again, none before any insert
    replaceTyped*: Option[seq[TypedInput]]
      # What Replace typed since it began or the cursor last moved, none after
    typing*: InsertTyping # The recorder of the Insert session under way
    lastFindChar*: Option[LastFindChar] # Last f/F/t/T for ; and , repeat
    replaceHistory*: seq[ReplaceHistoryEntry] # Replace mode undo history
    visualBlockInsertContext*: Option[VisualBlockInsertContext]
      # Context for visual block insert/append/change replication
    autoIndentedLine*: Option[AutoIndentedLine]
    reindentedWord*: Option[ReindentedWord]

  PendingSemanticTokensRequest* = object
    ## Semantic-tokens-specific extras (legend, viewport, range) captured at
    ## request-send time. The generic stale-guard snapshot (request-id,
    ## file-path, change-seq, content-version) lives in
    ## `LspCacheState.pending[lrfSemanticTokens]` as of Phase D.
    rangeFirst*: int
    rangeLast*: int
      # Inclusive row bounds of a range-scoped request. Both `-1` for a
      # full-document request. Bound the overlay row-set the response is
      # authoritative over; rows outside are preserved from prior responses.
    legend*: SemanticTokensLegend
      # Legend snapshot at request-send time. A dynamic
      # `client/registerCapability` between send and receive would leave the
      # response's tokenType indices pointing at THIS legend, not the
      # current one -- rejecting on mismatch avoids decoding against the
      # wrong table.
    viewportTopLine*: int
    viewportBottomLine*: int
      # Viewport at request-send time. Stamped into `semanticTokensCache`
      # instead of the response-time viewport so a scroll in flight does
      # not falsely validate the current viewport against tokens computed
      # for the prior viewport. `-1` when no pending.

  LspRequestFeature* = enum
    ## All LSP request kinds.
    lrfHover
    lrfSignatureHelp
    lrfCompletion
    lrfCompletionResolve
    lrfSelectionRange
    lrfDocumentSymbol
    lrfDocumentLink
    lrfDocumentLinkResolve
    lrfDefinition
    lrfDeclaration
    lrfReferences
    lrfTypeDefinition
    lrfImplementation
    lrfCodeLens
    lrfInlayHint
    lrfDocumentHighlight
    lrfSemanticTokens
    lrfCallHierarchyPrepareIncoming
    lrfCallHierarchyPrepareOutgoing
    lrfCallHierarchyIncoming
    lrfCallHierarchyOutgoing
    lrfFormatting
    lrfRename
    lrfFoldingRange
    lrfCodeLensResolve
    lrfExecuteCommand

  LspRequestContext* = object ## Snapshot of the world at request-send time.
    requestId*: int
    feature*: LspRequestFeature
    bufferId*: BufferId
    contentVersion*: int
    path*: string
    generation*: int
    cursorLine*: int # -1 = not cursor-anchored
    cursorCol*: int # -1 = not cursor-anchored
    validModes*: set[EditorMode] # empty = any mode
    isItemDriven*: bool
      # Item-driven requests target an LSP item (e.g. CallHierarchyItem) rather
      # than the active buffer's cursor. classifyResponse skips the
      # buffer/version guard for these; the caller supplies its own guard.
    ignoreContentVersion*: bool
      # Skip the contentVersion drift check; for features whose response
      # stays meaningful across in-flight edits (e.g. signature help).
    blockedByOverlay*: bool
      # Applying the response takes over the screen (popup, mode switch, jump),
      # so an open overlay (Command/Search/Rename) must drop it. False for
      # background caches, which only feed the buffer painted under the overlay.
    viewerWindow*: EditorWindow
      # The viewer window a request sent from inside a viewer answers; nil for
      # one sent from a text window.

  LspResponseState* = enum
    lrsFresh # buffer/version/mode all match
    lrsStale # contentVersion drifted since send
    lrsGone # bufferId no longer exists
    lrsHijack # mode outside validModes, or a listing would be covered
    lrsOverlay # an overlay owns the screen and would be painted over

  LspCacheState* = object ## LSP cache and picker state grouped together
    codeLensCache*: CodeLensCache # Cached CodeLens items for current buffer
    codeLensPicker*: CodeLensPicker # CodeLens selection UI state
    documentHighlightCache*: DocumentHighlightCache # Cached document highlights
    semanticTokensCache*: SemanticTokensCache # Semantic tokens cache state
    hoverPopup*: HoverPopupManager # Hover popup manager
    locations*: Option[LspLocationsResult]
      # LSP locations for references/definitions picker
    codeLensPoll*: DebouncedLspPoll
      # Debounce / backoff / request-time snapshot for `textDocument/codeLens`.
    documentHighlightPoll*: DebouncedLspPoll
      # Debounce / backoff / request-time snapshot for `textDocument/documentHighlight`.
    semanticTokensPoll*: DebouncedLspPoll
      # Debounce / backoff / request-time snapshot for `textDocument/semanticTokens`.
    semanticTokensPendingExtras*: PendingSemanticTokensRequest
      # Semantic-tokens-specific extras (legend, viewport, range) that the
      # generic `DebouncedLspPoll` does not model.
    inlayHintPoll*: DebouncedLspPoll
      # Debounce / backoff / request-time snapshot for `textDocument/inlayHint`.
    inlayHintCache*: InlayHintCache # Cached inlay hints for current viewport
    signatureHelpPoll*: DebouncedLspPoll
      # Debounce / backoff / request-target snapshot for auto signature help.
    autoHoverPoll*: DebouncedLspPoll
      # Debounce / cursor snapshot for the diagnostic auto-hover popup. The
      # interval is pulled from config on every check (Lsp.Diagnostics
      # autoHoverDelay) and no request is sent, so the backoff never engages.
    # Selection range expansion chain (innermost -> outermost), rune indexes.
    # Lets repeated Ctrl-s walk the parent chain without re-querying the server.
    selectionRangeChain*: seq[tuple[first, last: BufferPosition]]
    selectionRangeIndex*: int # Current level in the chain (0 = innermost)
    # Consolidated stale-guard registry; migrated to per-feature entries as
    # each feature moves off the pending* fields above.
    pending*: Table[LspRequestFeature, LspRequestContext]
    featureGeneration*: array[LspRequestFeature, int]

  RenameState* = object ## State for LSP rename mode
    cursorLine*: int # Line where rename was initiated
    cursorColumn*: int # Column where rename was initiated
    originalWord*: string # Original word being renamed

  PickerSession* = ref object
    ## An open picker, or the last one closed. The query is the prompt's line
    ## while it is open, and `query` once it closed.
    title*: string
    items*: PickerItems
    message*: string ## What went wrong getting the items
    selected*: Option[int]
      ## The item the selection was moved to; none while it follows the best
    topIndex*: int
    origin*: EditorWindow ## The window it is open over; nil once it closed
    matches*: PickerMatches
    asked*: PickerAsked
    matchState*: PickerMatchState ## Made with the first query asked for
    matchFailures*: seq[string] ## Matching failures not told yet
    matchFailureTold*: bool ## One was told: the next go to the message log only
    query*: string
    previews*: bool ## Whether its items have something to preview
    preview*: PickerPreview
    normal*: bool ## The query is in Normal mode, not Insert
    pendingKeys*: string ## A Normal mode `d`, `c` or `g` waiting for the next key
    root*: string ## The directory the files are listed under or searched
    order*: PickerOrder ## How items that match alike are ordered
    run*: PickerRun
      ## The listing the items came from, kept once it ended; nil for a source
      ## listed at once, and for a live search with no hits or end to show yet
    live*: PickerLive ## A search typed at the prompt; nil for another source

  CallHierarchyRequestKind* = enum
    chrkNone
    chrkPrepareIncoming # Preparing for incoming calls
    chrkPrepareOutgoing # Preparing for outgoing calls
    chrkIncomingCalls # Getting incoming calls
    chrkOutgoingCalls # Getting outgoing calls

  LspLocationRequestKind* = enum
    lrkNone
    lrkDefinition
    lrkDeclaration
    lrkReferences
    lrkTypeDefinition
    lrkImplementation

  TimingState* = object ## Timing and debounce state grouped together
    gitDiffUpdateInterval*: int64
      # Minimum milliseconds between git diff refresh cycles. Consumed by
      # EditorState.git via setGitDiffRefreshInterval.
    highlightFrameMs*: int64 = 14
      # Milliseconds from the start of a frame, the work before the highlight
      # included, until which the active buffer's highlight may go on: most
      # of the 16.7 between frames at 60 fps. Not a cap on the frame: the
      # other buffers' highlight, the layout and the draw come after it.
    highlightInputFrameMs*: int64 = 8
      # The same for a frame after input, at most `highlightFrameMs`, so what
      # the input did shows sooner.
    lastFrameStart*: MonoTime
      # When the last `updateForFrame` began; input after it waits for a frame.
    lastConflictScan*: MonoTime # Timestamp of last conflict marker scan
    conflictScanInterval*: int64 # Minimum milliseconds between conflict scans
    lastAutoSave*: MonoTime # Timestamp of last auto save
    autoSaveAfterPreview*: bool
      # A `:s` preview held back the last auto save; due again once it ends.
    lastAutoBackup*: MonoTime # Timestamp of last auto backup
    lastInputTime*: MonoTime # Timestamp of last user input (for idle detection)
    lastFileModCheck*: MonoTime # Timestamp of last file modification check
    fileModCheckInterval*: int64
      # Minimum milliseconds between file mod checks (default: 1000)
    lastConfigCheck*: MonoTime # Timestamp of last config file modification check
    configSources*: ConfigSources # The config files the config in use was read from
    undoDirInUse*: Option[string]
      # Where the undofiles of the open buffers were looked for, none while off
    configCheckInterval*: int64
      # Minimum milliseconds between config mod checks (default: 2000)
    lastDebugUpdate*: MonoTime # Timestamp of last debug buffer update
    debugListedInFocus*: bool # Whether a debug viewer had the focus at that update
    debugUpdateInterval*: int64
      # Minimum milliseconds between debug buffer updates (default: 500)
    lastLspCleanup*: MonoTime # Timestamp of last LSP timed-out request cleanup
    lspCleanupInterval*: int64
      # Minimum milliseconds between LSP timed-out request cleanups (default: 1000)

  Motion* = enum
    Left
    Right
    Backspace
      # <BS> in Normal/Visual, like Left but wraps to the previous line (Vim 'whichwrap' b)
    Up
    Down
    Home
    FirstNonBlank # ^ - move to first non-whitespace character
    LinewiseFirstNonBlank # _ - count-1 lines down, to the first non-blank (linewise)
    LastNonBlank # g_ - move to last non-whitespace character
    End
    FirstLine
    LastLine
    FindChar
    FindCharBackward
    TillChar
    TillCharBackward
    RepeatFind # ; - repeat last f/F/t/T
    RepeatFindReverse # , - repeat last f/F/t/T in the opposite direction
    WordForward # w - move to start of next word
    WordBackward # b - move to start of previous word
    WordEnd # e - move to end of next word
    WordEndBackward # ge - move to end of previous word
    WideWordForward # W - move to start of next WORD (blank-separated)
    WideWordBackward # B - move to start of previous WORD
    WideWordEnd # E - move to end of next WORD
    WideWordEndBackward # gE - move to end of previous WORD
    ScreenLineDown # gj - move down a screen line (a row of a wrapped line)
    ScreenLineUp # gk - move up a screen line
    ParagraphForward # } - move to next paragraph (next blank line)
    ParagraphBackward # { - move to previous paragraph (previous blank line)
    ViewportHigh # H - move to top of viewport
    ViewportMiddle # M - move to middle of viewport
    ViewportLow # L - move to bottom of viewport
    NextLineFirstNonBlank # Enter/+ - move to next line's first non-whitespace character
    PreviousLineFirstNonBlank
      # - - move to previous line's first non-whitespace character
    MatchBracket # % - move to matching bracket
    ScreenColumn # | - move to screen column (Vim's nv_pipe)

  TypedCommandKind* = enum
    MovementCommand
    OperatorCommand
    SimpleCommand

  TypedCommand* = object
    case kind*: TypedCommandKind
    of MovementCommand:
      motion*: Motion
      count*: int
    of OperatorCommand:
      operator*: string # Keep as string for now
      target*: string # Keep as string for now
    of SimpleCommand:
      command*: string # Keep as string for now

  OperatorType* = enum
    ## Types of operators that can be combined with motions
    OpDelete # d - delete
    OpChange # c - change (delete and enter insert mode)
    OpYank # y - yank (copy)
    OpIndent # > - indent
    OpOutdent # < - outdent
    OpSwapCase # g~ - toggle case
    OpLowerCase # gu - lowercase
    OpUpperCase # gU - uppercase

  OperatorRange* = object ## Range affected by an operator
    start*: BufferPosition
    endPos*: BufferPosition
    isLinewise*: bool # Whether the operation affects entire lines
    isEmpty*: bool # No-op range (e.g. inner of an empty tag): delete/yank affect nothing
    useRegOne*: bool # A delete goes to "1 even within a line (Vim's use_reg_one)

  PendingOperator* = object
    ## Represents an operator waiting for a motion or text object
    operatorType*: OperatorType
    operatorCount*: int # Count before operator (2d3w の "2")
    countGiven*: bool # A count was typed before the operator (`3dG`)
    startPos*: BufferPosition # Position where operator was invoked
    register*: Option[char] # Register named by `"x` before the operator
    topLine*: int # The viewport's top line then, which the change puts back
    typedKeys*: string # The keys that gave the operator, as shown (`"a2y`)

  TextObjectKind* = enum
    ## Types of text objects
    toWord # w - word
    toWideWord # W - WORD (space-separated)
    toSentence # s - sentence
    toParagraph # p - paragraph
    toQuotedDouble # " - double quoted string
    toQuotedSingle # ' - single quoted string
    toQuotedBacktick # ` - backtick quoted string
    toParenthesis # ( or ) - parentheses
    toBracket # [ or ] - square brackets
    toBrace # { or } - curly braces
    toAngleBracket # < or > - angle brackets
    toTag # t - HTML/XML tag

  TextObjectModifier* = enum
    ## Modifiers for text objects
    tomInner # i - inner (excludes delimiters)
    tomAround # a - around (includes delimiters)

  TextObjectRange* = object ## Range of a text object
    start*: BufferPosition
    endPos*: BufferPosition
    isLinewise*: bool # Whether this is a linewise text object
    isEmpty*: bool
      # Empty object (e.g. inner of <a></a>): operators are no-ops, but `cit` still inserts
    exclusive*: bool
      ## `endPos` is where the object stops, not its last character: an
      ## operator takes the text before it by the `:h exclusive` rules (an
      ## inner block whose closing bracket starts its line)

  PendingTextObject* = object
    ## Represents a text object selection waiting for the object type
    modifier*: TextObjectModifier # i or a
    count*: int # Count typed on the modifier (`d2iw`), 1 if none
    countGiven*: bool
    typedKeys*: string # The keys that gave the modifier, as shown (`2i`)

  OperandKind* = enum
    odMotion ## A cursor motion, f/F/t/T with their character
    odMark ## ' or ` to a named mark
    odCommand ## A registered command that finds a place (n, *, gn)
    odSearch ## / or ? with the pattern typed after it (`d/foo`)
    odTextObject
    odLines ## The operator's own key again, over lines (`dd`, `3>>`)
    odClick ## A cell of the window's text, clicked with the mouse

  Operand* = object ## What a waiting operator acts over, kept so `.` finds it again
    count*: int ## The operator's and the motion's counts multiplied (`2d3w`: 6)
    countGiven*: bool
      ## Either was typed (`dG` goes to the last line, `1dG` to the first)
    case kind*: OperandKind
    of odMotion:
      motion*: Motion
      targetChar*: string
    of odMark:
      markName*: char
      markLinewise*: bool
    of odCommand:
      commandId*: string
    of odSearch:
      searchText*: string ## As typed: an empty one repeats the last search
      searchDirection*: SearchDirection
    of odTextObject:
      textObjectModifier*: TextObjectModifier
      textObjectKind*: TextObjectKind
    of odLines:
      discard
    of odClick:
      clickRow*, clickCell*: int ## Counted from the text area's top left

  AutoIndentedLine* = object ## A line Insert mode indented by itself
    line*: int
    version*: int
      # contentVersion once the indent went in: while it holds, nothing was
      # typed there. Enter takes the indent off, and so do Escape and a move
      # unless text Enter carried down follows it

  ReindentedWord* = object ## A block word that moved its line's indent
    buffer*: BufferId
    version*: int # contentVersion once the indent moved: nothing typed since
    cursor*: BufferPosition # Right after the word
    indent*: string # Before it moved, for a word typed on past it

  InsertEntryKind* = enum
    ## The command a change entered Insert mode with, which `.` runs again
    ieInsert # i, and the plain insert a move before typing starts
    ieAppend # a
    ieAppendEnd # A
    ieInsertNonBlank # I
    ieOpenBelow # o
    ieOpenAbove # O
    ieSubstitute # s
    ieChange # c{motion}, cc and S, and C as c$
    ieVisualChange # Visual c
    ieVisualInsert # Visual-block I
    ieVisualAppend # Visual-block A

  VisualShape* = object
    ## The size of a Visual area an operator acted on, which `.` selects again
    ## from the cursor, as Vim's redo_VIsual.
    kind*: VisualSelectionKind
    lines*: int
    cells*: int
      ## Charwise on one line and blockwise: the width in screen cells.
      ## Charwise over lines: the cell the last line ends on.
    toLineEnd*: bool ## Selected with `$`: to each line's end (Vim's MAXCOL)

  InsertEntry* = object
    case kind*: InsertEntryKind
    of ieChange:
      operand*: Operand
    of ieVisualChange, ieVisualInsert, ieVisualAppend:
      shape*: VisualShape
    else:
      discard

  InsertRecord* = object
    ## The Insert-mode change `.` repeats: the entry command, its count and
    ## what was typed.
    entry*: InsertEntry
    count*: int
    typed*: seq[TypedInput]

  InsertTyping* = object ## The recorder of the Insert session under way
    open*: bool # What is typed now goes on `insertRecord`
    repeatsLeft*: int # Times Escape types the record again ([count]i)
    repeating*: bool # Those repeats run, and their keys are not typing
    linesBelow*: int # Lines below where typing started, which it leaves as they are
    lastCursor*: BufferPosition # Where the last key left the cursor
    lastVersion*: int # and the buffer's contentVersion

  InsertStart* = object
    ## Where the text typed in Insert starts, which Ctrl-W and Ctrl-U stop at
    ## once: Vim's Insstart and Insstart_orig.
    at*: BufferPosition # Where typing began, again after each cursor move
    stop*: BufferPosition # Where Ctrl-W and Ctrl-U stop, `at` unless kept
    keepStop*: bool # A move right after a change keeps `stop` where it is
    moved*: bool # The cursor moved since the last change (Vim's arrow_used)
    changed*: bool # Insert changed the text (Vim's !ins_need_undo)

  ParkedTyping* = object ## Insert or Replace waiting for a window to go on in
    mode*: EditorMode
    insertStart*: InsertStart # Where the text typed before the wait starts
    window*: EditorWindow # Where it was typed; nil when nothing was

  InsertResumeStage* = enum
    irNone # Nothing to resume
    irWaiting # Set by Ctrl-o; the command it waits for has not started
    irArmed # That command has started; Insert resumes once it is done

  InsertResume* = object
    ## Insert or Replace to resume after the Normal command Ctrl-o runs, or the
    ## Visual one on a mouse selection (Vim's restart_edit).
    stage*: InsertResumeStage
    mode*: EditorMode ## Insert or Replace, unless nothing resumes
    lineEnd*: Option[int] ## Line Ctrl-o was typed past the end of (Vim's ins_at_eol)
    inChange*: bool
      ## Ctrl-o came while the Insert change was still being typed, so `.`
      ## repeats the change before it
    left*: EditorWindow ## The window the focus left during the wait, if any

  VisualOperator* = enum ## A Visual operator `.` acts with again
    voDelete
    voIndent
    voDedent
    voLowerCase
    voUpperCase
    voToggleCase
    voJoin
    voIncrement # Ctrl-A
    voDecrement # Ctrl-X
    voIncrementProgressive # g Ctrl-A
    voDecrementProgressive # g Ctrl-X

  LastEditCommandKind* = enum
    ## Types of repeatable edit commands
    lecOperatorMotion # Operator + motion (e.g., dw, d2w, dd, >>)
    lecInsert # A change made in Insert mode, kept in EditState.insertRecord
    lecReplaceChar # Character replacement with r command
    lecVisualReplace # Visual-mode replace (r) with recorded selection shape
    lecVisualOperator # A Visual operator other than c and r (d, >, ~, J)
    lecDeleteChar # Character deletion with x/X
    lecPaste # Paste operation (p/P/gp/gP)
    lecToggleCase # Toggle case with ~
    lecJoinLines # Join lines with J
    lecAddToNumber # Ctrl-A / Ctrl-X at the cursor

  LastEditCommand* = object
    ## Represents the last change command that can be repeated with "."
    register*: Option[char] ## Register named by `"x` for the change
    case kind*: LastEditCommandKind
    of lecOperatorMotion:
      operator*: OperatorType # d, c, y, >, <, g~, gu, gU
      operand*: Operand
    of lecInsert:
      discard
    of lecReplaceChar:
      replaceChar*: string # Character used for replacement
      replaceCount*: int # Number of characters to replace
    of lecVisualReplace:
      visualReplaceChar*: string # Replacement character
      visualReplaceShape*: VisualShape
    of lecVisualOperator:
      visualOperator*: VisualOperator
      visualShape*: VisualShape
      visualCount*: int # Shiftwidths for > and <, the amount for Ctrl-A and Ctrl-X
    of lecDeleteChar:
      deleteCount*: int # Number of characters to delete
      deleteForward*: bool # true for x, false for X
    of lecPaste:
      pasteCount*: int # Number of times to paste
      pasteBefore*: bool # true for P/gP (before), false for p/gp (after)
      pasteCursorAfter*: bool # true for gp/gP
    of lecToggleCase:
      toggleCaseCount*: int # Number of characters to toggle
    of lecJoinLines:
      joinLinesCount*: int # Number of lines to join
    of lecAddToNumber:
      addDelta*: int # Added to the number: count times the amount, with its sign

  VisualSelection* = object
    ## A window's Visual selection, derived from its anchor, cursor and mode.
    start*: BufferPosition # Anchor
    current*: BufferPosition # Cursor
    active*: bool # False outside the Visual modes
    kind*: VisualSelectionKind # Follows the Visual mode
    extendsToLineEnd*: bool
      ## The end follows the line's end, as in Vim after `$` (curswant ==
      ## MAXCOL): each line's for a block.

  BlockArea* = object
    ## The screen cells a Visual block covers on each of its lines, inclusive,
    ## as Vim's oap->start_vcol and end_vcol.
    firstLine*, lastLine*: int
    startCell*, endCell*: int
    toLineEnd*: bool ## After `<C-v>$`, where `endCell` ends the widest line.
    topLeft*: BufferPosition
      ## The first line's character at `startCell`, or its end on a shorter
      ## line (Vim's oap->start).

  YankHighlight* = object ## A yank shown lit until its time is over.
    window*: EditorWindow ## The window it was made in
    buffer*: TextBuffer
    contentVersion*: int ## The buffer's then; the light ends as it changes
    selection*: VisualSelection ## The text it took
    area*: BlockArea ## The cells of `selection` when it is a block
    drawn*: bool ## Whether a frame has shown it
    until*: Option[MonoTime] ## None until the first tick after that frame

  PointerSelectionGranularity* = enum
    ## Unit established by the primary-button press for the rest of a gesture.
    psgCharacter
    psgWord
    psgLine
    psgBlock

  PointerSelectionGesture* = object
    ## Transient pointer-selection state. The window and buffer identities
    ## prevent a drag from applying an anchor to another window, in any tab
    ## page, or to a newly shown buffer.
    active*: bool
    row*, column*: int ## The cell of the press or the last drag
    window*: EditorWindow
    bufferId*: BufferId
    anchorFirst*: BufferPosition
    anchorLast*: BufferPosition
    granularity*: PointerSelectionGranularity
    extendMode*: bool
    selectionStarted*: bool

  ClickedView* = object ## What the window under a press showed then
    window*: EditorWindow ## nil off every window
    topLine*, topWrapOffset*, leftCell*: int

  PointerClicks* = object
    ## The primary-button presses in a row on one cell, for a frontend whose
    ## events do not count them.
    row*, column*: int ## The cell of the last press
    modifiers*: set[key_combo_types.KeyModifier] ## Held at the last press
    view*: ClickedView
    count*: Natural ## Zero once something else came between
    at*: MonoTime ## When the last press came

  SnippetStop* = object ## A tabstop of an active snippet, in buffer coordinates
    num*: int # Tabstop number; 0 is the final stop
    pos*: BufferPosition # Start of the placeholder default range
    len*: int # Rune length of the default (0 for bare `$n`)

  SnippetSession* = object ## Tab-cycling state for a committed snippet completion
    active*: bool # Whether a snippet session is in progress
    stops*: seq[SnippetStop] # Stops in cycle order (number ascending, $0 last)
    index*: int # Index of the current stop in stops
    defaultPending*: bool
      # Current stop's default is untouched (= selected); the next typed
      # character or Backspace replaces/deletes the whole default range

  ReplaceHistoryEntryKind* = enum
    rheReplace # Character replacement (or end-of-line insertion)
    rheNewline # Line split via Enter

  ReplaceHistoryEntry* = object ## Replace mode history entry for undo with Backspace
    pos*: BufferPosition # Position anchoring the operation
    case kind*: ReplaceHistoryEntryKind
    of rheReplace:
      originalChar*: string # Original char (empty when it was an end-of-line insert)
    of rheNewline:
      discard

  VisualBlockInsertKind* = enum
    ## Kind of visual block insert operation
    vbiInsert # I — insert at block start column
    vbiAppend # A — append after block end column
    vbiChange # c — insert after block deletion

  VisualBlockInsertContext* = object
    ## Context for replicating inserted text across block-selected lines
    kind*: VisualBlockInsertKind
    area*: BlockArea ## The block the insert came from
    insertColumn*: int ## Where typing starts on the first line
    lineBefore*: string ## The first line when the insert began

  LspLocationItem* = object ## Single location item for LSP results display
    uri*: string # File URI
    path*: string # File path (extracted from URI)
    line*: int # Line number (0-indexed)
    column*: int # Column number (0-indexed)
    text*: string # Optional context text from the line

  LspLocationsResult* = object
    ## Collection of LSP location results (used for references, definitions, etc.)
    items*: seq[LspLocationItem]
    selectedIndex*: int # Currently selected item index
    title*: string # Title for the list (e.g., "References", "Definitions")

  CodeLensItem* = object ## Cached CodeLens item with display information
    line*: int # Line number (0-indexed)
    column*: int # Rune index in the line (UTF-16 already converted)
    title*: string # Display title (e.g., "5 references")
    command*: string # Command identifier
    arguments*: seq[string] # Command arguments (JSON strings)

  CodeLensCache* = object
    ## Cache for CodeLens items per buffer
    ## Uses Table for O(1) line lookup instead of O(n) sequential search
    itemsByLine*: Table[int, seq[CodeLensItem]] # Line number -> CodeLens items
    contentVersion*: int # Buffer contentVersion when cache was last updated
    filePath*: string # Path of the buffer this cache belongs to
    bufferId*: BufferId
      ## Buffer this cache was built from; `BufferId(0)` while unpopulated.
      ## Held beside `filePath`, which is reused across loads and empty for a
      ## buffer without a file.
    isValid*: bool # Whether the cache is valid

  CodeLensPicker* = object
    ## State for CodeLens selection UI when multiple items exist on a line
    items*: seq[CodeLensItem] # Items to choose from
    selectedIndex*: int # Currently selected index
    scrollOffset*: int # Scroll offset for displaying items (first visible item index)
    maxVisibleItems*: int # Maximum number of visible items (for scroll calculation)
    isActive*: bool # Whether the picker is currently shown

  DocumentHighlightItem* = object ## A single document highlight range
    line*: int # Line number (0-indexed)
    startColumn*: int # Start column (0-indexed)
    endColumn*: int # End column (0-indexed, exclusive)
    kind*: int # 1=Text, 2=Read, 3=Write (matches DocumentHighlightKind)

  DocumentHighlightCache* = object
    ## Cache for document highlights
    ## Uses Table for O(1) line lookup instead of O(n) sequential search
    itemsByLine*: Table[int, seq[DocumentHighlightItem]] # Line number -> items
    bufferId*: BufferId # Buffer this cache was built from (see CodeLensCache)
    cursorLine*: int # Cursor line when highlights were requested
    cursorColumn*: int # Cursor column when highlights were requested
    contentVersion*: int # Buffer contentVersion when cache was last updated
    isValid*: bool # Whether the cache is valid

  SemanticTokensCache* = object
    ## Cache state for semantic tokens (LSP-based syntax highlighting)
    ## Actual SemanticTokens data is applied directly to buffer.highlight
    changeSeq*: int # Buffer changeSeq when semantic tokens were last applied
    filePath*: string # Path of the buffer this cache belongs to
    bufferId*: BufferId # Buffer this cache was built from (see CodeLensCache)
    isValid*: bool # Whether semantic tokens have been applied to current highlight
    topLine*: int # Top visible line when tokens were requested
    bottomLine*: int # Bottom visible line when tokens were requested

  InlayHintItem* = object ## Cached inlay hint for a single position
    line*: int # Line number (0-indexed)
    column*: int # Rune index in the line (UTF-16 already converted)
    label*: string # Concatenated label text (from getInlayHintLabel)
    kind*: int # InlayHintKind: 1=Type, 2=Parameter, 0=unset
    paddingLeft*: bool # Whether to render a space before the label
    paddingRight*: bool # Whether to render a space after the label

  InlayHintCache* = object
    ## Cache for inlay hints over a viewport range
    ## Uses Table for O(1) line lookup instead of O(n) sequential search
    itemsByLine*: Table[int, seq[InlayHintItem]] # Line number -> inlay hints
    changeSeq*: int # Buffer changeSeq when cache was last updated
    filePath*: string # Path of the buffer this cache belongs to
    bufferId*: BufferId # Buffer this cache was built from (see CodeLensCache)
    topLine*: int # Top visible line when hints were requested
    bottomLine*: int # Bottom visible line when hints were requested
    isValid*: bool # Whether the cache is valid

  SubstitutePreviewKey* = object
    ## What a substitute preview was made from, over its starting text.
    range*: ExLineRange # Unresolved, as typed
    pattern*: string
    replacement*: string
    global*: bool # Whether every match in a line was replaced
    ignoreCase*: bool
    version*: int # The buffer's contentVersion once the preview was written

  SubstitutePreview* = object
    ## State for live substitute preview (like Vim's inccommand)
    isActive*: bool # Whether preview is currently active
    buffer*: TextBuffer # The buffer the preview writes
    swap*: Option[NoUndoSwap] # What the preview wrote; none when restored
    replaced*: seq[ReplacedText] # Where the written replacements are, top down
    applied*: SubstitutePreviewKey # What the buffer shows, empty when restored
    originalCursor*: BufferPosition # Cursor position when preview started
    originalView*: ViewState # What the window showed when preview started
    searchLines*: Option[Slice[int]]
      # The lines of the text before `swap` 'incsearch' highlights in, which
      # the range can no longer name once the preview broke lines

  BuildInfo* =
    tuple
      path: string
      language: int
      customCmd: string
      workspaceRoot: string
      # `automatic` marks a `buildOnSave` run, which keeps the user's focus
      # and mode.
      automatic: bool
  QuickRunInfo* =
    tuple[command: BackgroundProcessCommand, filePath: string, workDir: string]
  SyntaxCheckInfo* =
    tuple[path: string, language: int, buffer: BufferId, awaited: int, text: string]
    ## `buffer` checked (0 for none), `awaited` its report id, `text` the saved
    ## content.
  FilterInfo* =
    tuple[
      bufferId: BufferId,
      window: EditorWindow,
      command: string,
      first: int,
      last: int,
      contentVersion: int,
    ]
    ## A buffer range to hand to a command. The run is asynchronous, so the
    ## lines fed in and the output put back are gated on `contentVersion`.
    ##
    ## `window` is the window the command was typed in, the only one that
    ## follows the output. It may be closed or show another buffer by then.

  PendingAsyncOpKind* = enum
    paoTerminalCommand
    paoShellCommand
    paoManPage
    paoBackground
    paoQuickRun
    paoFilter

  PendingAsyncOp* = object
    ## One entry of `EditorState.pending`. Queue an op here when it needs the
    ## TUI suspended, or when its runner lives above the enqueue site in the
    ## import graph (handler.nim owns the runners). Fire-and-forget work whose
    ## runner is importable uses `asyncSpawn` at the call site instead.
    epoch*: uint64
      # Command epoch captured when the op was queued. QuickRun checks it, so a
      # `:jobs!` between queueing and spawning still stops the run.
    case kind*: PendingAsyncOpKind
    of paoTerminalCommand, paoShellCommand, paoManPage:
      command*: string
    of paoBackground:
      discard
    of paoQuickRun:
      quickRun*: QuickRunInfo
    of paoFilter:
      filter*: FilterInfo

  ReplayScope* = object
    ## Resource baselines of the drain that is running. Limits count what this
    ## drain queued, not the work that was already waiting before it began.
    active*: bool
    pendingBase*: int
    lspBase*: int

  FrontendRequests* = object
    ## Frontend-side effects requested by editor-core state changes.
    ## Frontends drain these requests from their own event/render loop.
    mouseCapture*: Option[bool]
    repaint*: bool ## Forget what is on screen and draw all of it again.

  FrontendSubscriptions* = object
    ## Optional editor data maintained for an embedding frontend.
    gitStatus*: bool

  UiState* = object ## Transient UI display state, refreshed by render/key events.
    substitutePreview*: SubstitutePreview
      # Live substitute preview (like Vim's inccommand)
    tempMessages*: seq[string] # Lines to display temporarily in command area
    tempMessagesTop*: int
      ## The first of `tempMessages` shown when they do not fit on the screen.
    tempMessagesMore*: bool
      ## Whether Vim's more-prompt is up over them rather than its hit-enter
      ## prompt, decided as they go out. See `hit_enter.showTempMessages`.
    tempMessagesKeys*: bool
      ## The more-prompt lists its keys, after input it does not take.
    waitNotice*: string
      ## What the editor is waiting for in place, in the command row over an
      ## open command line; empty when it waits for nothing.
    lspProgressText*: string # Current LSP progress text for status line
    findCharMatches*: seq[int] # f/F/t/T match columns on the cursor line
    findCharMatchLine*: int # Line number of the matches

  PendingCommand* = enum
    PendingNone
    PendingWindowCmd # Ctrl-W prefix: waiting for window subcommand
    PendingWindowGCmd # Ctrl-W g: waiting for its last key

  PendingInputState* = object
    ## Pending-input FSMs cleared together on Escape. KeyRouter's built-in
    ## sequence accumulator stays registry-owned; isActive/cancelAll composes both.
    macroState*: MacroState
    pendingOperator*: Option[PendingOperator]
    pendingTextObject*: Option[PendingTextObject]
    pendingCommand*: PendingCommand # Ctrl-W etc.

  InputState* = object ## Command-line / search input state grouped together.
    line*: PromptLine # The line of the open prompt
    search*: SearchState # Search-related state (history, settings)
    commandState*: CommandState # Command mode (ex-mode) state (history)
    pickerHistory*: seq[string]
      # The queries typed at a picker, newest first: one for every source, as
      # Vim's input() has one history

  TabLine* = object
    ## Where a window last stood in a buffer (Vim's wininfo). A closed window's
    ## entry has no `window`, nor does one `saved` by the last session. A
    ## returning window takes only the line; the column is for the next session,
    ## and comes back from a saved entry. `:tgterm` takes the column and `view`.
    window*: EditorWindow
    bufferId*: BufferId
      ## The text the line is in: a buffer, or a session's Terminal-Normal copy.
    line*: int
    column*: int
    view*: Option[ViewState] # What `window` showed of the text
    detached*: bool # `view` was scrolled away from the cursor
    saved*: bool

  CursorMarksKey* = object
    ## The inputs of the paren and word under the cursor. Both scan the
    ## cursor's line, which on a line of megabytes costs a whole frame, so a
    ## frame with the same inputs keeps the last answer.
    bufferId*: BufferId
    contentVersion*: int
    cursor*: BufferPosition
    wantParen*, wantWord*: bool
    parenLooksBefore*: bool
      ## In Insert and Replace the bracket just before the cursor counts too.

  EditorState* = ref object
    activeWindow*: EditorWindow
      ## Reference to the currently active EditorWindow.
      ## cursor, mode, previousMode, preferredColumn, screenCursor are
      ## forwarded to this window via procs defined after the type block.
    cursorVisible*: bool # Whether the terminal cursor should be visible
    matchingParenPos*: Option[BufferPosition]
      # Position of matching paren (for highlighting)
    matchingParenOrigin*: Option[BufferPosition]
      ## The bracket `matchingParenPos` pairs with, painted too in Insert and
      ## Replace, where the cursor does not cover it.
    currentWord*: string # Word under cursor (for currentWord highlighting)
    cursorMarksKey*: Option[CursorMarksKey]
      ## What `matchingParenPos` and `currentWord` were found from
    searchCount*: Option[MatchCount]
      ## The cursor's place among the search's matches the status line shows
    statusMessageStr: string # Internal - use statusMessage getter/setter
    editState*: EditState # Edit operation state (motions, repeat, etc.)
    pointerSelection*: PointerSelectionGesture
      ## Primary-button gesture currently owned by the editor.
    pointerClicks*: PointerClicks
    yankHighlight*: Option[YankHighlight] ## See yank_highlight.nim
    snippetSession*: SnippetSession # Snippet tabstop cycling state (Insert mode)
    config*: EditorConfig ## Aliases `Editor.config`; never reassigned.
    timing*: TimingState
    git*: GitCacheState # Per-buffer git diff/branch cache (see git_cache.nim)
    lastKeyWasEscape*: bool
      # Track if last key was Escape (for double-Escape to clear highlight)
    # Full register system (vim-style)
    registers*: Registers # All registers (", 0-9, a-z, -, *, +)
    pendingInput*: PendingInputState # See pending_input.nim for isActive/cancelAll.
    stuffedKeys*: seq[tuple[combo: KeyCombo, typed: bool]]
      # Keys the key being run left to run next, as Vim's stuff buffer
    stuffedInserts*: int
      # Times the key being run left the last inserted text to type again in
      # Insert, before `stuffedKeys`, as Vim's stuff_inserted
    beepCount*: int
      ## Times a command has beeped (`beep`); a replay compares it around a key
    keyTyped*: bool
      ## The key running was typed, not put in by a mapping or a register, as
      ## Vim's KeyTyped
    interrupted*: bool
      ## The key running interrupts (`KeyInput.interrupts`), as Vim's got_int:
      ## the command it ends stops short of repeating what was typed
    # Command mode completion
    commandCompletionManager*: CommandCompletionManager
      # Command mode auto-completion manager
    # LSP cache state (grouped in LspCacheState)
    lspCache*: LspCacheState # LSP cache and picker state
    # LSP Rename state
    renameState*: RenameState # State for LSP rename mode
    # Overlay state for transient modes (Command, Search, Rename, Picker)
    # When set, the editor displays an overlay on top of the base mode
    overlay*: Option[OverlayKind]
    onCommandLineClose*: proc() {.closure.}
      ## Run whenever the command line closes, by any path, to end what lives
      ## only while it is open (the `:s` preview). Nil does nothing.
    picker*: PickerSession ## Set while the picker overlay is open
    lastPicker*: PickerSession ## The one `:picker resume` goes back to
    # Set by Ctrl-o or a mouse selection until Insert or Replace resumes or is
    # given up (settleInsertResume)
    insertResume*: InsertResume
    # A mapping typed in Visual mode keeps Insert from resuming while its
    # replayed input is left (Vim's old_mapped_len). It outlives a wait that a
    # macro sets aside.
    insertResumeHeld*: bool
    parkedTyping*: Option[ParkedTyping]
      ## Insert or Replace going on while the focused window cannot take it,
      ## as Vim's mode is the editor's: the next window that can goes on in
      ## it. No other window holds Insert or Replace meanwhile.
    # Startup window actions completed (runs once on first render)
    startUpWindowsDone*: bool
    # Notification popup manager
    notificationPopup*: NotificationPopupManager
    # Exit code (non-zero for :cq)
    exitCode*: int
    previousDir*: string ## Where `:cd -` goes; empty before the first `:cd`.
    restartRequested*: bool
      ## `:restart`: once the session ends, the frontend starts moe again.
    restartBlocker*: proc(): string {.gcsafe, raises: [].}
      ## Set by a frontend that can start moe again: why it cannot right now,
      ## so `:restart` keeps the session; empty when nothing stops it.
    quitDecided*: bool
      ## Once set, a signal or crash no longer preserves buffers, and the loop
      ## only waits for the hooks the quit owes.
    # --- Sub-state groups (Phase 4 refactor) ---
    input*: InputState # Command-line/search input state (text, cursor, history)
    tabLines*: seq[TabLine] # Most recently left first
    pending*: seq[PendingAsyncOp] # Async ops drained by the main event loop
    replayScope*: ReplayScope ## Set by the running drain; zero when no drain is running.
    commandEpoch*: uint64
      # Bumped when the user stops the external commands. Each command captures
      # it when queued and re-checks after every await, so work in flight stops
      # at its next step; emptying the queues cannot reach that work.
    exitReports*: seq[string]
      # What went wrong while the quit waited or in teardown, written to stderr
      # once the screen is gone: before teardown, then what teardown added.
    exitWaitStartedAt*: Option[MonoTime]
      # When the quit began waiting for the hooks it owes, so `exitWaitTimeout`
      # measures the wait rather than the frames that notice it.
    commandOutputBufferId*: BufferId
      # Buffer a background command last wrote its output into; reused while a
      # window shows it, so frequent runs do not add a split each time.
    frontend*: FrontendRequests # Frontend-side effect requests
    frontendSubscriptionsState: FrontendSubscriptions
    ui*: UiState # Transient UI display state (preview, progress, find char)
    windowDisplay*: WindowDisplayState
      # Window/buffer/redraw bookkeeping (current buf id, scroll, full-redraw)
    inactiveHighlightScanIndex*: int
      # Round-robin start index for `updateForFrame`'s inactive-buffer
      # highlight budget, so a buffer with sustained work cannot starve the
      # buffers behind it.
    redraw*: RedrawState
      ## Frames asked for by what a frame cannot tell changed; see `FrameKey`.

  DebouncedLspPoll* = object
    ## Debounce + exponential backoff timer for a single LSP poll feature.
    ## Shared across semantic tokens, inlay hints, code lens, document
    ## highlight, signature help and diagnostic auto-hover so every feature
    ## gets the same rate-limiting: exponential backoff on persistent reject
    ## (#2880).
    ##
    ## "Debounce" is a minimum-interval gate measured from the last issued
    ## request, not a reset-on-change timer.
    ##
    ## The per-request stale-guard snapshot (request id, buffer id, content
    ## version, generation) lives in `LspCacheState.pending`.
    lastUpdate*: MonoTime
    interval*: int64
    rejectStreak*: int
    cursorLine*: int
    cursorColumn*: int
    contentVersion*: int
      # Target the last request was issued for, for the features that need
      # change detection on top of the timer (signature help, auto-hover).
      # Sentinel -1 means "no request issued yet".

const MaxLspDebounceBackoffShift* = 6
  ## Max exponent for the reject-streak backoff (interval << 6).

# There is no `buffer=` on purpose: every write picks one of these, so the call
# site says whether it is a tab switch, a view swap or a listing drawn again.

proc buffer*(win: EditorWindow): TextBuffer {.inline.} =
  win.viewBuffer

proc moveAcross*(lines: var seq[TabLine], bufferId: BufferId, move: RowMove) =
  ## Move the lines left in `bufferId` with its text.
  for spot in lines.mitems:
    if spot.bufferId == bufferId:
      spot.line = spot.line.moved(move)
      if spot.view.isSome:
        moveTopAcross(spot.view.get.topLine, spot.view.get.topWrapOffset, move)

proc setTab*(win: EditorWindow, buf: TextBuffer) {.inline.} =
  ## Move the window to another tab: view and identity change together. The
  ## caller records the tab left first (`noteTabLeft`).
  win.viewBuffer = buf
  win.tabBufferId = buf.id

proc retabTo*(win: EditorWindow, buf: TextBuffer) {.inline.} =
  ## Move the tab while a mode holds a view up, for a tab deleted underneath
  ## one. The mode restores `buf` when it exits. The caller records the tab left
  ## first (`noteTabLeft`).
  win.tabBufferId = buf.id

proc setView*(win: EditorWindow, buf: TextBuffer) {.inline.} =
  ## Swap what the window draws without moving it off its tab.
  win.viewBuffer = buf

proc retireListing*(win, viewer: EditorWindow) =
  ## `viewer`'s listing is gone from `win` for good, being no buffer: the jumps
  ## into it in `win`'s list go, as Vim's on a wiped buffer. Where the viewer
  ## opened is a jump of its own. Every mouth that ends a listing, or keeps it
  ## from a split, calls this while `viewer` still holds it, so no jump is left
  ## that Ctrl-o cannot reach.
  if viewer.viewerEntry.isSome:
    win.jumps.dropJumpsTo(viewer.viewerEntry.get.listing)

proc switchListing*(win: EditorWindow, buf: TextBuffer) =
  ## Show another listing in the viewer, one Vim would open as another buffer.
  let old = win.viewBuffer
  win.viewBuffer = buf
  if win.viewerEntry.isNone:
    if old.isListing and win.tabBufferId == old.id:
      # The sidebar's listing stands for its tab.
      win.tabBufferId = buf.id
      win.jumps.dropJumpsTo(old.id)
    return
  win.retireListing(win)
  win.viewerEntry.get.listing = buf.id

# State-based config pull-type accessors. Editor-based versions live in
# types/editor_types.nim.

template flag2(name: untyped, T: typedesc, s1, f: untyped) =
  proc name*(s: EditorState): T =
    s.config.s1.f

  proc `name=`*(s: EditorState, v: T) =
    s.config.s1.f = v

flag2(showTabLine, bool, tabLine, enable)
flag2(showStatusLine, bool, standard, statusLine)
flag2(multiStatusLine, bool, statusLine, multipleStatusLine)
flag2(showLineNumbers, bool, standard, number)
flag2(relativeLineNumbers, bool, standard, relativeNumber)
flag2(showCursorLine, bool, highlight, currentLine)
flag2(showCursorColumn, bool, highlight, currentColumn)
flag2(showSyntax, bool, standard, syntax)
flag2(showIndentationLines, bool, standard, indentationLines)
flag2(showSidebar, bool, standard, sidebar)
flag2(scrollbar, bool, standard, scrollbar)
flag2(scrollbarWidth, int, standard, scrollbarWidth)
flag2(showModifiedLines, bool, standard, showModifiedLines)
flag2(showGitDiff, bool, git, showChangedLine)
flag2(showSyntaxChecker, bool, syntaxChecker, enable)
flag2(lineWrap, bool, standard, lineWrap)

# tabStop / shiftWidth / softTabStop / expandTab, each on its own: the buffer's
# `:set`, then its .editorconfig, then its language, then the global config.
# activeWindow may be nil in transient states (early init, teardown, test
# harnesses).
proc activeBufferOrNil(s: EditorState): TextBuffer =
  if s.activeWindow.isNil: nil else: s.activeWindow.buffer

proc languageIndent(s: EditorState, buf: TextBuffer): LanguageIndent =
  ## Looked up on every read, so a reload of the file or the config needs no
  ## update. By the file's language, not the one `:set syntax=` picked.
  buf.language.languageIndent(s.config.filetype.recommendedIndent)

template indentGetter(name, T: untyped, byLanguage: static bool) =
  proc name*(s: EditorState, buf: TextBuffer): T =
    ## The option's value in `buf`, which need not be the active window's.
    if not buf.isNil:
      if buf.localIndent.name.isSome:
        return buf.localIndent.name.get
      if buf.editorConfig.isSome and buf.editorConfig.get.name.isSome:
        return buf.editorConfig.get.name.get
      when byLanguage:
        let own = s.languageIndent(buf).name
        if own.isSome:
          return own.get
    s.config.standard.name

indentGetter(tabStop, int, byLanguage = false)
indentGetter(shiftWidth, int, byLanguage = true)
indentGetter(expandTab, bool, byLanguage = true)

proc effectiveShiftWidth*(s: EditorState, buf: TextBuffer): int =
  ## Columns of one indent step in `buf`: 'shiftwidth', or 'tabstop' when it is 0.
  let width = s.shiftWidth(buf)
  if width > 0:
    width
  else:
    s.tabStop(buf)

proc softTabStop*(s: EditorState, buf: TextBuffer): int =
  ## The option's value in `buf`, which need not be the active window's. Where
  ## the language sets 'shiftwidth' it is the one in effect, whoever set that,
  ## so that Tab and `>>` agree.
  if not buf.isNil:
    if buf.localIndent.softTabStop.isSome:
      return buf.localIndent.softTabStop.get
    if s.languageIndent(buf).shiftWidth.isSome:
      return s.effectiveShiftWidth(buf)
  s.config.standard.softTabStop

proc effectiveSoftTabStop*(s: EditorState, buf: TextBuffer): int =
  ## Columns Tab and Backspace go by in `buf`: 'softtabstop', or 'tabstop' when
  ## it is 0.
  let width = s.softTabStop(buf)
  if width > 0:
    width
  else:
    s.tabStop(buf)

template indentOption(name, T: untyped) =
  proc name*(s: EditorState): T =
    s.name(s.activeBufferOrNil)

  proc `name=`*(s: EditorState, v: T) =
    ## Sets the global value and the active buffer's own, as Vim's `:set`.
    s.config.standard.name = v
    let buf = s.activeBufferOrNil
    if not buf.isNil:
      buf.localIndent.name = some(v)

indentOption(tabStop, int)
indentOption(shiftWidth, int)
indentOption(softTabStop, int)
indentOption(expandTab, bool)

flag2(autoIndent, bool, standard, autoIndent)
flag2(smartIndent, bool, standard, smartIndent)
flag2(autoCloseParen, bool, standard, autoCloseParen)
flag2(autoDeleteParen, bool, standard, autoDeleteParen)
flag2(bracketSplit, BracketSplitMode, standard, bracketSplit)

# Search flags: write both `config.standard.*` and the `input.search.*` mirror.
# Skipping the config write lets the next `applyConfigSettings` push undo the toggle.
proc ignorecase*(s: EditorState): bool =
  s.input.search.ignorecase

proc `ignorecase=`*(s: EditorState, v: bool) =
  s.config.standard.ignorecase = v
  s.input.search.ignorecase = v

proc smartcase*(s: EditorState): bool =
  s.input.search.smartcase

proc `smartcase=`*(s: EditorState, v: bool) =
  s.config.standard.smartcase = v
  s.input.search.smartcase = v

proc incsearch*(s: EditorState): bool =
  s.input.search.incsearch

proc `incsearch=`*(s: EditorState, v: bool) =
  s.config.standard.incrementalSearch = v
  s.input.search.incsearch = v

# Forwarding procs: EditorState delegates cursor/mode/etc. to activeWindow.
# This eliminates the dual-state sync problem — EditorWindow is the single source of truth.

proc cursor*(s: EditorState): var BufferPosition =
  ## Get cursor position from the active window (returns var for in-place mutation)
  s.activeWindow.cursor

proc insertStart*(s: EditorState): var InsertStart =
  s.activeWindow.insertStart

proc `insertStart=`*(s: EditorState, v: InsertStart) =
  s.activeWindow.insertStart = v

proc `cursor=`*(s: EditorState, pos: BufferPosition) =
  ## Set cursor position on the active window
  s.activeWindow.cursor = pos

proc jumpList*(s: EditorState): var JumpListState =
  ## The active window's jump list.
  s.activeWindow.jumps

proc `jumpList=`*(s: EditorState, jumps: JumpListState) =
  s.activeWindow.jumps = jumps

proc mode*(s: EditorState): EditorMode =
  ## Get current mode from the active window
  s.activeWindow.mode

const LineEnd* = high(int)
  ## The column `$` aims for: past the end of every line, as Vim's MAXCOL.

proc preferredColumn*(win: EditorWindow): int =
  ## The screen cell vertical moves aim for (Vim's curswant), or -1 to take
  ## the cursor's.
  win.curswant.cell

proc clampedAnchor*(win: EditorWindow): BufferPosition =
  ## The anchor, pulled back onto the last line when lines under it went away.
  result = win.visualAnchor
  let buf = win.buffer
  if buf.isNil or buf.len == 0 or result.line < buf.len:
    return
  result.line = buf.len - 1
  result.column = min(result.column, buf.getLineLen(result.line))

proc saveLastVisual*(win: EditorWindow) =
  ## Remember the window's selection on its buffer for `gv`.
  if win.mode.isVisualAllMode and not win.buffer.isNil:
    win.buffer.lastVisual = some(
      VisualArea(
        start: win.clampedAnchor,
        cursor: win.cursor,
        kind: win.mode.visualKind,
        wanted: win.curswant,
      )
    )

proc saveLastVisualAhead*(win: EditorWindow): Option[VisualArea] =
  ## Save the selection for `gv` before acting on it, so the edit moves the
  ## saved area, and keep leaving Visual from saving it again. Returns the area
  ## it replaced, for `settleLastVisual`.
  if not win.buffer.isNil:
    result = win.buffer.lastVisual
  win.saveLastVisual()
  win.holdLastVisual = true

proc settleLastVisual*(win: EditorWindow, replaced: Option[VisualArea]) =
  ## End `saveLastVisualAhead`. Like Vim, only an ended selection is saved, so
  ## one still active gets the replaced area back.
  win.holdLastVisual = false
  if win.mode.isVisualAllMode and not win.buffer.isNil:
    win.buffer.lastVisual = replaced

proc spot(win: EditorWindow): WindowSpot =
  WindowSpot(
    cursor: win.cursor,
    buffer: win.buffer,
    version: if win.buffer.isNil: 0 else: win.buffer.contentVersion,
  )

proc wanted*(win: EditorWindow): WantedColumn =
  ## The column vertical moves aim for with the screen cell gj and gk aim for,
  ## to keep and restore as one.
  win.curswant

proc `wanted=`*(win: EditorWindow, wanted: WantedColumn) =
  ## Keep `wanted` for vertical moves; a cell of -1 drops it.
  if wanted.cell < 0:
    win.curswant = WantedColumn()
    win.aimedShown = none(AimedShown)
  else:
    win.curswant = wanted
    win.wantedColumnSince = win.spot

proc `preferredColumn=`*(win: EditorWindow, column: int) =
  ## Keep `column` for vertical moves, aiming gj and gk at the screen cell it
  ## stands for; -1 drops it.
  win.wanted = WantedColumn(cell: column)

proc moveCursorKeepingWanted*(win: EditorWindow, to: BufferPosition) =
  ## Move the cursor of `win` as Vim does outside the window's own commands,
  ## as mark_adjust and win_enter do: the column vertical moves want stays.
  if to == win.cursor:
    return
  let wanted = win.curswant
  win.cursor = to
  if wanted.cell >= 0:
    win.wanted = wanted

proc moveAcross*(win: EditorWindow, move: RowMove) =
  ## Move the cursor and top line of `win`, a window other than the current
  ## one, with its buffer's text, as Vim's mark_adjust moves them. The column
  ## is left for entering the window to bring back onto the line.
  win.moveCursorKeepingWanted(win.cursor.windowCursorMoved(move))
  if not win.viewport.isNil:
    moveTopAcross(win.viewport.topLine, win.viewport.topWrapOffset, move)

proc moveAcross*(entry: var ViewerEntry, move: RowMove) =
  ## Move where `entry` puts its window back on the tab it covers with that
  ## tab's text, as `moveAcross` moves a window showing it.
  entry.originCursor = entry.originCursor.windowCursorMoved(move)
  moveTopAcross(entry.originTopLine, entry.originTopWrapOffset, move)

proc takeWantedColumn*(win, src: EditorWindow) =
  ## Start with the column `src` wants, as Vim's win_init copies curswant into
  ## a new window, and from where `src` stood when its command began.
  win.curswant = src.curswant
  win.wantedColumnSince = src.wantedColumnSince
  win.aimedShown = src.aimedShown

proc keepColumnAfterIndent*(win: EditorWindow, column: int) =
  ## Leaving Insert took the auto-indent off under the cursor: vertical moves
  ## still aim at `column` after it, as Vim's ins_esc keeps curswant.
  win.preferredColumn = column
  win.keptAfterIndent = some(win.spot)

proc placeCursorOnInsertExit*(win: EditorWindow) =
  ## Leaving Insert put the cursor where it is now, as Vim's op_insert does
  ## after Escape stepped back, so the step back leaves it there.
  win.placedOnInsertExit = some(win.spot)

proc adjustCursorAfterInsertExit*(win: EditorWindow) =
  ## Put the cursor where leaving Insert leaves it, and take the column
  ## vertical moves want from it again, as Vim's ins_esc, unless leaving kept
  ## the column after the auto-indent it took off (`keepColumnAfterIndent`).
  let
    kept = win.keptAfterIndent == some(win.spot)
    placed = win.placedOnInsertExit == some(win.spot)
  win.keptAfterIndent = none(WindowSpot)
  win.placedOnInsertExit = none(WindowSpot)
  if win.buffer.isNil or win.cursor.line >= win.buffer.len:
    return
  if placed:
    win.cursor.clampCursorToLastChar(win.buffer.getLineLen(win.cursor.line))
  else:
    win.cursor.adjustCursorAfterInsertExit(win.buffer.getLineLen(win.cursor.line))
  if not kept:
    win.preferredColumn = -1

proc view(win: EditorWindow): WindowView =
  result.typing = win.mode in {EditorMode.Insert, EditorMode.Replace}
  if not win.viewport.isNil:
    result.topLine = win.viewport.topLine
    result.topWrapOffset = win.viewport.topWrapOffset
    result.leftCell = win.viewport.leftCell
    result.width = win.viewport.width
    result.height = win.viewport.height

proc tabEndRule(win: EditorWindow, at: BufferPosition): bool =
  if win.mode.isVisualAllMode:
    at > win.visualAnchor
  else:
    win.mode notin {EditorMode.Insert, EditorMode.Replace}

proc cursorOnTabEnd*(win: EditorWindow): bool =
  ## Whether the cursor of `win` shows on a tab's last cell, as Vim's getvcol:
  ## in Normal mode, and in Visual when the cursor is after the anchor. As Vim
  ## keeps w_virtcol, it holds from the command's start until the cursor moves,
  ## the text changes, the window scrolls, is resized or entered
  ## (`noteEntered`), or Insert begins or ends. Other mode changes keep it.
  let shown = win.shownOnTab
  if shown.isSome and shown.get.spot == win.spot and shown.get.view == win.view:
    shown.get.tabEnd
  else:
    win.tabEndRule(win.cursor)

proc cursorOnTabEnd*(win: EditorWindow, at: BufferPosition): bool =
  ## `cursorOnTabEnd` for the cursor of `win` once it moves to `at`.
  if at == win.cursor:
    win.cursorOnTabEnd
  else:
    win.tabEndRule(at)

proc aimedHere(win: EditorWindow): bool =
  win.aimedShown.isSome and win.aimedShown.get.cursor == win.cursor and
    win.aimedShown.get.buffer == win.buffer

proc aimsAtTabEnd*(win: EditorWindow): bool =
  ## Whether vertical moves from the cursor of `win` aim for a tab's last cell:
  ## the cell it showed on as the first command since the column they want was
  ## dropped began, while it stays there, as Vim's update_curswant takes
  ## w_virtcol once then. As Vim keeps curswant, an edit from another window,
  ## a scroll, a resize or entering the window since keeps it.
  if win.aimedHere: win.aimedShown.get.tabEnd else: win.cursorOnTabEnd

proc foldShownAt(win: EditorWindow): Option[int] =
  ## The window's left cell, where a cursor in a closed fold shows.
  if not win.buffer.isNil and win.cursor.line in 0 ..< win.buffer.len and
      win.buffer.foldState.getCollapsedFoldAt(win.cursor.line).isSome:
    some(win.view.leftCell)
  else:
    none(int)

proc aimInFold*(win: EditorWindow): Option[int] =
  ## The cell vertical moves from the cursor of `win` aim for when it showed in
  ## a closed fold as the first command since the column they want was dropped
  ## began: the window's left cell then, where Vim's curs_columns puts
  ## w_virtcol for update_curswant to take. A fold closed over the cursor
  ## after that leaves it aiming for the cell of its text.
  if win.aimedHere: win.aimedShown.get.foldCell else: win.foldShownAt

proc noteFoldOpened*(win: EditorWindow) =
  ## A command opened the closed fold the cursor of `win` showed in, so
  ## vertical moves aim for the cell of its text, as Vim's redraw works
  ## w_virtcol out again before the next command.
  if win.aimedHere:
    win.aimedShown.get.foldCell = none(int)

proc noteCommandStart*(win: EditorWindow) =
  ## Note where `win` stands as a command, or the rest of one, begins.
  win.wantedColumnSince = win.spot
  let tabEnd = win.cursorOnTabEnd
  win.shownOnTab = some(ShownOnTab(spot: win.spot, view: win.view, tabEnd: tabEnd))
  if not win.aimedHere:
    win.aimedShown = some(
      AimedShown(
        cursor: win.cursor,
        buffer: win.buffer,
        tabEnd: tabEnd,
        foldCell: win.foldShownAt,
      )
    )

proc noteEntered*(win: EditorWindow) =
  ## A command that ran in another window ended in `win`. As Vim's win_enter,
  ## the cell a cursor on a tab shows on is worked out again.
  win.shownOnTab = none(ShownOnTab)

proc settleWantedColumn*(win: EditorWindow, ranIn: bool) =
  ## End a command for `win`. As Vim's commands drop curswant, one that moved
  ## the cursor or put another buffer in the window drops the column vertical
  ## moves want, and so does an edit by a command run in it (`ranIn`). What
  ## happened before the command last kept a column does not count.
  let since = win.wantedColumnSince
  let edited =
    ranIn and not win.buffer.isNil and win.buffer.contentVersion != since.version
  if edited or win.cursor != since.cursor or win.buffer != since.buffer:
    win.preferredColumn = -1

proc clampToLine(win: EditorWindow, pastEnd: bool) =
  ## Keep the cursor on its line, at most right after the last character with
  ## `pastEnd` and on it without.
  if not win.buffer.isNil and win.cursor.line < win.buffer.len:
    let lineLen = win.buffer.getLineLen(win.cursor.line)
    if pastEnd:
      win.cursor.column = min(win.cursor.column, lineLen)
    else:
      win.cursor.clampCursorToLastChar(lineLen)

proc setMode*(win: EditorWindow, m: EditorMode, pastEnd = false) =
  ## Set the window's mode. Entering a Visual mode from outside starts the
  ## selection at the cursor, so no entry path can resume a stale anchor.
  ## Entering Insert or Replace and leaving Visual take the column vertical
  ## moves want from the cursor again, as Vim's edit() and Esc do, and start
  ## the typed text there. Leaving Visual saves the selection for `gv`, as Vim
  ## does, and for a mode other than Insert or Replace brings the cursor back
  ## onto the line, off the end `$` left it at unless `pastEnd`. The focused
  ## window's mode is set through the editor's, which knows whether it may stay.
  let leavingVisual = win.mode.isVisualAllMode and not m.isVisualAllMode
  let entersInsert =
    m in {EditorMode.Insert, EditorMode.Replace} and
    win.mode notin {EditorMode.Insert, EditorMode.Replace}
  if m.isVisualAllMode and not win.mode.isVisualAllMode:
    win.visualAnchor = win.cursor
  if entersInsert:
    win.insertStart = InsertStart(at: win.cursor, stop: win.cursor)
  if m in {EditorMode.Insert, EditorMode.Replace}:
    win.keptAfterIndent = none(WindowSpot)
    win.placedOnInsertExit = none(WindowSpot)
  if leavingVisual and not win.holdLastVisual:
    win.saveLastVisual()
  if leavingVisual or entersInsert:
    win.preferredColumn = -1
  win.mode = m
  if leavingVisual and m notin {EditorMode.Insert, EditorMode.Replace}:
    win.clampToLine(pastEnd)

func modeAfterVisual(win: EditorWindow): EditorMode =
  ## The mode Visual was entered from. Never another Visual mode, which would
  ## resume this selection instead of ending it, and never Insert or Replace:
  ## their session ended on entering Visual.
  if win.previousMode.isVisualAllMode or
      win.previousMode in {EditorMode.Insert, EditorMode.Replace}:
    EditorMode.Normal
  else:
    win.previousMode

proc dropSelection*(win: EditorWindow) =
  ## End the selection of a window that is left or shows something else, with
  ## its cursor on the line. A command ends it with `leaveVisual`.
  if win.mode.isVisualAllMode:
    win.setMode(win.modeAfterVisual)

proc placeNow*(
    win: EditorWindow, rows: ListingRows, pos: BufferPosition
): BufferPosition =
  ## Where `pos` in `win`'s listing is now, within the text of its row.
  result.line = rows.rowNow(pos.line)
  result.column =
    min(pos.column, maxCursorColumn(win.buffer.getLineLen(result.line), win.mode))

proc redrawRows*(win: EditorWindow, fresh: TextBuffer): ListingRows =
  ## Show the listing in `win` as it is now, built again as `fresh`: the same
  ## buffer, so its marks, the jumps into it, the cursor and the top line stay
  ## on their rows. Returns where the rows went, for what the caller keeps by
  ## row; a listing in Normal mode goes through `redrawListing`. For another
  ## listing, `switchListing`.
  let listing = win.buffer
  if not listing.isListing:
    # Never over a buffer's text.
    win.setView(fresh)
    return
  # Only `win` shows it, so only its jumps are in it.
  listing.setRowsMovedHook(
    proc(b: TextBuffer, move: RowMove) =
      win.jumps.moveAcross(b.id, move),
    nil,
  )
  result = listing.refreshListing(fresh)
  listing.setRowsMovedHook(nil, nil)

  if not win.viewport.isNil:
    result.followTop(win.viewport.topLine, win.viewport.topWrapOffset)
  win.moveCursorKeepingWanted(win.placeNow(result, win.cursor))

proc resumesInsert*(state: EditorState): bool =
  ## True while Insert or Replace waits to resume after a command.
  state.insertResume.stage != irNone

proc resumedMode*(state: EditorState): Option[EditorMode] =
  ## The Insert or Replace that waits to resume.
  if state.resumesInsert:
    some(state.insertResume.mode)
  else:
    none(EditorMode)

proc `mode=`*(s: EditorState, m: EditorMode) =
  ## Set current mode on the active window. While Insert waits, a cursor past
  ## the end stays there when Visual ends, where Insert then resumes.
  s.activeWindow.setMode(m, pastEnd = s.resumesInsert)

proc restsPastLineEnd*(state: EditorState): bool =
  ## Whether the cursor may rest past the last character: where the mode lets
  ## it, and while Insert waits to resume, as Vim's check_cursor_col.
  state.mode.restsPastLineEnd or state.resumesInsert

proc clampAfterCommand*(
    state: EditorState, cursor: var BufferPosition, lineCharLen: int
) =
  ## Keep `cursor` on the line for the Normal mode a command ends in. While
  ## Insert waits, it may rest past the end, where Insert then resumes.
  if state.resumesInsert:
    cursor.column = min(cursor.column, lineCharLen)
  else:
    cursor.clampCursorToLastChar(lineCharLen)

proc placeAfterCommand*(
    state: EditorState, buffer: TextBuffer, position: BufferPosition
) =
  ## Put the cursor where a command on `buffer` leaves it: `position`, kept on
  ## the line by `clampAfterCommand`.
  state.activeWindow.cursor = position
  state.clampAfterCommand(state.activeWindow.cursor, buffer.getLineLen(position.line))

proc settleLeftWindow*(state: EditorState, win: EditorWindow) =
  ## `win` loses the focus, or something else covers its text. Insert does not
  ## resume there, so a cursor waiting for it past the end goes back onto the
  ## line.
  win.dropSelection()
  if state.resumesInsert:
    state.insertResume.left = win
    if win.mode == EditorMode.Normal:
      win.clampToLine(pastEnd = false)

proc leaveVisual*(s: EditorState) =
  ## End the selection as a command does: return to the mode Visual was entered
  ## from. `settleLeftWindow` brings a cursor left past the end back if the
  ## command moves to another window.
  if s.mode.isVisualAllMode:
    s.mode = s.activeWindow.modeAfterVisual

proc giveUpInsertResume*(s: EditorState) =
  ## Insert does not resume, so a cursor waiting for it past the end goes back
  ## onto the line.
  s.insertResume = InsertResume()
  if s.mode == EditorMode.Normal:
    s.activeWindow.clampToLine(pastEnd = false)

proc previousMode*(s: EditorState): EditorMode =
  ## Get previous mode from the active window
  s.activeWindow.previousMode

proc `previousMode=`*(s: EditorState, m: EditorMode) =
  ## Set previous mode on the active window
  s.activeWindow.previousMode = m

proc preferredColumn*(s: EditorState): int =
  ## Get preferred column from the active window
  s.activeWindow.preferredColumn

proc `preferredColumn=`*(s: EditorState, v: int) =
  ## Set preferred column on the active window
  s.activeWindow.preferredColumn = v

proc wanted*(s: EditorState): WantedColumn =
  s.activeWindow.wanted

proc `wanted=`*(s: EditorState, wanted: WantedColumn) =
  s.activeWindow.wanted = wanted

proc screenCursor*(s: EditorState): var CursorPosition =
  ## Get screen cursor from the active window (returns var for in-place mutation)
  s.activeWindow.screenCursor

proc `screenCursor=`*(s: EditorState, v: CursorPosition) =
  ## Set screen cursor on the active window
  s.activeWindow.screenCursor = v

proc requestMouseCapture*(s: EditorState, enabled: bool) =
  ## Queue a frontend request to enable or disable mouse capture.
  s.frontend.mouseCapture = some(enabled)

proc takeMouseCaptureRequest*(s: EditorState): Option[bool] =
  ## Return and clear the pending mouse-capture frontend request.
  result = s.frontend.mouseCapture
  s.frontend.mouseCapture = none(bool)

proc requestRepaint*(s: EditorState) =
  ## Queue a frontend request to clear the screen and draw all of it, as Vim's
  ## CTRL-L does.
  s.frontend.repaint = true

proc takeRepaintRequest*(s: EditorState): bool =
  ## Return and clear the pending repaint frontend request.
  result = s.frontend.repaint
  s.frontend.repaint = false

proc frontendSubscriptions*(s: EditorState): FrontendSubscriptions =
  ## Return the data subscriptions requested by an embedding frontend.
  s.frontendSubscriptionsState

proc `frontendSubscriptions=`*(s: EditorState, subscriptions: FrontendSubscriptions) =
  ## Replace the data subscriptions requested by an embedding frontend.
  s.frontendSubscriptionsState = subscriptions

proc `==`*(a, b: ViewPort): bool =
  ## Structural equality for ViewPort (ref object defaults to pointer comparison)
  if a.isNil and b.isNil:
    return true
  if a.isNil or b.isNil:
    return false
  a.topLine == b.topLine and a.topWrapOffset == b.topWrapOffset and
    a.detachedFromCursor == b.detachedFromCursor and a.leftCell == b.leftCell and
    a.width == b.width and a.height == b.height and a.x == b.x and a.y == b.y

proc resetViewportTop*(v: ViewPort, line = 0) =
  ## Move viewport to `line` and clear wrap offset (recomputed next frame).
  v.topLine = line
  v.topWrapOffset = 0
  v.detachedFromCursor = false

proc halfPageRows*(v: ViewPort, visibleHeight: int): int =
  ## The rows Ctrl-D/Ctrl-U scroll `v`, which shows `visibleHeight` rows of
  ## text: what a count gave them since its height last changed, else half of
  ## it, as Vim's 'scroll'.
  if v.halfPage.rows > 0 and v.halfPage.height == v.height:
    min(v.halfPage.rows, visibleHeight)
  else:
    max(1, visibleHeight div 2)

proc keepHalfPageRows*(v: ViewPort, rows: int) =
  ## A count to Ctrl-D/Ctrl-U: they scroll `rows` rows from now on.
  v.halfPage = (rows, v.height)

proc noteHeight*(v: ViewPort) =
  ## Once `v`'s height changes, Ctrl-D/Ctrl-U scroll half of it again, even
  ## when it changes back, as Vim's win_new_height resets 'scroll'.
  if v.halfPage.rows > 0 and v.halfPage.height != v.height:
    v.halfPage = (0, 0)

proc restoreViewportTop*(v: ViewPort, line, wrapOffset: int) =
  ## Restore viewport top with wrap offset.
  v.topLine = line
  v.topWrapOffset = wrapOffset
  v.detachedFromCursor = false

proc viewState*(v: ViewPort): ViewState =
  (v.topLine, v.topWrapOffset, v.leftCell)

proc restoreViewState*(v: ViewPort, view: ViewState) =
  v.restoreViewportTop(view.topLine, view.topWrapOffset)
  v.leftCell = view.leftCell

proc beep*(state: EditorState) =
  ## The command fails as Vim's beep_flush has it: the keys a register or
  ## mapping queued after it are dropped, and the typed ones still run.
  inc state.beepCount

proc statusMessage*(state: EditorState): string =
  ## Get the current status message
  state.statusMessageStr

proc `statusMessage=`*(state: EditorState, msg: string) =
  ## Set status message and automatically log non-empty messages
  state.statusMessageStr = msg
  if msg.len > 0:
    addMessageLog(msg)
    logDebug("editorMessage", msg)

proc failCommand*(state: EditorState, msg: string) =
  ## The command fails with `msg`, as a Vim error: what a register or mapping
  ## queued after it does not run (`beep`). A message that is no failure goes
  ## through `statusMessage=`.
  state.statusMessage = msg
  state.beep()

proc setStatusQuiet*(state: EditorState, msg: string) =
  ## Set the status message *without* the logging side effects of the
  ## `statusMessage=` setter (no addMessageLog / logDebug). Use this in tests
  ## and hot paths where the message should not be appended to the message log
  ## or the debug log.
  state.statusMessageStr = msg

const MaxStatusMessageLines* = 10
  ## Maximum lines for multi-line status messages to prevent viewport from disappearing

proc statusMessageLineCount*(state: EditorState): int =
  ## Count the number of lines in the status message
  ## Returns 0 if empty, otherwise count of lines (newlines + 1)
  if state.statusMessageStr.len == 0:
    0
  else:
    min(state.statusMessageStr.count('\n') + 1, MaxStatusMessageLines)

# Overlay accessors

proc hasOverlay*(state: EditorState): bool =
  ## Check if an overlay is currently active
  state.overlay.isSome

proc endTypingWait*(state: EditorState) =
  ## A key or a paste runs as a command of the focused window, which shows
  ## its own mode while typing waits for a window that can take it: typing
  ## ends there, as Vim's Escape would end the Insert it shows. Pointer input
  ## leaves the wait, as Vim's mouse in Insert.
  state.parkedTyping = none(ParkedTyping)

proc isCommandOverlay*(state: EditorState): bool =
  ## Check if command overlay is active
  state.overlay == some(okCommand)

proc isSearchOverlay*(state: EditorState): bool =
  ## Check if search overlay is active
  state.overlay == some(okSearch)

proc isRenameOverlay*(state: EditorState): bool =
  ## Check if rename overlay is active
  state.overlay == some(okRename)

proc isPickerOverlay*(state: EditorState): bool =
  state.overlay == some(okPicker)

proc overlayModeLabel*(state: EditorState): string =
  ## The open overlay's name on the status line; a picker's tells its Normal
  ## mode.
  if state.isPickerOverlay and state.picker.normal:
    PickerNormalLabel
  else:
    overlayLabel(state.overlay.get)

proc cancelPickerPending*(state: EditorState): bool =
  ## End the `d`, `c` or `g` a picker's Normal mode waits on, as an input that
  ## is not a key does. True if there was one.
  if state.isPickerOverlay and state.picker.pendingKeys.len > 0:
    state.picker.pendingKeys = ""
    return true

proc showsInsertCursor*(state: EditorState): bool =
  ## Insert mode, or a picker's query being typed at, not in its Normal mode.
  if state.isPickerOverlay:
    not state.picker.normal
  else:
    state.mode == EditorMode.Insert

proc commandLine*(state: EditorState): string =
  ## The open command line with its `:`, as the parser and the completion
  ## take it, or "" with none open.
  if state.isCommandOverlay:
    ":" & state.input.line.text
  else:
    ""

proc searchLine*(state: EditorState): string =
  ## The pattern typed at the open search prompt, or "" with none open.
  if state.isSearchOverlay: state.input.line.text else: ""

proc incrementalSearchLine*(state: EditorState): string =
  ## The pattern at the search prompt that 'incsearch' shows as it is typed.
  if state.input.search.incsearch: state.searchLine else: ""

proc stopListing(s: PickerSession) =
  ## Stop the listing of a picker that closed. A live search's next run,
  ## never shown, is dropped, so a resume searches again.
  if not s.run.isNil:
    s.run.stop()
  if not s.live.isNil and not s.live.next.isNil:
    s.live.next.abandon()
    s.live.next = nil

proc exitOverlay*(state: EditorState, kind: OverlayKind) =
  ## Close the `kind` overlay and return to the base mode. Another one, as a
  ## prompt a command run from it opened, stays. A picker keeps its query and
  ## becomes the one to resume.
  if state.overlay == some(kind):
    if kind == okCommand and state.onCommandLineClose != nil:
      state.onCommandLineClose()
    if kind == okPicker and state.picker != nil:
      state.picker.query = state.input.line.text
      # A resume takes the window it is run in, so the closed one can go.
      state.picker.origin = nil
      # Nor is what was read for the preview kept: a resume reads again.
      state.picker.preview.reads = @[]
      when not defined(moe.embedded):
        state.picker.preview.terminal = TerminalText()
      state.picker.stopListing()
      dropPreviewMatches()
      # The items and lists are the session's alone from here on.
      stopMatching(state.picker.matchState)
      state.lastPicker = state.picker
      state.picker = nil
    state.overlay = none(OverlayKind)
    state.input.line = PromptLine()

proc leaveOverlay(state: EditorState) =
  ## Close whatever overlay is open through `exitOverlay`, before another opens.
  if state.overlay.isSome:
    state.exitOverlay(state.overlay.get)

proc enterCommandOverlay*(state: EditorState, text = "") =
  ## Enter command mode overlay, on a line that starts as `text`, which does
  ## not count as typed.
  ## The base mode (Normal, Config, etc.) is preserved; Visual ends first, as
  ## in Vim.
  state.leaveVisual()
  state.leaveOverlay()
  state.overlay = some(okCommand)
  state.input.line = PromptLine(text: text, cursor: text.charLen)

proc noteSearchStart*(state: EditorState) =
  ## Remember where the cursor is and what the window shows as a search
  ## begins, which incsearch goes back to.
  state.input.search.startPos = state.cursor
  state.input.search.startView =
    if state.activeWindow.isNil or state.activeWindow.viewport.isNil:
      none(ViewState)
    else:
      some(state.activeWindow.viewport.viewState)

proc showSearchMatches*(state: EditorState) =
  ## End what :nohlsearch began, as Vim's set_no_hlsearch(FALSE).
  state.input.search.hlsearchTempDisabled = false

proc hideSearchMatches*(state: EditorState) =
  ## Hide the matches until the next search, 'hlsearch' staying on.
  state.input.search.hlsearchTempDisabled = true

proc setLastSearch*(state: EditorState, spec: SearchSpec) =
  ## Make `spec` the last search, which shows its matches.
  state.input.search.last = spec
  state.showSearchMatches()

proc enterSearchOverlay*(
    state: EditorState, direction: SearchDirection, count = 1, countGiven = false
) =
  ## Enter search mode overlay, for the `count`-th match (`3/foo`)
  ## The base mode (Normal, Config, etc.) is preserved
  # The prompt takes the message line, as Vim's command line does. Cleared
  # first, so an error closing the command line leaves shows.
  state.statusMessage = ""
  state.leaveOverlay()
  state.overlay = some(okSearch)
  state.input.search.direction = direction
  state.input.search.count = max(1, count)
  state.input.search.countGiven = countGiven
  state.input.line = PromptLine()
  state.noteSearchStart()

proc enterRenameOverlay*(state: EditorState, word: string, line, col: int) =
  ## Enter rename mode overlay
  ## The base mode (Normal) is preserved
  state.leaveOverlay()
  state.overlay = some(okRename)
  # Typing goes on at the end of the word, as input() with a default.
  state.input.line = PromptLine(text: word, cursor: word.charLen)
  state.renameState.originalWord = word
  state.renameState.cursorLine = line
  state.renameState.cursorColumn = col

proc enterPickerOverlay*(
    state: EditorState, session: PickerSession, query: string, origin: EditorWindow
) =
  ## Open `session` over `origin`, its query `query`.
  # The picker takes the message line, as the command line does. Cleared
  # first, so an error closing the command line leaves shows.
  state.statusMessage = ""
  state.leaveOverlay()
  # No resume reaches the last one now: this one takes its place as it
  # closes. Its items go at once.
  state.lastPicker = nil
  state.overlay = some(okPicker)
  session.origin = origin
  session.normal = false
  session.pendingKeys = ""
  state.picker = session
  state.input.line = PromptLine(text: query, cursor: query.charLen)

proc resumePickerOverlay*(state: EditorState, origin: EditorWindow): bool =
  ## Open the last picker closed again as it was left, over `origin`; false
  ## with none. An open one closes first, so it is the one taken back.
  state.leaveOverlay()
  let session = state.lastPicker
  if session.isNil:
    return false
  state.enterPickerOverlay(session, session.query, origin)
  true

proc baseMode*(state: EditorState): EditorMode =
  ## Get the base mode (the mode under the overlay)
  ## With overlays, state.mode always holds the base mode
  state.mode

when not defined(moe.embedded):
  func terminalSubMode*(state: ModeState): TerminalSubMode =
    ## Only for an `mskTerminal` state. The session's, as in Vim.
    if state.terminal.inTerminalNormal: tsmNormal else: tsmInput

  func isBrowsingTerminal*(win: EditorWindow): bool =
    ## Terminal-Normal: Normal mode, as in Vim, on a copy of the session's
    ## screen. Visual over it stays here. The mode says nothing of it.
    win.modeState.kind == mskTerminal and win.modeState.terminalSubMode == tsmNormal

  func hasTerminalJob*(win: EditorWindow): bool =
    ## In Terminal-Normal with a job still running to go back to. Over an ended
    ## one Insert is refused as on any read-only buffer, as in Vim.
    win.isBrowsingTerminal and win.modeState.terminal.exitCode.isNone

  proc returnToTerminalJob*(state: EditorState): bool =
    ## Insert in Terminal-Normal goes back to the job, as Vim's edit(), in
    ## every window on the session. False when there is none to go back to.
    ## `syncTerminalWindows` follows.
    let win = state.activeWindow
    result = win.hasTerminalJob
    if result:
      win.modeState.terminal.inTerminalNormal = false
      win.setMode(EditorMode.Terminal)
      win.cursor = BufferPosition(line: 0, column: 0)
      win.viewport.resetViewportTop()
      win.viewport.leftCell = 0

proc shownMode*(win: EditorWindow): EditorMode =
  ## The mode `win` is in to users: Terminal-Normal is Terminal's.
  when defined(moe.embedded):
    win.mode
  else:
    if win.mode == EditorMode.Normal and win.isBrowsingTerminal:
      EditorMode.Terminal
    else:
      win.mode

proc statusMode*(win: EditorWindow): StatusMode =
  ## What the status line of `win` shows it by.
  StatusMode(
    mode: win.shownMode,
    view: if win.modeState.kind in NormalModeViews: win.modeState.kind else: mskNone,
  )

proc showsListing*(win: EditorWindow): bool =
  ## Whether `win` shows a listing, whatever its mode.
  win.modeState.kind in ListingKinds

proc showsText*(win: EditorWindow): bool =
  ## Whether `win` shows a buffer's text in a mode that edits or browses it, so
  ## it is decorated. A Terminal-Normal window does.
  win.mode.isFileEditMode and not win.showsListing

proc shownBufferId*(win: EditorWindow): BufferId =
  ## What `win` shows, by the id a jump in it is recorded with: a viewer's
  ## listing, or else its tab.
  if win.viewerEntry.isSome: win.viewerEntry.get.listing else: win.tabBufferId

when not defined(moe.embedded):
  proc jobLine*(session: TerminalState): int =
    ## Where a window over the running job stands, as Vim keeps its cursor on
    ## the last line: the last line of the text the next refresh makes, counted
    ## before it takes away the rows cut from the top since the last one, so
    ## that it moves the line onto its row.
    session.grid.scrollbackDropped - session.text.dropped +
      max(0, session.grid.snapshotLen - 1)

proc jumpHere*(win: EditorWindow): JumpPosition =
  ## Where `win` stands, for a jump from it, as Vim's setpcmark.
  result = JumpPosition(
    bufferId: win.shownBufferId, line: win.cursor.line, column: win.cursor.column
  )
  when not defined(moe.embedded):
    if win.viewerEntry.isNone and win.modeState.kind == mskTerminal and
        not win.isBrowsingTerminal:
      result.line = win.modeState.terminal.jobLine
      result.column = 0

proc jumpHere*(s: EditorState): JumpPosition =
  ## Where the active window stands, for a jump from it.
  s.activeWindow.jumpHere

proc viewerMode*(kind: ModeStateKind): EditorMode =
  ## The mode a window showing a listing of `kind` starts in: Normal for one
  ## without a mode of its own.
  for mode in EditorMode:
    if mode.modeStateKind == kind:
      return mode
  EditorMode.Normal

proc debounceThreshold*(poll: DebouncedLspPoll): times.Duration =
  let shift = min(poll.rejectStreak, MaxLspDebounceBackoffShift)
  initDuration(milliseconds = poll.interval shl shift)

proc initDebouncedLspPoll*(interval: int64): DebouncedLspPoll =
  DebouncedLspPoll(
    lastUpdate: getMonoTime(),
    interval: interval,
    cursorLine: -1,
    cursorColumn: -1,
    contentVersion: -1,
  )

proc debounceElapsed*(poll: DebouncedLspPoll, now: MonoTime): bool =
  ## True once the (backoff-widened) debounce window since the last request
  ## has passed.
  now - poll.lastUpdate >= poll.debounceThreshold()

proc requestTargetChanged*(
    poll: DebouncedLspPoll, cursorLine, cursorColumn, contentVersion: int
): bool =
  ## True when the cursor or buffer content moved away from the target the
  ## last request was issued for.
  poll.cursorLine != cursorLine or poll.cursorColumn != cursorColumn or
    poll.contentVersion != contentVersion

proc shouldFireDebouncedPoll*(
    poll: DebouncedLspPoll, cursorLine, cursorColumn, contentVersion: int, now: MonoTime
): bool =
  ## Decide whether to fire a new request: something must have changed since
  ## the last one (change detection) and the debounce window must have passed.
  ## On consecutive rejects the window widens (exponential backoff) so a
  ## persistently failing server is retried at a slower cadence. Pure so it can
  ## be unit-tested without driving a live LSP server.
  poll.requestTargetChanged(cursorLine, cursorColumn, contentVersion) and
    poll.debounceElapsed(now)

proc markRequestIssued*(
    poll: var DebouncedLspPoll,
    cursorLine, cursorColumn, contentVersion: int,
    now: MonoTime,
) =
  ## Record the target and time of a request just sent, so change detection and
  ## the debounce window measure from it.
  poll.cursorLine = cursorLine
  poll.cursorColumn = cursorColumn
  poll.contentVersion = contentVersion
  poll.lastUpdate = now
