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

## Core buffer types: TextBuffer, BufferChange, FoldState, and supporting enums.

from std/strutils import contains, endsWith, find, startsWith

import std/[algorithm, deques, hashes, options, os, sequtils, tables, times, unicode]

import
  ../[encoding, highlight, logger, path_key, primitives, setting_issue, unicode_utils]
import ../types/[highlight_types, fold_join, fold_method]
when defined(moe.matter) or defined(features.moe.matter):
  import ../syntax/matter_backend
import ../buffer_backends/[gap_buffer, sqrt_decomp, rope, piece_table]
import cow_seq, seq_delta, span_edit, indent_fold, valid_utf8, row_ranges

export cow_seq, seq_delta, span_edit, indent_fold, row_ranges
export fold_join, fold_method
export
  path_key.FullName, path_key.`$`, path_key.`==`, path_key.`<`, path_key.hash,
  path_key.len

export
  CharacterEncoding, encodingToString, detectCharacterEncoding, BufferPosition,
  ColumnRange, VisualSelectionKind

# `BufferNotice` carries a `SettingIssue`, so notice readers need it too.
export SettingIssue, SettingIssueKind, toMessage, sameSetting

# The character model buffer columns are indexed with. Exported so
# `line.charLen` and `line.charSubStr` resolve through the same import.
export runeSizeAt, charLen, charSubStr, charToBytePos, byteToCharPos
export mayAbsorbAtSeam

type
  BufferId* = distinct int
    ## Unique identifier for a TextBuffer.
    ## Stable for the lifetime of a process (not persisted across restarts).
    ## `BufferId(0)` is reserved as the "unassigned" sentinel — `genBufferId`
    ## starts handing out ids from 1 so that a zero-initialized id can't
    ## accidentally collide with a real buffer.
    ## A detached buffer (`newTextBuffer`) takes one from -1 down.

  UnusualContentKind* = enum
    ## Content kind for warning control; kind change triggers re-warning.
    ucOrdinary ## Decoded cleanly and holds no NUL bytes
    ucBinary ## Decoded, but holds NUL bytes near the start
    ucRaw ## No encoding could decode it; bytes kept verbatim
    ucRawBinary ## Undecodable and holding NUL bytes

  BufferNoticeKind* = enum
    ## What a notice is about.
    bnContent ## What moe did with bytes it could not treat as ordinary text
    bnSetting ## A `.editorconfig` value moe did not apply
    bnReadError ## Reading stopped before the end; the buffer holds the part read
    bnUndoFile ## An undo history not read or not kept

  BufferNotice* = object
    ## Something the user should hear about a buffer. Holds the facts only;
    ## the wording belongs to whoever reports it.
    case kind*: BufferNoticeKind
    of bnContent:
      content*: UnusualContentKind
    of bnSetting:
      issue*: SettingIssue
    of bnReadError:
      error*: string
    of bnUndoFile:
      problem*: string

  LineMarkerKind* = enum
    ## Per-line marker classification stored in `TextBuffer.lineMarkers`.
    ## Renderer-side "empty" is represented by Option[LineMarkerKind] = none.
    GitAdded ## Line was added in git diff
    GitChanged ## Line was changed in git diff
    GitDeleted ## Line was deleted in git diff
    GitChangedAndDeleted ## Line was changed and deleted in git diff
    GitConflict ## Line is inside a git merge conflict block
    SyntaxError ## Syntax error indicator
    SyntaxWarning ## Syntax warning indicator
    SessionModified ## Line was modified in current session (cleared on save)
    SessionInserted ## Line was inserted in current session (cleared on save)
    Bookmark ## Line has a bookmark

  ConflictMarkerKind* = enum
    ## Classification of a line with respect to a git merge conflict block
    cmkNone ## Line is outside any conflict block
    cmkStartMarker ## The `<<<<<<<` marker line
    cmkOurs ## Line between `<<<<<<<` and `=======` (or `|||||||`)
    cmkBaseMarker ## The `|||||||` marker line (diff3 style only)
    cmkBase ## Line between `|||||||` and `=======` (diff3 style only)
    cmkSeparator ## The `=======` marker line
    cmkTheirs ## Line between `=======` and `>>>>>>>`
    cmkEndMarker ## The `>>>>>>>` marker line

  ConflictBlock* = object
    ## A single git merge conflict block (from `<<<<<<<` through `>>>>>>>`)
    startLine*: int ## Line index of `<<<<<<<`
    baseMarkerLine*: Option[int] ## Line index of `|||||||` (diff3 only)
    separatorLine*: int ## Line index of `=======`
    endLine*: int ## Line index of `>>>>>>>`
    oursLabel*: string ## Label after `<<<<<<<` (e.g. "HEAD")
    theirsLabel*: string ## Label after `>>>>>>>` (e.g. branch name)

  BufferDiagnosticSeverity* = enum
    bdsError = 1
    bdsWarning = 2
    bdsInformation = 3
    bdsHint = 4

  BufferDiagnostic* = object
    startLine*, startCol*: int
    endLine*, endCol*: int
    severity*: BufferDiagnosticSeverity
    message*: string

  DiagnosticSource* = enum
    dsrcLsp ## The language server's publish
    dsrcSyntaxCheck ## The syntax checker run on save

  DiagnosticReport* = object ## One source's latest diagnostics, in start order.
    items*: seq[BufferDiagnostic]
    owner*: string ## Who made the report, such as the language server's id

  BufferDiagnostics* = array[DiagnosticSource, DiagnosticReport]

  AwaitedReport = object ## Edits since the text an in-flight report was made from.
    id: int ## 0 when none is awaited
    edits: seq[SpanEdit]

  LineModificationKind* = enum
    lmkUnmodified ## Line has not been modified since last save
    lmkModified ## Line content was changed since last save
    lmkInserted ## Line was inserted since last save

  FoldSource* = enum
    fsManual ## Created by the user (e.g. the `zf` command)
    fsLsp ## Provided by an LSP server (textDocument/foldingRange)
    fsIndent ## Derived from the indent of the lines ('foldmethod' indent)

  FoldFlag* = enum
    ## Whether a fold is open, as Vim's fd_flags.
    ffOpen ## Open by hand
    ffClosed ## Closed by hand
    ffLevel ## As 'foldlevel' puts it, it and the folds in it: Vim's FD_LEVEL

  IndentFoldKey* = object
    ## The indent options the indent folds were made with, which the edits
    ## keep them up to date with. `synced` false: not made yet.
    synced*: bool
    shiftWidth*: int
    tabStop*: int
    stale*: bool
      ## Left as they were across text a substitute preview wrote, so the
      ## next change makes them all again.

  EditAnchor* = object
    ## The line the cursor was on as a key began, moved with the text and -1
    ## once deleted, and whether the key changed the buffer.
    line*: int
    edited*: bool

  Fold* = object ## Represents a foldable region of text (vim-like manual folding)
    startLine*: int # Fold start line (0-based, inclusive)
    endLine*: int # Fold end line (0-based, inclusive)
    flag*: FoldFlag ## Whether it is open; see `foldsClosed` for whether it is drawn so.
    collapsedText*: Option[string] # Custom text to display when collapsed (from LSP)
    source*: FoldSource # Origin of this fold (manual or LSP)

  FoldIndex = object
    ## What follows from the folds, made when first read after they change.
    shapeGen: int ## `FoldState.shapeGen` `parent` and the rest were made for
    parent: seq[int] ## The fold each is right in, -1 for none
    depth: seq[int] ## 1 for a fold in no other
    subtreeEnd: seq[int] ## The index past the last fold in it
    closedFor: tuple[shapeGen, flagGen, level: int] ## What `closed` was made for
    closed: seq[bool]

  FoldState* = object
    ## The folds of a buffer, sorted by startLine, outer-first on ties, and
    ## never crossing. Changed only through the procs here, so what follows
    ## from them (`FoldIndex`) stays in step.
    items: seq[Fold]
    level*: int
      ## Vim's 'foldlevel', set by zr/zm/zR/zM. An undo puts back only the
      ## folds, leaving it alone as Vim does.
    disabled*: bool
      ## Vim's 'nofoldenable': every fold is drawn open, keeping its flag. Set
      ## by zn and zi, cleared by the commands that close a fold.
    indentKey*: IndentFoldKey
    shapeGen: int ## Changes with the ranges and the number of the folds
    flagGen: int ## Changes with their flags
    index: ref FoldIndex ## Shared by copies, which tell it apart by the gens

  FoldSnapshot* = object
    ## The folds and the indent options they were made with, which a rollback
    ## puts back together, leaving 'foldlevel' alone.
    folds: seq[Fold]
    indentKey: IndentFoldKey

  SearchMatch* = enum
    ## How a search pattern matches.
    smRegex ## As a regex (/ and ? and a typed :s)
    smLiteral ## As it is (g* and g#)
    smWord
      ## As it is, a word character at either end starting or ending a word, as
      ## the `\<` and `\>` Vim's * and # put around a keyword

  SearchCountKey* = object ## What a count is of
    pattern*: string
    ignorecase*: bool
    match*: SearchMatch

  MatchWalkPlace* = object ## Where a walk over a line's matches goes on from
    pos*, valid*, col*: int ## Bytes in the line and in its valid text, and the column
    next*: int ## Where a regex looks on from, in the valid text
    free*: int ## The first column a literal match may start at
    prev*, prevBase*: Rune ## The character before, and the base it is part of

  HeldLine* = object ## A line a count walks over several frames
    index*: int ## -1 for none
    shared*: SharedLine ## nil once let go: `hold` takes it again

  SearchCountCache* = object ## The matches of a search counted so far
    contentVersion*: int
    key*: SearchCountKey
    before*: seq[int] ## The matches before each line counted, and after the last
    line*: HeldLine ## The line being counted
    place*: MatchWalkPlace ## Where it goes on
    lineCount*: int ## The matches on it before `place`
    at*: HeldLine ## The cursor's line
    atPlace*: MatchWalkPlace ## Where the walk over it goes on
    atStarts*: seq[int] ## The columns its matches before `atPlace` start at
    atDone*: bool ## Whether that walk has gone through it, or it has no match to walk to

  SharedLine* = ref object
    ## A copy of a line, its `text` never changed once made, so its readers
    ## can share it.
    text: string
    valid: string # `toValidUtf8` of `text` when it differs, else empty
    checked: bool # Whether `valid` is worked out
    searched: bool # Whether `searchable` was read since the frame began
    chars: int # `charLen` of `text`, -1 until counted

  SharedLongLine = object ## A long line `sharedLine` keeps
    buffer: BufferId
    index: int
    contentVersion: int
    line: SharedLine
    read: bool ## Whether `sharedLine` gave it since the frame began
    drawn: bool ## Whether the last frame read it: `passingSharedLine` keeps it

  BufferEditorConfig* = object
    ## Per-buffer EditorConfig overrides (from .editorconfig files)
    tabStop*: Option[int]
    shiftWidth*: Option[int]
    expandTab*: Option[bool]
    trimTrailingWhitespace*: Option[bool]

  LocalIndent* = object ## What `:set` gave this buffer, until `:e` or `:q!` rereads it
    tabStop*: Option[int]
    shiftWidth*: Option[int]
    softTabStop*: Option[int]
    expandTab*: Option[bool]

  LineEnding* = enum
    LF
    CRLF
    CR

  BufferBackend* = enum
    GapBuffer # Best for small to medium files
    SqrtDecomp # Sqrt decomposition - O(√n) random access, good for large files
    Rope # B-tree rope - O(log n) operations
    PieceTable # Piece tree (Red-Black Tree) - O(log n) operations

  UndoFileWarning* = enum ## What the undofile tells the user of once per buffer.
    ufwNotRead
    ufwNewerForm
    ufwBroken
    ufwWriteFailed
    ufwNotUndoFile
    ufwNotOwner
    ufwCheckFailed
    ufwCutShort
    ufwOverLimit

  BufferChangeKind* = enum ## Undo/Redo system types
    ckInsertText
    ckDeleteText
    ckInsertLine
    ckDeleteLine
    ckDeleteRange
    ckReplaceLine # Line content replaced
    ckReplaceLines # A span of lines swapped for another, as one change
    ckTransaction # Transaction containing multiple changes
    ckSnapshot # PieceTable O(1) snapshot undo/redo

  NamedMarks* = array['a' .. 'z', Option[BufferPosition]]

  SavedMark* = tuple[name: char, pos: BufferPosition]

  WantedColumn* = object
    ## The column vertical moves aim for, as Vim's curswant: `cell` counted
    ## from the line start (`LineEnd` after `$`), or -1 for the cursor's; and
    ## after gj and gk with lines wrapped, the screen cell they aim for, which
    ## `cell` stands for on the line it was kept on, or -1. A cell past a
    ## row's end, where a character too wide for it went to the next row, has
    ## no `cell` of its own. Keep and restore the two together.
    cell*: int = -1
    screenCell*: int = -1

  VisualArea* = object
    ## The last Visual selection, for `gv`. Like Vim's it follows lines
    ## inserted and deleted around it but keeps its columns.
    start*: BufferPosition ## The anchor
    cursor*: BufferPosition ## The end the cursor was on
    kind*: VisualSelectionKind
    wanted*: WantedColumn
      ## The column vertical moves aimed for, as Vim's vi_curswant. `LineEnd`
      ## keeps a block following each line's end.

  OpenLine* = enum
    ## How a multi-line insert meets its line; decides rows saved for undo, as
    ## in Vim.
    olNone ## It breaks that line or goes into it
    olBelow ## Whole lines opened below that line, which stays as it was: `o`, `p`
    olAbove ## Whole lines opened above it: `O`, `P`

  LineShift* = object
    ## `delete` rows at `start` became `insert` rows; `start` indexes the
    ## text before.
    start*: int
    delete*: int
    insert*: int

  ReloadChangeList* = object
    ## How a reload moved the changelist, for undo/redo to move it back.
    shifts*: seq[LineShift]
    before*, after*: seq[BufferPosition] ## The changelist either side of it.
    adds*: int ## `changeListAdds` when it landed.

  ReplacedRows* = enum
    ## What a ckReplaceLines change does to the rows it swaps.
    rrKeep
      ## The rows both sides share keep their identity, so what is attached
      ## to them stays.
    rrFilter
      ## The old rows are given up as Vim's filter gives them up: its output
      ## goes in below them, the marks on as many old rows as it has lines
      ## move onto it, and the old rows go.
    rrRewrite
      ## The old rows are given up at once: the named marks on them go, the
      ## last Visual area, the jump list and other windows' cursors keep the
      ## rows both sides share, and the folds stay on the rows.

  LineHunk* = object ## One span of lines a ckReplaceLines change swapped.
    start*: int ## Its first row after the hunks above; the same row after the change.
    oldText*: seq[string]
    newText*: seq[string]

  BufferChange* = object
    savedModifiedLines*: seq[LineModificationKind]
      ## Pre-mutation modifiedLines snapshot for undo/redo (non-PieceTable, 1 byte per line)
    savedLineMarkers*: CowSeq[Option[LineMarkerKind]]
      ## Pre-mutation lineMarkers snapshot for undo/redo (non-PieceTable)
    startSeq*: int
      ## changeSeq value BEFORE this entry was applied. undo() restores changeSeq
      ## to this so a transaction collapsing N mutations is reverted atomically.
    endSeq*: int
      ## changeSeq value AFTER this entry was applied. redo() restores to this.
    id*: int64
      ## Monotonic identity for this undo-tree node, assigned on push and
      ## preserved across undo/redo. Inner transaction changes carry 0; only
      ## the wrapper that lands on undoStack gets an id. 0 = initial state.
    textIdBefore*: int64
      ## `TextBuffer.textId` of the text without this entry; `UnknownTextId`
      ## when no text is known to be it.
    textIdAfter*: int64 ## `TextBuffer.textId` of the text with this entry.
    marksAcross*: seq[SavedMark]
      ## The named marks set on the side undo or redo of this entry leads to,
      ## as Vim's uh_namedm: put back then, and swapped for those set until
      ## then. Unused on the changes inside a transaction.
    isReload*: bool ## This entry is a reload that landed as an edit.
    reloadChangeList*: ref ReloadChangeList ## nil unless a reload.
    reloadChargeLines*: int
      ## Lines this entry holds against the undoable-reload budget, refunded
      ## when it leaves history. Non-zero only for a reload.
    reloadChargeBytes*: int ## Bytes this entry holds against the undoable-reload budget.
    visualAcross*: ref VisualArea
      ## `lastVisual` on the other side of this entry, nil for none; undo/redo
      ## swap the two as Vim does, so undoing an edit restores the area it was
      ## made with. Boxed because inner transaction changes never set it.
    time*: int64 ## When it was made, in Unix seconds, for the undofile; 0 for unknown.
    case kind*: BufferChangeKind
    of ckInsertText:
      insertPos*: BufferPosition
      insertText*: string
      insertColDelta*: int
        ## Columns the line gained, recorded at edit time where the line before
        ## the insertion is in hand: a lead byte completed over the insertion
        ## cannot be re-derived from `insertText` alone. 0 for a multi-line
        ## insert, where subscribers move whole rows instead.
      insertByteOffset*: int
        ## Byte in the line the text was written at; after the insertion,
        ## walking `insertPos.column` characters no longer lands on it.
      insertSplitTailLen*: int
        ## Characters after `insertPos.column`, recorded at edit time: the
        ## mutated buffer cannot tell them from the inserted text.
      insertOpenLine*: OpenLine
    of ckDeleteText:
      deletePos*: BufferPosition
      deletedText*: string
      deleteColDelta*: int
        ## Columns the line lost, recorded at edit time where both the line
        ## before and after the deletion are in hand; `deletedText` alone
        ## cannot account for a lead byte that completed over the hole.
      deleteByteOffset*: int
        ## Byte in the line the text was removed from, recorded because the
        ## merged line may count its columns differently.
    of ckInsertLine:
      insertLineIdx*: int
      insertLineText*: string
    of ckDeleteLine:
      deleteLineIdx*: int
      deletedLineText*: string
    of ckDeleteRange:
      deleteStartPos*: BufferPosition
      deleteEndPos*: BufferPosition
      deletedRangeText*: string
      deleteJoinedNextLine*: bool
        ## True when the range consumed `deleteEndPos.line + 1`. Subscribers
        ## shift side arrays by `(endLine - startLine + 1)` in that case.
      deleteRangeByteOffset*: int
        ## Byte on `deleteStartPos.line` the range started at, recorded like
        ## `deleteByteOffset`: the deletion can change how columns count.
      deleteRangeColDelta*: int
        ## Columns lost by an intra-line deletion. Zero for multi-line ranges.
    of ckReplaceLine:
      replaceLineIdx*: int
      replaceLineOldText*: string
      replaceLineNewText*: string
    of ckReplaceLines:
      replaceLinesHunks*: seq[LineHunk] ## The spans swapped, top down.
      replaceLinesColumn*: int ## Where the rewrite starts on its first line
      replaceLinesRows*: ReplacedRows
      replaceLinesSavedBookmarks*: seq[int]
        ## Bookmarks before the spans were rewritten; a row that leaves takes
        ## its bookmarks, and undo only puts blank rows back, so restore
        ## wholesale.
      replaceLinesRestored*: bool
        ## Read from the undofile: undo and redo check the text against the
        ## hunks first, the line arrays follow the hunks, the bookmarks stay,
        ## and the rows below are the session's.
      replaceLinesCursor*: Option[BufferPosition] ## Where undo puts the cursor, if read
      replaceLinesSavedRows*: seq[RowSpan]
        ## The rows undo and redo move the folds and the like across, in redo
        ## order, if read.
      replaceLinesNotedRows*: seq[int] ## The rows they put on the changelist, if read
    of ckTransaction:
      transactionChanges*: seq[BufferChange]
      transactionDescription*: string
      transactionCursorPos*: Option[BufferPosition]
      transactionRows*: Option[seq[RowSpan]]
        ## The rows saved as Vim's u_save does, once for all of
        ## `transactionChanges`: undo and redo move the folds, the named marks,
        ## the last Visual area and the jump list across these instead of each
        ## change's. None on a transaction inside another, which saves them, and
        ## on joined undo entries, which each have their own.
      transactionNotedRow*: Option[int]
        ## The row undo and redo put on the changelist instead of each change's.
    of ckSnapshot:
      snapshotData*: PieceTableSnapshot
      snapshotCursorPos*: BufferPosition
      snapshotLineMarkers*: CowSeq[Option[LineMarkerKind]]
        ## COW-shared so a long undo history of snapshots that don't touch
        ## markers references one frozen array instead of a per-edit copy.
      modifiedLinesDelta*: SeqDelta[LineModificationKind]
        ## Bidirectional per-line delta vs the pre-mutation state, so the entry
        ## keeps O(changed lines) instead of a full O(lines) copy. The piece
        ## tree restore is absolute; only this side array is delta-encoded.
      snapshotBookmarks*: seq[int]
        ## Restored wholesale like snapshotLineMarkers;
        ## the non-snapshot line-op branches shift via adjustBookmarksFor*.
      snapshotEdits*: CowSeq[SpanEdit]
        ## Replaced text, in order, for diagnostics to follow across undo and
        ## redo. Shared with the inverse entry.
      snapshotRows*: CowSeq[RowSpan]
        ## Rows each change rewrote, in order, for the folds, the named marks,
        ## `lastVisual` and the jump list. Shared like `snapshotEdits`.
      snapshotNotedRows*: CowSeq[int]
        ## Rows undo and redo put on the changelist, in order, as the other
        ## backends note them. Shared like `snapshotEdits`.
      snapshotRanges*: CowSeq[RowRange]
        ## The rows the change rewrote, as `rowsOf` gives them, for the
        ## undofile to read from the states either side. Shared like
        ## `snapshotEdits`.

  InsertOutcome* = object ## What an insertion did to the line it landed on.
    insertEnd*: BufferPosition ## Just past everything that was written.
    cursor*: BufferPosition ## Where a cursor following the insertion belongs.
    colDelta*: int ## Columns the line gained (0 for a multi-line insert).
    byteOffset*: int ## Byte in the line the text was written at.

  EditFollower* = enum
    ## What sits on the text and follows it across edits.
    efSemantic ## The language server's semantic token overlay
    efFolds
    efEditAnchor ## `editAnchor`
    efBookmarks
    efNamedMarks
    efLastVisual
    efLineArrays ## `lineMarkers` and `modifiedLines`
    efDiagnostics
    efRowsMoved
      ## What the editor keeps by row, through `rowsMovedHook`: the jump list,
      ## the tab lines and the other windows on the buffer

  BufferFileReadHook* = proc(b: TextBuffer) {.closure.}
    ## Called whenever `lastLoadedContent` is taken from the file: the buffer
    ## just read it, or wrote it.

  BufferRowsMovedHook* = proc(b: TextBuffer, move: RowMove) {.closure, raises: [].}
    ## Called whenever an edit or undo/redo moves rows, so positions kept
    ## outside the buffer follow its text.

  BufferRowsRestore* = proc() {.closure, raises: [].}
    ## Puts back the positions a `BufferRowsSaveHook` saved.

  BufferRowsSaveHook* = proc(b: TextBuffer): BufferRowsRestore {.closure, raises: [].}
    ## Saves the positions `BufferRowsMovedHook` moves, for a rolled back
    ## transaction to put back as it found them.

  BufferChangeMadeHook* =
    proc(b: TextBuffer, change: BufferChange) {.closure, raises: [].}
    ## Called as each change is made and recorded, the text then being the
    ## one right after it (`change.textIdAfter`). Undo, redo and the edits
    ## that keep no undo do not call it; a reload that can be undone does.

  BufferContentReplacedHook* = proc(b: TextBuffer) {.closure.}
    ## Called once whenever the buffer's contents are replaced wholesale from
    ## disk. Unlike the row/col remap stream, which describes edits, a
    ## replacement invalidates positions rather than remapping them.

  UndoFileLimits* = object
    entries*: int
    bytes*: int ## Of the entries as written, the header not counted

  ContentFingerprint* = object
    ## Identity of the exact bytes last read from, or written to, the file.
    ## The size travels with the hash so a collision cannot pass as a match.
    size*: int
    hash*: Hash

  FileObservation* = enum
    ## Path lookup result. Only `fileObservedAbsent` treats a later file as a change.
    fileNeverObserved ## Never looked, or the look failed.
    fileObservedAbsent ## Looked, and nothing was there.
    fileObservedPresent ## Looked, and this is what was there.

  FileStamp* = object
    ## On-disk identity at one instant. A load stamps this before reading.
    case observed*: FileObservation
    of fileObservedPresent:
      modTime*: Time
      size*: int64 ## Same stat as `modTime`; catches sub-timestamp rewrites.
      dev*: uint64 ## With `ino`, a replacement that reuses mtime/size still differs.
      ino*: uint64 ## Zero when unresolvable; such stamps only match on the stat halves.
    else:
      discard

  DiskChange* = enum
    ## How the file at a buffer's path compares with its baseline.
    diskUnknown ## No usable baseline, or the file cannot be checked now.
    diskUnchanged
    diskChanged ## Present both times, but no longer the same file.
    diskAppeared ## Absent at baseline; something is there now.
    diskVanished ## Present at baseline; gone now.

  WriteRefusal* = enum
    ## Why a write to a path is refused.
    writeAllowed
    writeRefusedChangedOnDisk ## The file changed since the buffer read it.
    writeRefusedUnreadFile ## Own file, but nothing here has read it.
    writeRefusedUnverifiedFile
      ## Own file with content on disk that could not be checked.
    writeRefusedHeldByAnotherBuffer ## Another buffer in this session holds the file.
    writeRefusedTargetExists ## Another path, and a file is already there.

  BufferTransaction* = object ## Transaction for grouping multiple changes
    changes*: seq[BufferChange]
    description*: string
    startSeq*: int # changeSeq at the start of transaction
    startTextId*: int64 ## `textId` at the start
    lastTextId*: int64 ## `textId` after its last recorded change, or at the start
    chained*: bool
      ## Each recorded change began from the text the one before left, the
      ## first from the start: undoing them all gives the start back.
    cursorPos*: Option[BufferPosition] # Cursor position before the transaction
    changedAt*: Option[BufferPosition]
      ## Where the changelist puts it, when not at its first change.
    rows*: seq[RowSpan] ## The rows its changes saved, in order
    typing*: bool ## Insert or Replace types in it: see beginTyping.
    settled*: int ## How many of `rows` no longer grow.
    unsaved*: bool ## The edits going on save no rows: see withoutSavingRows.
    namedMarksBefore*: NamedMarks
    lastVisualBefore*: Option[VisualArea]
    foldsBefore*: FoldSnapshot ## Restored by a rollback

  BufferStorage* = object
    ## The text backend, held by value on TextBuffer. Keeping the variant
    ## discriminant here instead of directly on TextBuffer makes a backend swap a
    ## single whole-field reassignment (`b.storage = BufferStorage(kind: …)`) that
    ## resets only the backend branch — no FieldDefect, and no whole-object rebuild
    ## that would clobber every sibling field. Embedded by value, so
    ## `b.storage.gapBuffer` costs the same as a direct field access (no extra
    ## pointer chase on the insert/delete/charAt hot path).
    case kind*: BufferBackend
    of GapBuffer:
      gapBuffer*: GapBuffer
    of SqrtDecomp:
      sqrtDecomp*: sqrt_decomp.SqrtDecomp
    of Rope:
      rope*: rope.Rope
    of PieceTable:
      pieceTable*: piece_table.PieceTable

  ChangeListMode* = enum
    ## How the changes made now go on the changelist.
    clmEach ## Each adds its position.
    clmKept ## None adds one, as under Vim's `:keepjumps`.
    clmBlock ## They add one between them, the last's; none added yet.
    clmBlockHeld ## As clmBlock, the block's position added: the next moves it.

  TextBuffer* = ref object
    id*: BufferId # Unique buffer identifier
    ffname: Option[FullName]
      ## The full name (Vim's b_ffname): see `fullName`. Read by `fullPath`,
      ## set only by `takeName`.
    sfname: string
      ## The name shown (Vim's b_sfname): as given until `shortenName`.
      ## Read by `bufferName`; empty shows the full name.
    displayName*: Option[string]
      # Overrides the tab label when set (used for Terminal buffers, etc.).
      # Skips the `[+]` modified mark.
    matchAliases*: seq[string] = @[]
      # Stable `:b` keys (e.g. a Terminal's command), independent of the
      # display label. Presentation must never define these.
    readOnly*: bool
    isUtilityBuffer*: bool
      # Rendered listings (filer, file tree, recent files): no decorations, and
      # never read or written as the file at `fullPath`.
    rowKeys*: seq[string]
      ## What each row of a listing stands for, whatever its text says, so a
      ## redraw tells the rows that stay from new ones. Empty when unknown.
    lineEnding*: LineEnding
    encoding*: CharacterEncoding
    hasBom*: bool # BOM stripped on load, re-emitted on save (UTF-8/16/32)
    hasBinaryContent*: bool
      ## A NUL byte was found near the start of the file on load. The bytes
      ## are kept and saved back verbatim, but line-oriented editing will not
      ## do what the user expects, so the open is announced.
    endOfLine*: bool # Whether file should end with newline
    keepRaw*: bool
      ## Raw bytes no reading accepted (bad UTF-8, or a refused UTF-16/32
      ## decode); no transforms allowed. Volatile; re-derived on every load.
    fileBaseline*: FileStamp
      ## File state at last read/write; compared against a fresh lookup.
    lastLoadedContent*: Option[ContentFingerprint]
      ## Fingerprint of the bytes the buffer was last built from or saved as.
      ## `none` reads as "assume the file differs".
    externalModWarned*: bool
      ## Whether the reload watcher already reported the change (reset on load/save).
    externalDeleteWarned*: bool
      ## Whether the reload watcher already reported the file's deletion
      ## (reset on load/save, or when the file reappears).
    autoSaveSkipWarned*: bool
      ## Whether auto save already reported skipping this buffer (reset on load/save).
    undoFileWarned*: tuple[path: string, warnings: set[UndoFileWarning]]
      ## What the user was already told of the undofile at `path`, until a
      ## write that goes well.
    undoFileInUse*: tuple[path: string, stamp: FileStamp]
      ## The undofile this history was last read from or written to, as it was
      ## then; "" for none.
    reloadDeferred*: bool
      ## An external change was detected while an edit group was open. The
      ## reload runs as soon as the group closes, not at the next poll.
    pendingNotices*: seq[BufferNotice]
      ## Not yet reported to the user. Filled where the fact appears, drained
      ## when a window first shows the buffer.
    settingIssues*: seq[SettingIssue]
      ## `.editorconfig` issues as of the last apply, to tell a new issue from
      ## an already reported one.
    reportedContentKind*: UnusualContentKind
      ## Content kind already queued (`ucOrdinary` = none). Re-queued when the
      ## kind changes.

    # Undo/Redo stacks (using Deque for O(1) operations at both ends)
    undoStack*: Deque[BufferChange]
    redoStack*: Deque[BufferChange]
    reloadUndoLines*: int
      ## Lines charged by reload undo entries since the history was last
      ## dropped (replaced + inserted). History is unbounded, so reloads have
      ## a budget of their own.
    reloadUndoBytes*: int
      ## Byte counterpart of `reloadUndoLines`, for files of a few very long
      ## lines.

    # Pre-mutation modifiedLines snapshot (for non-PieceTable undo/redo)
    pendingModifiedLinesSnapshot*: seq[LineModificationKind]
    hasPendingModifiedLinesSnapshot*: bool

    # Pre-mutation lineMarkers snapshot (for non-PieceTable undo/redo)
    pendingLineMarkersSnapshot*: CowSeq[Option[LineMarkerKind]]
    hasPendingLineMarkersSnapshot*: bool

    # Change sequence tracking for modified flag
    changeSeq*: int # Current change sequence number
    nextChangeId*: int64
      ## BufferChange.id counter. Never reset, so an id names one change for
      ## the buffer's whole life. First id = 1.
    historyResets*: int
      ## Times a wholesale load dropped the undo history. Tells a change-less
      ## state before one from the same state after.
    textId*: int64
      ## Names the text as it is. Every write gives a new one; only a way
      ## back known to give an earlier text exactly (an undo from the text its
      ## entry left, a snapshot restore, a write taken back whole) gives that
      ## text's id back. Two equal ids are the same text.
    savedTextId*: int64 ## `textId` at the last save or load.
    saveGeneration*: uint64
      ## Advanced when the saved text is recorded, so a no-undo swap can tell
      ## a save made while it was applied from the one it started with.
    baseTextId*: int64 ## `textId` the history starts from, at its last drop.
    nextTextId: int64
    editTextIdBefore: int64
      ## `textId` before the edit in progress, from captureSnapshotIfNeeded;
      ## its change records it.
    pendingSnapshotTextId*: int64 ## `textId` of the text in `pendingSnapshot`.

    contentVersion*: int
      ## Monotonic content generation. Advanced via `advanceContentVersion` on
      ## every content-changing op (including the no-undo preview mutators that
      ## bypass `changeSeq`) and never reset or rolled back, so unlike `changeSeq`
      ## (which undo restores and reload resets to 0) it uniquely identifies a
      ## buffer's content across its lifetime. Use this, not `changeSeq`, as a
      ## cache-invalidation key. The backend write primitives advance it
      ## before they write, so a write that fails part way still moves it.

    # Transaction support
    currentTransaction*: Option[BufferTransaction]
    inTransaction*: bool

    # PieceTable snapshot support for O(1) undo/redo
    pendingSnapshot*: Option[PieceTableSnapshot]
    pendingSnapshotMarkers*: CowSeq[Option[LineMarkerKind]]
    pendingSnapshotModifiedLines*: seq[LineModificationKind]
    pendingSnapshotBookmarks*: seq[int]
    pendingSnapshotEdits*: seq[SpanEdit] ## Replaced text since the snapshot
    pendingSnapshotNotedRows*: seq[int] ## Rows to note since the snapshot

    # Sidebar markers for git diff and conflicts
    lineMarkers*: CowSeq[Option[LineMarkerKind]]

    # Git merge conflict ranges (populated by git_conflict.scanBufferForConflicts)
    conflictBlocks*: seq[ConflictBlock]
    conflictsScannedAt*: Option[int]
      ## `contentVersion` when last scanned for conflict markers.

    # Modified line tracking (session-based, cleared on save)
    modifiedLines*: seq[LineModificationKind]
      # How each line was modified since last save

    # Wholesale content replacement subscriber. A single slot, so registering
    # the buffer twice cannot accumulate duplicates.
    contentReplacedHook: BufferContentReplacedHook
    fileReadHook: BufferFileReadHook ## A single slot, like the one above.
    changeMadeHook: BufferChangeMadeHook ## A single slot, like the one above.
    rowsMovedHook: BufferRowsMovedHook ## A single slot, like the one above.
    rowsSaveHook: BufferRowsSaveHook ## Installed with `rowsMovedHook`.
    rowsRestore: BufferRowsRestore
      ## What a rollback of the open transaction puts back, saved just before
      ## its first row move reached `rowsMovedHook`.
    rowMovesStopped: int
      ## While positive, row moves do not reach `rowsMovedHook`: a
      ## `replacingSpan` or a rollback is under way.
    rowsHeld: int
      ## While positive, undo and redo of a change do not move what sits on
      ## rows: a transaction with `transactionRows` moves it once.

    # Syntax highlighting
    highlight*: Highlight # Syntax highlighting for this buffer
    language*: SourceLanguage
      ## The file's language (Vim's 'filetype'): hooks, indent and QuickRun
      ## go by it, and highlighting too unless `syntaxOverride` is set.
    syntaxOverride*: Option[SourceLanguage]
      ## The language `:set syntax=` picked, as Vim's buffer-local 'syntax'.
      ## Change it through `setSyntaxLanguage`, which drops the stale caches.
    highlightNeedsUpdate*: bool # Flag to track if highlight needs regeneration
    incrementalHighlight*: IncrementalHighlight # Incremental highlighting cache
    reservedWords*: seq[ReservedWord] # Reserved words to highlight (TODO, NOTE, etc.)
    maxHighlightLineLength*: int
      # Per-line tokenization cap in runes (synmaxcol). 0 = unlimited.
    highlightBackend*: HighlightBackend
      ## Requested syntax backend; unavailable optional backends fall back safely.
    when defined(moe.matter) or defined(features.moe.matter):
      matterGrammarSet*: MatterGrammarSet
        ## Explicit grammar collection shared with other buffers in the editor.

    # Change list (tracks positions where changes were made, like Vim's changelist)
    changeList*: seq[BufferPosition]
    changeListPos*: int
      ## Where `g;` / `g,` stand, like Vim's w_changelistidx but one per
      ## buffer: the change they went to, or one past the newest after a
      ## change.
    changeListAdds*: int
      ## Positions ever added, to tell the ones a reload saw from later ones.
    changeListNewChange*: bool
      ## As Vim's b_new_change: the newest change added no position, so an
      ## undo of it adds one rather than moving the newest.
    changeListMode*: ChangeListMode

    # Line folding state (vim-like manual folding)
    foldState*: FoldState
    foldMethod*: FoldMethod
      ## Vim's 'foldmethod'. With `fmIndent` the folds are made from the text,
      ## first by `syncIndentFolds` and then again around each change, keeping
      ## only whether each is open.
    editAnchor*: Option[EditAnchor]

    # Bookmarks (sorted list of bookmarked line numbers)
    bookmarks*: seq[int]
    namedMarks*: NamedMarks
    lastVisual*: Option[VisualArea] ## Reselected by `gv`

    searchCounts*: array[2, SearchCountCache]
      ## Kept by `countMatches`: the last search's and the one being typed
    recentSearchCount*: int ## The one of `searchCounts` counted last
    diagnostics*: BufferDiagnostics
    awaitedReports: array[DiagnosticSource, AwaitedReport]
    diagnosticsDirty*: bool
      ## Set when LSP diagnostics change or move; cleared by `updateHighlight`
      ## after rebuilding the overlay. Lets other ticks skip the rebuild.
    decorationVersion*: int
      ## Advanced when the sidebar markers or the diagnostics change without
      ## the text, so a frame can tell them changed. Never goes back.

    # Per-buffer EditorConfig overrides
    editorConfig*: Option[BufferEditorConfig]
    localIndent*: LocalIndent ## Wins over `editorConfig`

    # Backend storage. Reassigning this whole field swaps the backend in place
    # (see BufferStorage); read the active kind via the `backendKind` accessor.
    # Text is written only through `writeStorage`, `restoreStorageSnapshot`,
    # `restoreStorageCheckpoint` and `replaceStorage`, which move
    # `contentVersion` first. `takeStorageCheckpoint` leaves the text as it is
    # and only freezes the active add chunk for the next write.
    storage: BufferStorage
    storageEpoch: uint64
      ## Advanced whenever `storage` is replaced, so checkpoints taken from an
      ## earlier backend instance are refused.

const AutoBackendLargeFileThreshold* = 1024 * 1024
  ## In auto-backend mode, a file at or above this size loads into PieceTable
  ## instead of GapBuffer (`chooseBackendForFile`). Crossing it is the only thing
  ## that makes a reload change the backend; the swap reassigns only
  ## `TextBuffer.storage` (see `BufferStorage`), leaving every other field
  ## untouched, so a reload's result never depends on whether the size crossed it.

var nextBufferId = 1
  ## Starts at 1 so `BufferId(0)` is reserved as a sentinel for a
  ## zero-initialized id. See `BufferId`.
var nextDetachedBufferId = -1
  ## Counts down for buffers the editor's list never holds, so they use up none
  ## of the numbers `:ls` and `:b N` go by.

var configuredBackend: BufferBackend = GapBuffer
var autoBackendMode: bool = false

proc allowsTextTransforms*(b: TextBuffer): bool =
  ## Whether text transforms are safe. False for raw buffers.
  ## Use this instead of checking `keepRaw` directly.
  not b.keepRaw

proc syntaxLanguage*(b: TextBuffer): SourceLanguage =
  ## The language highlighting uses: `:set syntax=`'s, else the file's. A raw
  ## buffer has none, whatever was picked.
  if b.allowsTextTransforms:
    b.syntaxOverride.get(b.language)
  else:
    SourceLanguage.langNone

proc unusualContentKind*(b: TextBuffer): UnusualContentKind =
  ## Content kind of `b` derived from load result.
  if b.allowsTextTransforms:
    if b.hasBinaryContent: ucBinary else: ucOrdinary
  else:
    if b.hasBinaryContent: ucRawBinary else: ucRaw

proc presentStamp*(
    modTime: Time, size: int64, dev: uint64 = 0, ino: uint64 = 0
): FileStamp =
  ## Stamp for a present file. Entity defaults to unknown for time-only test baselines.
  FileStamp(
    observed: fileObservedPresent, modTime: modTime, size: size, dev: dev, ino: ino
  )

proc `==`*(a, b: FileStamp): bool =
  ## Structural equality for a case object. Present stamps include the entity.
  if a.observed != b.observed:
    return false
  if a.observed == fileObservedPresent:
    return
      a.modTime == b.modTime and a.size == b.size and a.dev == b.dev and a.ino == b.ino
  true

proc `==`*(a, b: BufferNotice): bool =
  ## Structural equality. Nim's generic `==` cannot compare a case object.
  if a.kind != b.kind:
    return false
  case a.kind
  of bnContent:
    a.content == b.content
  of bnSetting:
    a.issue == b.issue
  of bnReadError:
    a.error == b.error
  of bnUndoFile:
    a.problem == b.problem

proc hasUndoHistory*(b: TextBuffer): bool =
  b.undoStack.len > 0 or b.redoStack.len > 0

proc noteContent*(b: TextBuffer) =
  ## Queue what `b` did with content that is not ordinary text, unless the
  ## same kind was already reported.
  let kind = b.unusualContentKind
  if kind == b.reportedContentKind:
    return
  # Recorded even for ordinary content, so a file broken again is reported again.
  b.reportedContentKind = kind
  if kind != ucOrdinary:
    b.pendingNotices.add BufferNotice(kind: bnContent, content: kind)

proc noteSettingIssues*(b: TextBuffer, issues: seq[SettingIssue]) =
  ## Queue the `.editorconfig` issues that are new since the last apply, so
  ## that re-applying the same file on an auto-reload says nothing.
  for issue in issues:
    var known = false
    for old in b.settingIssues:
      if old.sameSetting(issue):
        known = true
        break
    if not known:
      # `settingIssues` is reset when editorconfig is off or unreadable, so
      # check what is still queued too.
      for pending in b.pendingNotices:
        if pending.kind == bnSetting and pending.issue.sameSetting(issue):
          known = true
          break
    if not known:
      b.pendingNotices.add BufferNotice(kind: bnSetting, issue: issue)
  b.settingIssues = issues

proc noteReadError*(b: TextBuffer, error: string) =
  ## Queue a notice that `b` holds only what was read before `error`.
  b.pendingNotices.add BufferNotice(kind: bnReadError, error: error)

proc noteUndoFile*(b: TextBuffer, problem: string) =
  ## Queue a notice that `b`'s undo history was not read or not kept.
  b.pendingNotices.add BufferNotice(kind: bnUndoFile, problem: problem)

proc takeNotices*(b: TextBuffer): seq[BufferNotice] =
  ## Take the pending notices, clearing them.
  result = b.pendingNotices
  b.pendingNotices = @[]

proc takeUndoFileNotices*(b: TextBuffer): seq[BufferNotice] =
  ## Take the pending notices of the undofile alone.
  if b.pendingNotices.len > 0:
    result = b.pendingNotices.filterIt(it.kind == bnUndoFile)
    b.pendingNotices.keepItIf(it.kind != bnUndoFile)

proc clearNotices*(b: TextBuffer) =
  ## Drop pending and already reported notices, for a buffer taking on a
  ## different file.
  b.pendingNotices = @[]
  b.settingIssues = @[]
  b.reportedContentKind = ucOrdinary

proc rawBytesRejection*(action: string): string =
  ## Rejection message for `action` on a raw buffer.
  "Cannot " & action & ": buffer holds raw undecodable bytes"

proc `==`*(a, b: BufferId): bool {.borrow.}
proc `$`*(id: BufferId): string {.borrow.}
proc hash*(id: BufferId): Hash {.borrow.}

template backendKind*(b: TextBuffer): BufferBackend =
  ## The active backend of `b`. Reads the discriminant out of `b.storage`, so the
  ## ~26 `case b.backendKind` dispatch sites keep their spelling after the backend
  ## variant moved off TextBuffer into the embedded `storage` field.
  b.storage.kind

proc genBufferId(detached: bool): BufferId =
  if detached:
    result = BufferId(nextDetachedBufferId)
    dec nextDetachedBufferId
  else:
    result = BufferId(nextBufferId)
    inc nextBufferId

proc setConfiguredBackend*(backend: BufferBackend) =
  configuredBackend = backend

proc setAutoBackendMode*(enabled: bool) =
  autoBackendMode = enabled

proc chooseBackendForFile*(fileSize: int64 = 0): BufferBackend =
  if autoBackendMode:
    if fileSize >= AutoBackendLargeFileThreshold: PieceTable else: GapBuffer
  else:
    configuredBackend

proc chooseBackend*(): BufferBackend =
  ## Choose a backend without file-size context. In auto mode this assumes a
  ## small (new / empty) buffer; callers that know the size should use
  ## `chooseBackendForFile` instead.
  chooseBackendForFile(0)

var keptLongs {.threadvar.}: seq[SharedLongLine]
  ## The copies of long lines `sharedLine` keeps, one at most for each line
  ## of each text, so whoever reads a line shares the copy anyone holds. Of
  ## those no one else holds there is one at most, of any buffer, besides
  ## those a frame reads and the one a `passingSharedLine` reader kept.

proc held(kept: SharedLongLine): bool =
  ## Whether someone besides `keptLongs` holds the line.
  not kept.line.isUniqueRef

proc releaseSharedLine(id: BufferId) =
  ## Let go of the long lines `sharedLine` keeps of buffer `id`.
  for i in countdown(keptLongs.high, 0):
    if keptLongs[i].buffer == id:
      keptLongs.del i

proc beginSharedLineFrame*() =
  ## Start a frame: a long line `sharedLine` keeps outlives
  ## `endSharedLineFrame` only if the frame reads it or someone holds it.
  for kept in keptLongs.mitems:
    kept.read = false
    kept.line.searched = false

proc endSharedLineFrame*() =
  ## End a frame begun by `beginSharedLineFrame`. A long line the frame did
  ## not read is let go, as no window shows it, unless someone holds it, and
  ## its `valid` is let go when the frame did not search it and no one holds
  ## the line.
  for i in countdown(keptLongs.high, 0):
    template kept(): untyped =
      keptLongs[i]

    if not kept.read and not kept.held:
      keptLongs.del i
      continue
    kept.drawn = kept.read
    if not kept.line.searched and not kept.held:
      kept.line.valid = ""
      kept.line.checked = false

var foldGeneration {.threadvar.}: int
  ## Gives each change to any FoldState its own gen, so copies sharing an
  ## index never take each other's.

proc initFoldState*(): FoldState =
  ## Initialize an empty fold state
  FoldState()

proc folds*(state: FoldState): lent seq[Fold] =
  ## The folds, sorted by startLine, outer-first on ties.
  state.items

proc `==`*(a, b: FoldState): bool =
  ## The same folds, 'foldlevel' and indent options, whatever the gens.
  a.items == b.items and a.level == b.level and a.disabled == b.disabled and
    a.indentKey == b.indentKey

proc foldLevel*(b: TextBuffer): int =
  ## Vim's 'foldlevel'.
  b.foldState.level

proc `foldLevel=`*(b: TextBuffer, level: int) =
  ## Set 'foldlevel', leaving the folds' flags alone.
  b.foldState.level = level

proc foldEnable*(b: TextBuffer): bool =
  ## Vim's 'foldenable'.
  not b.foldState.disabled

proc `foldEnable=`*(b: TextBuffer, enable: bool) =
  ## Set 'foldenable', leaving the folds' flags alone.
  b.foldState.disabled = not enable

func hides*(fold: Fold, closed: bool): bool =
  ## Whether `fold`, `closed` or not, is drawn closed: closed and more than
  ## one line, as Vim's 'foldminlines' 1 never draws a one-line fold closed.
  closed and fold.endLine > fold.startLine

func byStartLine(fold: Fold, row: int): int =
  cmp(fold.startLine, row)

proc newGen(gen: var int, index: var ref FoldIndex) =
  inc foldGeneration
  gen = foldGeneration
  if index.isNil:
    index = new FoldIndex

proc shapeChanged(state: var FoldState) =
  newGen(state.shapeGen, state.index)

proc flagsChanged(state: var FoldState) =
  newGen(state.flagGen, state.index)

proc drawnKey*(state: FoldState): tuple[shapeGen, flagGen, level: int, disabled: bool] =
  ## Changes whenever the folds change how they draw.
  (state.shapeGen, state.flagGen, state.level, state.disabled)

proc shapeIndex(state: FoldState): ref FoldIndex =
  ## The index with `parent`, `depth` and `subtreeEnd` up to date.
  result = state.index
  if result.isNil:
    result = new FoldIndex
    result.shapeGen = -1
  if result.shapeGen == state.shapeGen and result.parent.len == state.items.len:
    return
  let n = state.items.len
  result.parent.setLen(n)
  result.depth.setLen(n)
  result.subtreeEnd.setLen(n)
  var stack: seq[int]
  for i, fold in state.items:
    while stack.len > 0 and state.items[stack[^1]].endLine < fold.startLine:
      result.subtreeEnd[stack.pop] = i
    result.parent[i] =
      if stack.len > 0:
        stack[^1]
      else:
        -1
    result.depth[i] = stack.len + 1
    stack.add i
  for j in stack:
    result.subtreeEnd[j] = n
  result.shapeGen = state.shapeGen

proc closedIndex(state: FoldState): ref FoldIndex =
  ## The index with `closed` up to date too, as Vim's check_closed: a fold is
  ## closed by 'foldlevel' when it or a fold around it goes by it.
  result = state.shapeIndex
  let key = (state.shapeGen, state.flagGen, state.level)
  if result.closedFor == key and result.closed.len == state.items.len:
    return
  let n = state.items.len
  result.closed.setLen(n)
  var byLevel = newSeq[bool](n)
  for i, fold in state.items:
    let p = result.parent[i]
    byLevel[i] = fold.flag == ffLevel or (p >= 0 and byLevel[p])
    result.closed[i] =
      if byLevel[i]:
        result.depth[i] > state.level
      else:
        fold.flag == ffClosed
  result.closedFor = key

proc parentOf*(state: FoldState, index: int): int =
  ## The fold the one at `index` is right in, -1 for none.
  state.shapeIndex.parent[index]

proc subtreeEnd*(state: FoldState, index: int): int =
  ## The index past the last fold in the one at `index`.
  state.shapeIndex.subtreeEnd[index]

proc foldDepths*(state: FoldState): seq[int] =
  ## Nesting depth of each fold, 1 for a top-level one.
  state.shapeIndex.depth

proc isClosed*(state: FoldState, index: int): bool =
  ## Whether the fold at `index` is closed.
  state.closedIndex.closed[index]

proc closedFlags*(state: FoldState): seq[bool] =
  ## Whether each fold is closed.
  state.closedIndex.closed

iterator foldsClosed*(state: FoldState): tuple[index: int, closed: bool] =
  ## Each fold in order with whether it is closed. One a closed fold holds
  ## may be closed or not.
  let index = state.closedIndex
  for i in 0 ..< state.items.len:
    yield (i, index.closed[i])

iterator foldChildren*(state: FoldState, parent: int): int =
  ## The folds right in the one at `parent`, or in none when it is -1.
  let index = state.shapeIndex
  var i = parent + 1
  let stop =
    if parent >= 0:
      index.subtreeEnd[parent]
    else:
      state.items.len
  while i < stop:
    yield i
    i = index.subtreeEnd[i]

proc innermostFoldAt*(state: FoldState, line: int): int =
  ## The innermost fold holding `line`, -1 for none. The last fold starting by
  ## `line` is in every fold holding it, as they never cross.
  var i = state.items.upperBound(line, byStartLine) - 1
  if i < 0:
    return -1
  let index = state.shapeIndex
  while i >= 0 and state.items[i].endLine < line:
    i = index.parent[i]
  i

iterator foldsAround*(state: FoldState, line: int): int =
  ## The folds holding `line`, innermost first.
  var i = state.innermostFoldAt(line)
  if i >= 0:
    let index = state.shapeIndex
    while i >= 0:
      yield i
      i = index.parent[i]

proc outermostClosedAt*(state: FoldState, line: int, drawn = false): int =
  ## The outermost closed fold holding `line`, -1 for none; with `drawn`, the
  ## outermost drawn closed (`hides`), which hides the rest: none with
  ## 'nofoldenable'.
  result = -1
  if state.items.len == 0 or (drawn and state.disabled):
    return
  let index = state.closedIndex
  for i in state.foldsAround(line):
    if index.closed[i] and (not drawn or state.items[i].hides(true)):
      result = i

proc setFlag*(state: var FoldState, index: int, flag: FoldFlag) =
  if state.items[index].flag != flag:
    state.items[index].flag = flag
    state.flagsChanged

proc setAllFlags*(state: var FoldState, flag: FoldFlag) =
  for fold in state.items.mitems:
    fold.flag = flag
  state.flagsChanged

proc relabelFolds*(state: var FoldState, source, to: FoldSource) =
  ## Give the folds from `source` the source `to`.
  for fold in state.items.mitems:
    if fold.source == source:
      fold.source = to

proc insertFoldAt*(state: var FoldState, index: int, fold: Fold) =
  ## Put `fold` at `index`, which keeps the order and crosses no fold.
  state.items.insert(fold, index)
  state.shapeChanged

proc replaceFolds*(state: var FoldState, folds: sink seq[Fold]) =
  ## Put `folds`, in order and never crossing, in place of the folds.
  state.items = folds
  state.shapeChanged

proc clearFolds*(state: var FoldState) =
  state.replaceFolds(@[])

proc removeFolds*(state: var FoldState, gone: openArray[bool]) =
  ## Remove the folds `gone` picks. The folds right in one going by
  ## 'foldlevel' go on so, as Vim's deleteFoldEntry.
  var anyGone = false
  for i in 0 ..< state.items.len:
    if not gone[i]:
      continue
    anyGone = true
    # Parents come first, so one gone in it passes the flag on in turn.
    if state.items[i].flag == ffLevel:
      for child in state.foldChildren(i):
        state.items[child].flag = ffLevel
  if not anyGone:
    return
  var kept = 0
  for i in 0 ..< state.items.len:
    if not gone[i]:
      state.items[kept] = move state.items[i]
      inc kept
  state.items.setLen(kept)
  state.shapeChanged
  state.flagsChanged

proc deleteFoldAt*(state: var FoldState, index: int) =
  ## Remove the fold at `index`, see `removeFolds`.
  var gone = newSeq[bool](state.items.len)
  gone[index] = true
  state.removeFolds(gone)

proc snapshot*(state: FoldState): FoldSnapshot =
  FoldSnapshot(folds: state.items, indentKey: state.indentKey)

proc restoreSnapshot*(state: var FoldState, snapshot: FoldSnapshot) =
  ## Put the folds and their indent options back, leaving 'foldlevel' alone.
  state.replaceFolds(snapshot.folds)
  state.indentKey = snapshot.indentKey

func markAdjusted(
    fold: var Fold, line1, line2, amount, amountAfter: int, join: bool
): bool =
  ## Move `fold` as Vim's foldMarkAdjust does: rows `line1 .. line2` move by
  ## `amount`, or go when it is `AllRows`, and the rows below by
  ## `amountAfter`. `join` is Insert mode adding rows, which go into a fold
  ## ending just above them. False when the fold is gone or left empty.
  var
    line1 = line1
    line2 = line2
  if amount == AllRows and line2 >= line1 and line2 - line1 >= -amountAfter:
    # Not all of the rows go: only the first ones lose their folds.
    line2 = line1 - amountAfter - 1
  if line2 < line1:
    line2 = line1
  let top = line1
  if join and line2 == AllRows:
    dec line1
  let last = fold.endLine
  if last < line1:
    discard
  elif fold.startLine > line2:
    fold.startLine += amountAfter
    fold.endLine += amountAfter
  elif fold.startLine >= top and last <= line2:
    if amount == AllRows:
      return false
    fold.startLine += amount
    fold.endLine += amount
  elif fold.startLine < top:
    if last > line2:
      fold.endLine += amountAfter
    elif amount == AllRows:
      fold.endLine = line1 - 1
    else:
      fold.endLine += amount
  elif amount == AllRows:
    fold.startLine = line1
    fold.endLine = line1 + last - line2 - 1
  else:
    fold.startLine += amount
    fold.endLine += amountAfter
  fold.endLine >= fold.startLine

func foldOrder(a, b: Fold): int =
  if a.startLine != b.startLine:
    cmp(a.startLine, b.startLine)
  else:
    cmp(b.endLine, a.endLine)

proc markAdjust(
    state: var FoldState, line1, line2, amount, amountAfter: int, join = false
) =
  ## Move the folds as Vim's mark_adjust does, see `markAdjusted`, and keep
  ## them in order.
  if line2 < line1 and amountAfter == 0:
    return
  var
    kept = 0
    sorted = true
    changed = false
  for i in 0 ..< state.items.len:
    var fold = state.items[i]
    if fold.markAdjusted(line1, line2, amount, amountAfter, join):
      if kept > 0 and foldOrder(state.items[kept - 1], fold) > 0:
        sorted = false
      if fold.startLine != state.items[i].startLine or
          fold.endLine != state.items[i].endLine or kept != i:
        changed = true
      state.items[kept] = fold
      inc kept
  if kept != state.items.len:
    changed = true
  state.items.setLen(kept)
  if not sorted:
    state.items.sort(foldOrder)
  if changed:
    state.shapeChanged

proc insertRows(state: var FoldState, row, count: int, join = false) =
  ## `count` rows added at `row`, as Vim's appended_lines_mark.
  state.markAdjust(row, AllRows, count, 0, join)

proc deleteRows(state: var FoldState, row, count: int) =
  ## `count` rows deleted at `row`, as Vim's deleted_lines_mark.
  state.markAdjust(row, row + count - 1, AllRows, -count)

func handOverAdjusts(rows: RowSpan): seq[tuple[first, last, amount: int]] =
  ## The marks a filter moves off the `rows.before` old rows at `rows.start`
  ## once it has read its `rows.after` new rows in below them, as Vim's
  ## do_filter calls mark_adjust: rows `first ..< last` by `amount`. The
  ## marks on as many old rows as there are new ones move onto those, and the
  ## rest go.
  let
    first = rows.start
    old = rows.before
    read = rows.after
  result = @[(first, first + min(old, read), old)]
  if read < old:
    result.add (first + read, first + old, AllRows)

proc filterRows(state: var FoldState, rows: RowSpan) =
  ## `rows.before` rows at `rows.start` replaced by `rows.after` rows in the
  ## steps of Vim's filter: the new rows go below the old ones, which hand
  ## their folds over and then go. A coarse rewrite moves the folds so.
  state.insertRows(rows.start + rows.before, rows.after)
  for (first, last, amount) in rows.handOverAdjusts:
    if last > first:
      state.markAdjust(first, last - 1, amount, 0)
  state.deleteRows(rows.start, rows.before)

proc restore(state: var FoldState, rows: RowSpan) =
  ## Undo/redo putting `rows.after` rows back for `rows.before` rows, as Vim's
  ## u_undoredo moves the folds: the rows it took out go, unless as many come
  ## back.
  if rows.before != rows.after:
    state.markAdjust(
      rows.start, rows.start + rows.before - 1, AllRows, rows.after - rows.before
    )

proc clampFoldsToLineCount*(state: var FoldState, lineCount: int) =
  ## Drop folds that start past the content and clamp folds that extend past it.
  ## A reload preserves folds (identity) but can shrink the buffer, which would
  ## otherwise leave a fold referencing lines that no longer exist.
  if lineCount <= 0:
    state.clearFolds()
    return
  var kept: seq[Fold]
  for fold in state.items:
    if fold.startLine >= lineCount:
      continue # entirely past the new end
    var f = fold
    if f.endLine >= lineCount:
      f.endLine = lineCount - 1
    kept.add(f)
  state.replaceFolds(kept)

proc toggleBookmark*(b: TextBuffer, line: int) =
  ## Toggle a bookmark on the given line
  let idx = b.bookmarks.binarySearch(line)
  if idx >= 0:
    b.bookmarks.delete(idx)
  else:
    let insertIdx = b.bookmarks.lowerBound(line)
    b.bookmarks.insert(line, insertIdx)

proc hasBookmark*(b: TextBuffer, line: int): bool =
  ## Check if a line has a bookmark
  b.bookmarks.binarySearch(line) >= 0

proc clearBookmarks*(b: TextBuffer) =
  ## Clear all bookmarks in this buffer
  b.bookmarks.setLen(0)

proc findNextBookmark*(b: TextBuffer, currentLine: int): Option[int] =
  ## Find the next bookmark after currentLine (wraps around)
  if b.bookmarks.len == 0:
    return none(int)
  # Find the first bookmark after currentLine
  let idx = b.bookmarks.lowerBound(currentLine + 1)
  if idx < b.bookmarks.len:
    return some(b.bookmarks[idx])
  # Wrap around to the first bookmark
  return some(b.bookmarks[0])

proc findPrevBookmark*(b: TextBuffer, currentLine: int): Option[int] =
  ## Find the previous bookmark before currentLine (wraps around)
  if b.bookmarks.len == 0:
    return none(int)
  # Find the last bookmark before currentLine
  let idx = b.bookmarks.lowerBound(currentLine)
  if idx > 0:
    return some(b.bookmarks[idx - 1])
  # Wrap around to the last bookmark
  return some(b.bookmarks[^1])

proc adjustBookmarksForInsert*(b: TextBuffer, line: int, count: int = 1) =
  ## Adjust bookmark line numbers after lines are inserted at `line`
  for i in 0 ..< b.bookmarks.len:
    if b.bookmarks[i] >= line:
      b.bookmarks[i] += count

proc adjustBookmarksForDelete*(b: TextBuffer, line: int, count: int = 1) =
  ## Adjust bookmark line numbers after `count` lines are deleted starting at `line`
  var toRemove: seq[int] = @[]
  let deleteEnd = line + count - 1
  for i in 0 ..< b.bookmarks.len:
    if b.bookmarks[i] >= line and b.bookmarks[i] <= deleteEnd:
      toRemove.add(i)
    elif b.bookmarks[i] > deleteEnd:
      b.bookmarks[i] -= count
  for i in countdown(toRemove.high, 0):
    b.bookmarks.delete(toRemove[i])

proc currentChangeId*(b: TextBuffer): int64 {.inline.} =
  ## Id of the undoStack top, or 0 for initial state (empty stack).
  if b.undoStack.len > 0: b.undoStack.peekLast.id else: 0

proc holdsChange*(b: TextBuffer, id: int64): bool =
  ## Whether change `id` is applied: still on the undo stack, so neither undone
  ## nor dropped by a wholesale load. Ids only grow up the stack, so this is a
  ## search.
  if id <= 0:
    return false
  var
    lo = 0
    hi = b.undoStack.len - 1
  while lo <= hi:
    let mid = (lo + hi) div 2
    let at = b.undoStack[mid].id
    if at == id:
      return true
    if at < id:
      lo = mid + 1
    else:
      hi = mid - 1
  false

proc reloadedSince*(b: TextBuffer, id: int64): bool =
  ## Whether a reload that landed as an edit sits applied above change `id`
  ## (0: above the start of history).
  for i in countdown(b.undoStack.len - 1, 0):
    if b.undoStack[i].id <= id:
      return false
    if b.undoStack[i].isReload:
      return true
  false

const
  UnknownTextId* = 0'i64 ## No text has it.
  FirstTextId = 1'i64

proc isAtSavedState*(b: TextBuffer): bool =
  b.textId == b.savedTextId

proc isModified*(b: TextBuffer): bool =
  not b.isAtSavedState

proc historyTextId(b: TextBuffer): int64 =
  ## The `textId` the undo history leads to where it stands.
  if b.inTransaction and b.currentTransaction.isSome:
    # A snapshot base gives the start back whatever was written since.
    if b.pendingSnapshot.isSome or b.currentTransaction.get.chained:
      return b.currentTransaction.get.lastTextId
    return UnknownTextId
  if b.undoStack.len > 0:
    b.undoStack.peekLast.textIdAfter
  elif b.redoStack.len > 0:
    b.redoStack.peekLast.textIdBefore
  else:
    b.baseTextId

proc historyDrifted*(b: TextBuffer): bool =
  ## Whether the text left what the undo history leads to: a write it did not
  ## record, or a backend fault that may have applied part of one.
  b.textId != b.historyTextId

proc allocateTextId*(b: TextBuffer): int64 =
  ## A `textId` no text of `b` has had.
  result = b.nextTextId
  b.nextTextId.inc

proc advanceContentVersion*(b: TextBuffer) {.inline.} =
  ## Advance the monotonic content version. Call from EVERY content-mutating
  ## path: alongside each `changeSeq` write, and from the no-undo preview
  ## mutators that bypass `changeSeq`. The storage writes below advance it
  ## themselves, before they write. It only ever increases, so it stays a
  ## safe cache-invalidation key. See the `contentVersion` field doc.
  ## A new version is a new text, so it gets a new `textId`; a way back that
  ## knows the text it gives sets that text's id after this.
  b.contentVersion.inc
  b.textId = b.allocateTextId()
  # Let the old text go now, not when the next long line is read.
  releaseSharedLine(b.id)

# The only ways to write the storage. Each moves `contentVersion` first, once,
# so a read during the write takes nothing from a cache of the old text.

proc len*(b: TextBuffer): int =
  ## Get number of lines in buffer
  case b.backendKind
  of GapBuffer: b.storage.gapBuffer.len
  of SqrtDecomp: b.storage.sqrtDecomp.len
  of Rope: b.storage.rope.len
  of PieceTable: b.storage.pieceTable.len

proc noteWrite*(b: TextBuffer, rows: Slice[int]) =
  ## Tell what follows the text by row that `rows` are about to be written.
  ## Called by every write, so no edit can leave the highlight behind.
  b.advanceContentVersion()
  b.highlightNeedsUpdate = true
  b.incrementalHighlight.noteWrite(rows, b.len)

template writeStorage*(b: TextBuffer, name: untyped, rows: Slice[int], body: untyped) =
  ## Run `body`, which writes `rows` of the storage of `b` by the name `name`.
  ## It may also change how many lines there are: `rows` are those of the text
  ## as it is before `body`, and the ones below them move.
  b.noteWrite(rows)
  block:
    template name(): var BufferStorage =
      b.storage

    body

proc replaceStorage*(b: TextBuffer, storage: sink BufferStorage) =
  ## Put `storage` in place of the backend `b` holds.
  b.noteWrite(EveryRow)
  b.storage = storage
  b.storageEpoch.inc

proc takeTextOf*(b, other: TextBuffer) =
  ## Hold the text `other` does, which must not be used again: both would write
  ## the one backend.
  b.replaceStorage(other.storage)

proc takeStorageSnapshot*(b: TextBuffer): PieceTableSnapshot =
  ## The PieceTable `b` holds as it is now, for `restoreStorageSnapshot`.
  b.storage.pieceTable.takeSnapshot()

proc restoreStorageSnapshot*(b: TextBuffer, snapshot: PieceTableSnapshot) =
  ## Put the PieceTable `b` holds back as `snapshot` took it.
  b.noteWrite(b.storage.pieceTable.changedRows(snapshot))
  b.storage.pieceTable.restoreSnapshot(snapshot)

type StorageCheckpoint* = object
  ## A reversible PieceTable state for one write undo does not record. Once
  ## sealed it can be taken back only while the buffer still holds the state
  ## that write left: the same storage, recorded changes and content version.
  bufferId: BufferId
  storageEpoch: uint64
  changeSeq: int
  version: int ## `contentVersion` the no-undo write left; < 0 until sealed
  snapshot: PieceTableSnapshot

proc takeStorageCheckpoint*(b: TextBuffer): Option[StorageCheckpoint] =
  ## Start a no-undo write that `sealStorageCheckpoint` and
  ## `restoreStorageCheckpoint` can take back. The active PieceTable add chunk
  ## is frozen so the next write allocates a fresh one and the restore releases
  ## what that write added; other snapshots stay valid.
  if b.backendKind != PieceTable:
    return none(StorageCheckpoint)
  some(
    StorageCheckpoint(
      bufferId: b.id,
      storageEpoch: b.storageEpoch,
      changeSeq: b.changeSeq,
      version: -1,
      snapshot: b.storage.pieceTable.takeCheckpoint(),
    )
  )

proc sealStorageCheckpoint*(
    b: TextBuffer, checkpoint: StorageCheckpoint
): StorageCheckpoint =
  ## Record the state the no-undo write left. An unsealed checkpoint cannot be
  ## taken back.
  if b.backendKind != PieceTable or b.id != checkpoint.bufferId or
      b.storageEpoch != checkpoint.storageEpoch or b.changeSeq != checkpoint.changeSeq:
    return checkpoint
  result = checkpoint
  result.version = b.contentVersion

proc restoreStorageCheckpoint*(b: TextBuffer, checkpoint: StorageCheckpoint): bool =
  ## Put the storage `b` holds back to `checkpoint`, releasing the chunks the
  ## write added. False when `b` is no longer the buffer, storage, recorded
  ## change state or content version the checkpoint was sealed for, and after
  ## the checkpoint has been taken back once.
  if b.backendKind != PieceTable or b.id != checkpoint.bufferId or
      b.storageEpoch != checkpoint.storageEpoch or b.changeSeq != checkpoint.changeSeq or
      checkpoint.version < 0 or b.contentVersion != checkpoint.version:
    return false
  b.noteWrite(b.storage.pieceTable.changedRows(checkpoint.snapshot))
  b.storage.pieceTable.restoreSnapshot(checkpoint.snapshot)
  true

proc markUnrecordedChange*(b: TextBuffer) =
  ## Count a change undo did not record, so the buffer reads as modified.
  # Still advanced: caches keyed on changeSeq must see the new text.
  b.changeSeq.inc
  # The change may not have gone through a backend write.
  b.advanceContentVersion()

proc noteSavedText*(b: TextBuffer) =
  ## Record the current text as saved without touching the modified line marks.
  b.savedTextId = b.textId
  b.saveGeneration.inc

proc markSaved*(b: TextBuffer) =
  b.noteSavedText()
  for i in 0 ..< b.modifiedLines.len:
    b.modifiedLines[i] = lmkUnmodified

proc displayLabel*(
    displayName, fileName: Option[string], baseNameOnly = false
): string =
  ## Display-label priority: displayName > fileName > "No Name". Raw; the
  ## display boundary sanitizes. `baseNameOnly` keeps only the last path
  ## component. The one definition every label surface goes through.
  if displayName.isSome:
    displayName.get
  elif fileName.isSome:
    if baseNameOnly: fileName.get.extractFilename else: fileName.get
  else:
    "No Name"

proc fullPath*(b: TextBuffer): Option[FullName] {.inline.} =
  ## The full name, as Vim's b_ffname: what says which file `b` is. Never for
  ## display; that is `bufferName`.
  b.ffname

proc fullPathString*(b: TextBuffer): string =
  ## The full name as a path to hand the OS or compare as text; "" without
  ## a file. Not a key: that is `fullPath`.
  if b.ffname.isSome:
    $b.ffname.get
  else:
    ""

proc bufferName*(b: TextBuffer): Option[string] =
  ## The file name shown, as Vim's `bufname()`; none without a file.
  if b.ffname.isNone:
    none(string)
  elif b.sfname.len > 0:
    some(b.sfname)
  else:
    some($b.ffname.get)

proc takeName*(b: TextBuffer, full: FullName, given: string) =
  ## Name `b` the file `full`, shown as `given`. The same file keeps its name.
  if b.ffname != some(full):
    b.ffname = some(full)
    b.sfname = given

proc dropName*(b: TextBuffer) =
  b.ffname = none(FullName)
  b.sfname = ""

proc takeName*(b: TextBuffer, path: string) =
  ## Name `b` the file at `path`, shown as given. A `path` with no full name,
  ## empty or relative with the current directory gone, drops it.
  let full = fullName(path)
  if full.isNone:
    b.dropName()
  else:
    b.takeName(full.get, path)

proc shortenName*(b: TextBuffer, dir: string, force = true) =
  ## As Vim's shorten_fnames for one buffer: the name shown relative to `dir`
  ## when under it, else full. Without `force` only a name shown full changes.
  if b.ffname.isSome and (force or b.sfname.len == 0 or b.sfname.isAbsolute):
    b.sfname = shortenedName($b.ffname.get, dir)

proc canonicalLabel*(b: TextBuffer, baseNameOnly = false): string {.inline.} =
  ## Full display label for `b`. See `displayLabel` for the priority.
  displayLabel(b.displayName, b.bufferName, baseNameOnly)

type BufferMatchAttempt* = enum
  ## How `:b` compares an argument with a buffer's names, strictest first. Each
  ## looser attempt holds every buffer a stricter one does, so taking the first
  ## attempt that leaves a single buffer picks what Vim's `buflist_findpat`
  ## (loosest first, stop on a single match) does.
  bmaWhole
  bmaPrefix
  bmaSuffix
  bmaSubstring

proc fileMatchNames*(b: TextBuffer, cwd: string): seq[string] =
  ## The file names `:b` matches: the path relative to `cwd` when it lies under
  ## it (Vim's short name) or else the filename, the name shown, and the full
  ## path. Session names are `matchAliases`; the display label is never a
  ## key, so relabelling cannot change what `:b` takes.
  if b.ffname.isNone:
    return @[]
  let
    stored = b.bufferName.get
    full = $b.ffname.get
    base =
      if cwd.len == 0 or cwd.endsWith(DirSep):
        cwd
      else:
        cwd & DirSep
  if base.len > 0 and full.startsWith(base) and full.len > base.len:
    result.add full[base.len .. ^1]
  else:
    result.add full.extractFilename
  for name in [stored, full]:
    if name notin result:
      result.add name

proc matchesAt*(
    names: openArray[string], arg: string, attempt: BufferMatchAttempt
): bool =
  if arg.len == 0:
    return false
  for name in names:
    let hit =
      case attempt
      of bmaSubstring:
        name.contains(arg)
      of bmaPrefix:
        name.startsWith(arg)
      of bmaSuffix:
        name.endsWith(arg)
      of bmaWhole:
        name == arg
    if hit:
      return true
  false

proc allocateChangeId*(b: TextBuffer): int64 {.inline.} =
  ## Preinc so 0 stays reserved for "initial state".
  b.nextChangeId.inc
  b.nextChangeId

# Core text operations
proc getTextString*(b: TextBuffer): string =
  case b.backendKind
  of GapBuffer:
    $b.storage.gapBuffer
  of SqrtDecomp:
    $b.storage.sqrtDecomp
  of Rope:
    $b.storage.rope
  of PieceTable:
    $b.storage.pieceTable

proc lineByteLen*(b: TextBuffer, lineIndex: int): int =
  ## Byte length of a line, without the copy `getLine(lineIndex).len` makes.
  case b.backendKind
  of GapBuffer:
    b.storage.gapBuffer.lineByteLen(lineIndex)
  of SqrtDecomp:
    b.storage.sqrtDecomp.lineByteLen(lineIndex)
  of Rope:
    b.storage.rope.lineByteLen(lineIndex)
  of PieceTable:
    b.storage.pieceTable.lineByteLen(lineIndex)

proc lineBytes*(b: TextBuffer, lineIndex, first, last: int): string =
  ## Bytes `first ..< last` of a line, clamped to it, without copying the
  ## rest of the line.
  case b.backendKind
  of GapBuffer:
    b.storage.gapBuffer.lineBytes(lineIndex, first, last)
  of SqrtDecomp:
    b.storage.sqrtDecomp.lineBytes(lineIndex, first, last)
  of Rope:
    b.storage.rope.lineBytes(lineIndex, first, last)
  of PieceTable:
    b.storage.pieceTable.lineBytes(lineIndex, first, last)

proc newSharedLine*(text: sink string): SharedLine =
  SharedLine(text: text, chars: -1)

proc text*(line: SharedLine): lent string =
  line.text

proc charLen*(line: SharedLine): int =
  ## `charLen` of `text`, counted once.
  if line.chars < 0:
    line.chars = line.text.charLen
  line.chars

proc searchable*(line: SharedLine): lent string =
  ## `text` as a regex walks it: `toValidUtf8`, worked out once.
  line.searched = true
  if not line.checked:
    line.checked = true
    if line.text.hasInvalidUtf8:
      line.valid = line.text.replaceInvalidUtf8
  # Not an if expression: lent through one is nil once optimized.
  if line.valid.len > 0:
    return line.valid
  return line.text

proc kept(b: TextBuffer, lineIndex: int): int =
  ## Where `keptLongs` has line `lineIndex` of `b` as the text has it, -1 for
  ## nowhere. The length guards against a write that did not advance
  ## `contentVersion`.
  for i in 0 ..< keptLongs.len:
    template kept(): untyped =
      keptLongs[i]

    if kept.buffer == b.id and kept.index == lineIndex and
        kept.contentVersion == b.contentVersion:
      if kept.line.text.len == b.lineByteLen(lineIndex):
        return i
      return -1
  -1

proc getLine*(b: TextBuffer, lineIndex: int): string =
  ## A copy of line `lineIndex` the caller owns. The long line `sharedLine`
  ## keeps is handed over when no one else holds it, so the two never sit
  ## side by side.
  let i = b.kept(lineIndex)
  if i >= 0 and not keptLongs[i].held:
    result = move keptLongs[i].line.text
    keptLongs.del i
    return
  case b.backendKind
  of GapBuffer:
    b.storage.gapBuffer.getLine(lineIndex)
  of SqrtDecomp:
    b.storage.sqrtDecomp.getLine(lineIndex)
  of Rope:
    b.storage.rope.getLine(lineIndex)
  of PieceTable:
    b.storage.pieceTable.getLine(lineIndex)

proc getLineShorterThan(
    b: TextBuffer, lineIndex, maxBytes: int, line: var string
): bool =
  ## `getLine` into `line` if the line is shorter than `maxBytes`, finding it
  ## once: a reader of every line pays no more for the length.
  case b.backendKind
  of GapBuffer:
    b.storage.gapBuffer.getLineShorterThan(lineIndex, maxBytes, line)
  of SqrtDecomp:
    b.storage.sqrtDecomp.getLineShorterThan(lineIndex, maxBytes, line)
  of Rope:
    b.storage.rope.getLineShorterThan(lineIndex, maxBytes, line)
  of PieceTable:
    b.storage.pieceTable.getLineShorterThan(lineIndex, maxBytes, line)

const SharedLineMinBytes* {.intdefine.} = 64 * 1024
  ## A line `sharedLine` keeps is at least this long. Build the tests with
  ## `-d:SharedLineMinBytes=0` to take every line through what is kept.

proc keepLong(b: TextBuffer, lineIndex: int, passing: bool): SharedLine =
  ## Keep a copy of line `lineIndex` of `b` in place of the long lines no one
  ## holds, though for a `passing` reader not of one a frame reads, and of an
  ## old copy of the line.
  # Those go first, not beside the copy that takes their place.
  for i in countdown(keptLongs.high, 0):
    template kept(): untyped =
      keptLongs[i]

    if (kept.buffer == b.id and kept.index == lineIndex) or
        (not kept.held and not (passing and (kept.read or kept.drawn))):
      keptLongs.del i
  result = newSharedLine(b.getLine(lineIndex))
  keptLongs.add SharedLongLine(
    buffer: b.id,
    index: lineIndex,
    contentVersion: b.contentVersion,
    line: result,
    read: not passing,
  )

proc sharedLine*(b: TextBuffer, lineIndex: int): SharedLine =
  ## Line `lineIndex` of `b`, as `getLine` reads it. A line of at least
  ## `SharedLineMinBytes` is kept while someone holds it, or else until the
  ## text changes, another long line is read by `sharedLine`, of any buffer,
  ## or by `passingSharedLine` unless a frame reads this one, or a frame ends
  ## without reading it (`endSharedLineFrame`), so the frames that draw it
  ## and the searches on it share one copy. Each thread keeps its own.
  let i = b.kept(lineIndex)
  if i >= 0:
    keptLongs[i].read = true
    return keptLongs[i].line
  var line: string
  if b.getLineShorterThan(lineIndex, SharedLineMinBytes, line):
    return newSharedLine(move line)
  b.keepLong(lineIndex, passing = false)

proc passingSharedLine*(b: TextBuffer, lineIndex: int): SharedLine =
  ## Line `lineIndex` of `b` for a reader that passes over the lines, such as
  ## a search count: it shares the long lines `sharedLine` keeps, and keeps
  ## its own beside those the windows show, not in their place.
  let i = b.kept(lineIndex)
  if i >= 0:
    return keptLongs[i].line
  var line: string
  if b.getLineShorterThan(lineIndex, SharedLineMinBytes, line):
    return newSharedLine(move line)
  b.keepLong(lineIndex, passing = true)

iterator lines*(b: TextBuffer): string =
  ## Yield every line in order with a single backend traversal.
  ## Prefer this over `for i in 0 ..< b.len: b.getLine(i)`, which is O(n log n)
  ## for tree-based backends (Rope/PieceTable).
  case b.backendKind
  of GapBuffer:
    for line in b.storage.gapBuffer.lines:
      yield line
  of SqrtDecomp:
    for line in b.storage.sqrtDecomp.lines:
      yield line
  of Rope:
    for line in b.storage.rope.lines:
      yield line
  of PieceTable:
    for line in b.storage.pieceTable.lines:
      yield line

proc textBytes*(b: TextBuffer): int =
  ## The bytes of the lines, a newline counted after each.
  if b.backendKind == PieceTable:
    # It counts the newlines between lines; one more ends the last.
    return b.storage.pieceTable.cachedByteLen + 1
  for line in b.lines:
    result += line.len + 1

proc newBufferStorage*(backend: BufferBackend, content: sink string): BufferStorage =
  ## Build a fresh backend value of `backend` from `content` (consumed exactly
  ## once). Assigning the whole result to `TextBuffer.storage` both constructs a
  ## new buffer's backend and swaps an existing one in place — the single
  ## construction shared by `newTextBuffer` and `loadFile`.
  case backend
  of GapBuffer:
    BufferStorage(kind: GapBuffer, gapBuffer: newGapBuffer(move content))
  of SqrtDecomp:
    BufferStorage(kind: SqrtDecomp, sqrtDecomp: newSqrtDecomp(move content))
  of Rope:
    BufferStorage(kind: Rope, rope: newRope(move content))
  of PieceTable:
    BufferStorage(kind: PieceTable, pieceTable: newPieceTable(move content))

proc newTextBuffer*(
    content: sink string = "",
    path: Option[string] = none(string),
    backend: BufferBackend = chooseBackend(),
    detached = false,
): TextBuffer =
  ## A `detached` buffer, one the editor's list never holds (a picker's
  ## preview, a viewer's listing), takes an id below zero instead of the next
  ## buffer number. For a listing, use `newListingBuffer`.
  result = TextBuffer(storage: newBufferStorage(backend, move content))
  result.textId = FirstTextId
  result.savedTextId = FirstTextId
  result.baseTextId = FirstTextId
  result.nextTextId = FirstTextId + 1

  let lineCount = result.len
  result.id = genBufferId(detached)
  if path.isSome:
    result.takeName(path.get)
  result.lineEnding = LF
  result.encoding = utf8
  result.endOfLine = true # Default to POSIX text file standard
  result.undoStack = initDeque[BufferChange]()
  result.redoStack = initDeque[BufferChange]()
  result.lineMarkers = initCowSeq[Option[LineMarkerKind]](lineCount)
  result.modifiedLines = newSeq[LineModificationKind](lineCount)
  result.language = SourceLanguage.langNone
  result.maxHighlightLineLength = DefaultMaxHighlightLineLength
  result.foldState = initFoldState()
  result.editorConfig = none(BufferEditorConfig)
  result.highlight = Highlight()

proc newListingBuffer*(content: sink string): TextBuffer =
  ## A read-only buffer a viewer draws. The editor's list never holds it, so it
  ## takes no buffer number.
  result = newTextBuffer(move content, detached = true)
  result.readOnly = true

proc isListing*(b: TextBuffer): bool =
  ## Whether `b` is one of `newListingBuffer`'s, which no one else holds.
  b.readOnly and b.id.int < 0

proc copyListing*(b: TextBuffer): TextBuffer =
  ## A listing of its own with what `b` shows, the options set in it, and the
  ## marks, the bookmarks and the last Visual area on it.
  var content = ""
  for line in b.lines:
    content.add line
    content.add '\n'
  result = newListingBuffer(content)
  result.isUtilityBuffer = b.isUtilityBuffer
  result.rowKeys = b.rowKeys
  result.ffname = b.ffname
  result.sfname = b.sfname
  result.displayName = b.displayName
  result.language = b.language
  result.syntaxOverride = b.syntaxOverride
  if not b.highlight.isNil:
    result.highlight[] = b.highlight[]
  result.highlightNeedsUpdate = b.highlightNeedsUpdate or b.syntaxOverride.isSome
  result.foldMethod = b.foldMethod
  result.foldState = b.foldState
  result.localIndent = b.localIndent
  result.bookmarks = b.bookmarks
  result.namedMarks = b.namedMarks
  result.lastVisual = b.lastVisual

proc `[]`*(b: TextBuffer, lineIndex: int): string =
  ## Bracket operator for accessing lines by index
  b.getLine(lineIndex)

proc getLineLen*(b: TextBuffer, lineIndex: int): int =
  ## Get Unicode character count of line (not byte length).
  ## Use this for cursor/column position calculations.
  b.sharedLine(lineIndex).charLen

# Word detection helpers for currentWord highlighting
proc isWordChar*(r: Rune): bool =
  ## Check if a character is part of a word (alphanumeric or underscore).
  ## Uses Unicode-aware `isAlpha` so non-ASCII letters (CJK, accented Latin,
  ## Cyrillic, Greek, etc.) are treated as word characters. Digits are kept
  ## ASCII-only to match common source-code conventions.
  let c = r.int32
  if c < 0x80:
    # ASCII first: `isAlpha` binary-searches the Unicode tables even for ASCII.
    return
      c in 'a'.ord .. 'z'.ord or c in 'A'.ord .. 'Z'.ord or c in '0'.ord .. '9'.ord or
      c == '_'.ord
  return r.isAlpha

proc isSpaceOrBreak*(r: Rune): bool =
  ## A space, a tab or a line break, which ends a word.
  let c = r.int32
  c == ' '.ord or c == '\t'.ord or c == '\n'.ord or c == '\r'.ord

proc wordBytesAt(line: string, column: int): Slice[int] =
  ## The bytes of the `isWordChar` run holding character `column` of `line`,
  ## or an empty slice when that character is not a word character. Walks the
  ## characters in place: a per-character copy of a line of megabytes would
  ## cost four bytes per character on every frame.
  result = 0 .. -1
  if column < 0:
    return
  let bytePos = line.charToBytePos(column)
  if bytePos >= line.len:
    return
  let (r, size) = line.charAtByte(bytePos)
  if not isWordChar(r):
    return
  # Back from the character to where its run began, one character at a time.
  var runStart = bytePos
  while runStart > 0:
    let prev = line.prevCharStart(runStart)
    if not isWordChar(line.charAtByte(prev)[0]):
      break
    runStart = prev
  var endByte = bytePos + size
  while endByte < line.len:
    let (next, nextSize) = line.charAtByte(endByte)
    if not isWordChar(next):
      break
    endByte += nextSize
  result = runStart .. endByte - 1

proc getWordAtPosition*(line: string, column: int): string =
  ## The word holding character `column` of `line`.
  ## A "word" follows `isWordChar` semantics, so CJK and other Unicode letters
  ## are included alongside ASCII alphanumerics and underscore.
  ## Returns empty string if that character is not a word character.
  # Slice the source bytes rather than re-encoding the runes: a byte that does
  # not decode would come back as the replacement character, and the byte-wise
  # comparison in `findWordMatchRanges` would then never match it.
  line[line.wordBytesAt(column)]

proc getWordAtPosition*(b: TextBuffer, pos: BufferPosition): string =
  ## `getWordAtPosition` on line `pos.line` of `b`.
  if pos.line < 0 or pos.line >= b.len:
    return ""
  b.getLine(pos.line).getWordAtPosition(pos.column)

proc isPositionInWord*(b: TextBuffer, pos: BufferPosition, word: string): bool =
  ## Check if the position is part of a word that matches the given word.
  ## Word boundaries are determined by `isWordChar`, which treats Unicode
  ## letters (CJK, accented Latin, etc.) as word characters.
  ## Used for currentWord highlighting.
  if word.len == 0:
    return false

  if pos.line < 0 or pos.line >= b.len:
    return false

  # Compared byte for byte against the word the cursor produced, so the slice
  # must keep the source bytes rather than re-encode them.
  let line = b.getLine(pos.line)
  let span = line.wordBytesAt(pos.column)
  span.len == word.len and
    line.toOpenArray(span.a, span.b) == word.toOpenArray(0, word.high)

proc `[][]`*(b: TextBuffer, lineIndex, colIndex: int): char =
  ## Bracket operator for accessing character at (line, column)
  b[lineIndex][colIndex]

proc getChangePosition*(change: BufferChange): BufferPosition =
  ## Get the starting position of a change
  case change.kind
  of ckInsertText:
    return change.insertPos
  of ckDeleteText:
    return change.deletePos
  of ckInsertLine:
    return BufferPosition(line: change.insertLineIdx, column: 0)
  of ckDeleteLine:
    return BufferPosition(line: change.deleteLineIdx, column: 0)
  of ckDeleteRange:
    return change.deleteStartPos
  of ckReplaceLine:
    return BufferPosition(line: change.replaceLineIdx, column: 0)
  of ckReplaceLines:
    if change.replaceLinesCursor.isSome:
      return change.replaceLinesCursor.get
    let hunks = change.replaceLinesHunks
    return BufferPosition(
      line: (if hunks.len > 0: hunks[0].start else: 0),
      column: change.replaceLinesColumn,
    )
  of ckTransaction:
    # For transactions, return the saved cursor position if available,
    # otherwise fall back to the position of the first change
    if change.transactionCursorPos.isSome:
      return change.transactionCursorPos.get
    elif change.transactionChanges.len > 0:
      return getChangePosition(change.transactionChanges[0])
    else:
      return BufferPosition(line: 0, column: 0)
  of ckSnapshot:
    return change.snapshotCursorPos

proc copyCommonFields*(dst: var BufferChange, src: BufferChange) =
  ## Give `dst` the fields of `src` that every kind has, but for the line
  ## arrays saved for undo, so an entry remade as another kind keeps them all.
  dst.startSeq = src.startSeq
  dst.endSeq = src.endSeq
  dst.id = src.id
  dst.textIdBefore = src.textIdBefore
  dst.textIdAfter = src.textIdAfter
  dst.marksAcross = src.marksAcross
  dst.isReload = src.isReload
  dst.reloadChangeList = src.reloadChangeList
  dst.reloadChargeLines = src.reloadChargeLines
  dst.reloadChargeBytes = src.reloadChargeBytes
  dst.visualAcross = src.visualAcross
  dst.time = src.time

func isRestored*(change: BufferChange): bool =
  ## Whether `change` was read from the undofile, so it checks the text
  ## before it applies. The PieceTable turns it into a snapshot when first
  ## applied; the other backends keep it as it is.
  change.kind == ckReplaceLines and change.replaceLinesRestored

func givesRowsUp*(change: BufferChange): bool =
  ## Whether `change` gives rows up, losing their bookmarks for good.
  if change.kind != ckReplaceLines:
    return false
  if change.replaceLinesRows != rrKeep:
    return true
  for hunk in change.replaceLinesHunks:
    if hunk.oldText.len > hunk.newText.len:
      return true

iterator modifiedLinesOf*(change: BufferChange): int =
  ## The lines a change leaves marked modified in the sidebar. For
  ## ckReplaceLines, each span marks the rows its line-by-line edits would,
  ## but a row given back its own text stays unmarked.
  if change.kind != ckReplaceLines:
    yield getChangePosition(change).line
  else:
    var marked: seq[int]
    for hunk in change.replaceLinesHunks:
      let
        pos = hunk.start
        oldCount = hunk.oldText.len
        newCount = hunk.newText.len
        kept = (if change.replaceLinesRows == rrKeep: min(oldCount, newCount)
        else: 0)
      # A span moves the mark the one above left on the row it closed over.
      let
        rowsAt = pos + kept
        dropped = oldCount - kept
      var i = marked.high
      while i >= 0 and marked[i] >= rowsAt:
        if marked[i] < rowsAt + dropped:
          marked.delete(i)
        else:
          marked[i] += newCount - oldCount
        dec i
      if change.replaceLinesRows == rrKeep:
        for i in 0 ..< kept:
          if hunk.oldText[i] != hunk.newText[i]:
            marked.add pos + i
        if oldCount > newCount:
          marked.add pos + kept
      elif oldCount > 0:
        # Nothing was overwritten in place: the departing rows leave their
        # mark on the row below, as deleting them line by line would.
        marked.add pos + newCount
    for line in marked:
      yield line

proc countNewlines(s: string): int {.inline.} =
  for c in s:
    if c == '\n':
      inc result

proc rowsOf*(change: BufferChange): seq[RowRange]

proc rowsOfAll*(changes: openArray[BufferChange]): seq[RowRange] =
  ## The rows `changes`, one after the other, rewrote.
  var parts = newSeqOfCap[seq[RowRange]](changes.len)
  for change in changes:
    parts.add change.rowsOf
  composeAll(move parts)

proc everyRow*(before, after: int): seq[RowRange] =
  ## All rows, for a change that holds a write no one recorded: the undofile
  ## then compares the two texts whole.
  @[RowRange(start: 0, before: before, after: after)]

proc rowsOf*(change: BufferChange): seq[RowRange] =
  ## The rows `change` rewrote, in LineHunk's coordinates: wide rather than
  ## short, as a row rewritten to itself costs a read and a row missed
  ## breaks the undofile. A transaction's are composed.
  case change.kind
  of ckInsertText:
    @[
      RowRange(
        start: change.insertPos.line,
        before: 1,
        after: 1 + countNewlines(change.insertText),
      )
    ]
  of ckDeleteText:
    @[
      RowRange(
        start: change.deletePos.line,
        before: 1 + countNewlines(change.deletedText),
        after: 1,
      )
    ]
  of ckInsertLine:
    @[RowRange(start: change.insertLineIdx, before: 0, after: 1)]
  of ckDeleteLine:
    @[RowRange(start: change.deleteLineIdx, before: 1, after: 0)]
  of ckReplaceLine:
    @[RowRange(start: change.replaceLineIdx, before: 1, after: 1)]
  of ckDeleteRange:
    @[
      RowRange(
        start: change.deleteStartPos.line,
        before: 1 + countNewlines(change.deletedRangeText),
        after: 1,
      )
    ]
  of ckReplaceLines:
    var ranges = newSeqOfCap[RowRange](change.replaceLinesHunks.len)
    for hunk in change.replaceLinesHunks:
      ranges.add RowRange(
        start: hunk.start, before: hunk.oldText.len, after: hunk.newText.len
      )
    ranges
  of ckTransaction:
    change.transactionChanges.rowsOfAll
  of ckSnapshot:
    var ranges = newSeqOfCap[RowRange](change.snapshotRanges.len)
    for i in 0 ..< change.snapshotRanges.len:
      ranges.add change.snapshotRanges[i]
    ranges

proc unixNow*(): int64 =
  getTime().toUnix

func savedMarks*(marks: NamedMarks): seq[SavedMark] =
  ## The marks that are set, for an undo entry to keep.
  for name, pos in marks:
    if pos.isSome:
      result.add (name, pos.get)

proc putBack*(marks: var NamedMarks, saved: openArray[SavedMark]) =
  ## Set the `saved` marks again, leaving the rest be.
  for (name, pos) in saved:
    marks[name] = some(pos)

func markAcrossEdit(pos: BufferPosition, edit: SpanEdit): Option[BufferPosition] =
  ## Vim's mark_adjust: where a mark at `pos` goes across `edit`, none when
  ## its row is deleted. An edit within a line moves no mark.
  result = some(pos)
  let rows = edit.rows
  if rows.isNone:
    return
  if pos.line >= rows.get.start + rows.get.before:
    result.get.line += rows.get.after - rows.get.before
  elif pos.line >= rows.get.start:
    result = none(BufferPosition)

proc moveNamedMarks(b: TextBuffer, edit: SpanEdit) =
  ## Drop marks on deleted rows, move the rest with their rows.
  for mark in b.namedMarks.mitems:
    if mark.isSome:
      mark = markAcrossEdit(mark.get, edit)

func boxed*(area: Option[VisualArea]): ref VisualArea =
  if area.isSome:
    result = new VisualArea
    result[] = area.get

proc moveLastVisual(b: TextBuffer, move: RowMove) =
  ## Move the last Visual area's ends across `move`.
  if b.lastVisual.isSome:
    b.lastVisual.get.start.line = b.lastVisual.get.start.line.moved(move)
    b.lastVisual.get.cursor.line = b.lastVisual.get.cursor.line.moved(move)

proc moveLastVisualEnds*(b: TextBuffer, start, cursor: Option[BufferPosition]) =
  ## Place each re-placed end of the last Visual area.
  if b.lastVisual.isSome:
    if start.isSome:
      b.lastVisual.get.start = start.get
    if cursor.isSome:
      b.lastVisual.get.cursor = cursor.get

type JoinSpan = object
  first: BufferPosition ## where the join starts
  joinedLine: int ## the line pulled up onto `first.line`

func joinSpan(change: BufferChange): Option[JoinSpan] =
  ## Lines `change` joins, if any; splits move no column, as in Vim.
  if change.kind == ckDeleteRange:
    let joinedLine = change.deleteEndPos.line + ord(change.deleteJoinedNextLine)
    if joinedLine > change.deleteStartPos.line:
      return some(JoinSpan(first: change.deleteStartPos, joinedLine: joinedLine))

func acrossJoin(
    span: JoinSpan, pos: BufferPosition, keepDropped: bool
): Option[BufferPosition] =
  ## Where `pos` lands across the join (Vim's mark_col_adjust), unclamped;
  ## none when outside it.
  if pos < span.first or pos.line > span.joinedLine:
    return
  if pos.line == span.first.line:
    return some(pos)
  if pos.line == span.joinedLine or keepDropped:
    return some(
      BufferPosition(line: span.first.line, column: span.first.column + pos.column)
    )

proc insert[T](x: var seq[T], v: T, i, count: int) =
  ## `count` copies of `v` at `i`, tail moved once. Plain-seq twin of the
  ## CowSeq overload.
  if count <= 0:
    return
  let oldLen = x.len
  x.setLen(oldLen + count)
  for j in countdown(oldLen - 1, i):
    x[j + count] = x[j]
  for j in 0 ..< count:
    x[i + j] = v

proc delete[T](x: var seq[T], i, count: int) =
  ## `count` elements dropped from `i`, tail moved once. Stops at the end
  ## rather than raising if `count` overruns.
  if count <= 0:
    return
  let
    oldLen = x.len
    removable = min(count, oldLen - i)
  if removable <= 0:
    return
  for j in i ..< oldLen - removable:
    x[j] = x[j + removable]
  x.setLen(oldLen - removable)

template shiftPerLineArray(arr: untyped, freshValue: untyped, rows: RowSpan) =
  ## Shift a per-line side array across `rows`; clamps to `arr.len` so a short
  ## NoUndo array degrades gracefully instead of raising IndexDefect.
  if rows.start < 0 or rows.start > arr.len:
    logDebug(
      "buffer",
      "shiftPerLineArray clamp: " & astToStr(arr) & " idx=" & $rows.start & " len=" &
        $arr.len,
    )
  else:
    arr.delete(rows.start, rows.before)
    arr.insert(freshValue, rows.start, rows.after)

func shiftsTopDown(rows: openArray[RowSpan], arrLen: int): bool =
  ## Whether `rows`, taken in order, go top down and apart within `arrLen`.
  var
    below = 0 # First row not yet passed
    shift = 0
  for r in rows:
    let at = r.start - shift
    if at < below or at > arrLen or r.before < 0 or r.after < 0:
      return false
    below = at + r.before
    shift += r.after - r.before
  below <= arrLen

proc assignShifted[T](arr: var seq[T], s: sink seq[T]) =
  arr = s

proc assignShifted[T](arr: var CowSeq[T], s: sink seq[T]) =
  arr = initCowSeq(s)

template shiftPerLineArrayAcross(
    arr: untyped, freshValue: untyped, rows: openArray[RowSpan]
) =
  ## Shift a per-line side array across `rows` in one pass when they go top
  ## down, else one by one. No rows leave it be: a rebuilt `lineMarkers` would
  ## stop sharing its storage with the undo entries.
  if rows.len == 0:
    discard
  elif rows.len == 1 or not rows.shiftsTopDown(arr.len):
    for r in rows:
      shiftPerLineArray(arr, freshValue, r)
  else:
    var net = 0
    for r in rows:
      net += r.after - r.before
    var
      shifted = newSeqOfCap[typeof(freshValue)](arr.len + net)
      src = 0 # Next row to copy
      shift = 0
    for r in rows:
      let at = r.start - shift
      for j in src ..< at:
        shifted.add arr[j]
      for _ in 0 ..< r.after:
        shifted.add freshValue
      src = at + r.before
      shift += r.after - r.before
    for j in src ..< arr.len:
      shifted.add arr[j]
    arr.assignShifted(move shifted)

func span*(d: BufferDiagnostic): Span =
  Span(
    first: BufferPosition(line: d.startLine, column: d.startCol),
    last: BufferPosition(line: d.endLine, column: d.endCol),
  )

proc setSpan*(d: var BufferDiagnostic, span: Span) =
  d.startLine = span.first.line
  d.startCol = span.first.column
  d.endLine = span.last.line
  d.endCol = span.last.column

iterator startingOn*(
    report: DiagnosticReport, lines: Slice[int]
): lent BufferDiagnostic =
  ## Diagnostics of `report` starting on `lines`, in start order.
  var i = report.items.lowerBound(
    lines.a,
    proc(d: BufferDiagnostic, line: int): int =
      cmp(d.startLine, line),
  )
  while i < report.items.len and report.items[i].startLine <= lines.b:
    yield report.items[i]
    inc i

func rowEdit(row, before, after: int): SpanEdit =
  ## Replace `before` whole rows at `row` with `after` rows.
  SpanEdit(
    start: BufferPosition(line: row),
    oldEnd: BufferPosition(line: row + before),
    newEnd: BufferPosition(line: row + after),
    rowsAt: raStart,
  )

func tailColumns(text: string): int =
  ## Columns of `text` after its last line break.
  var i = text.high
  while i >= 0 and text[i] != '\n':
    dec i
  text[i + 1 .. ^1].charLen

proc lineEdit(row: int, old, new: string): Option[SpanEdit] =
  ## Diff of rewriting line `row` from `old` to `new`; none when equal.
  if old == new:
    return
  let shorter = min(old.len, new.len)
  var head = 0
  while head < shorter and old[head] == new[head]:
    inc head
  var tail = 0
  while tail < shorter - head and old[old.high - tail] == new[new.high - tail]:
    inc tail
  while head > 0 and (
    (head < old.len and old[head].isContinuationByte) or
    (head < new.len and new[head].isContinuationByte)
  )
  :
    dec head
  while tail > 0 and
      (old[old.len - tail].isContinuationByte or new[new.len - tail].isContinuationByte):
    dec tail
  some(
    SpanEdit(
      start: BufferPosition(line: row, column: old.byteToCharPos(head)),
      oldEnd: BufferPosition(line: row, column: old.byteToCharPos(old.len - tail)),
      newEnd: BufferPosition(line: row, column: new.byteToCharPos(new.len - tail)),
      atLineEnd: tail == 0,
      guessed: true,
    )
  )

func seamLine(change: BufferChange): int =
  ## Line whose columns a seam broke, -1 when none.
  case change.kind
  of ckInsertText:
    if countNewlines(change.insertText) == 0 and
        change.insertColDelta != change.insertText.charLen:
      return change.insertPos.line
  of ckDeleteText:
    if countNewlines(change.deletedText) == 0 and
        change.deleteColDelta != -change.deletedText.charLen:
      return change.deletePos.line
  of ckDeleteRange:
    if change.deleteStartPos.line == change.deleteEndPos.line and
        not change.deleteJoinedNextLine and
        -change.deleteRangeColDelta != change.deletedRangeText.charLen:
      return change.deleteStartPos.line
  else:
    discard
  -1

type MadeStep = object
  ## An edit a change makes, and the rows whose marks a filter hands over to
  ## the new rows once it is made.
  edit: SpanEdit
  handOver: Option[RowSpan]

iterator filterSteps(hunk: LineHunk): MadeStep =
  ## `hunk` as Vim's filter makes it: its output read in below the old rows,
  ## the marks on as many old rows handed over to it, then the old rows gone.
  let
    old = hunk.oldText.len
    new = hunk.newText.len
  if new > 0:
    yield MadeStep(
      edit: rowEdit(hunk.start + old, 0, new),
      handOver:
        if old > 0:
          some(RowSpan(start: hunk.start, before: old, after: new))
        else:
          none(RowSpan),
    )
  if old > 0:
    yield MadeStep(edit: rowEdit(hunk.start, old, 0))

iterator spanEdits(change: BufferChange): SpanEdit =
  ## Text `change` replaced; skips a seam-broken line so its followers stay.
  case change.kind
  of ckInsertText:
    let
      pos = change.insertPos
      rows = countNewlines(change.insertText)
    if rows > 0 and change.insertOpenLine != olNone:
      yield rowEdit(pos.line + ord(change.insertOpenLine == olBelow), 0, rows)
    elif rows > 0 and change.insertSplitTailLen <= 0:
      # A break at end of line splits like `o`: the head stays as text, the
      # rest arrives as whole rows below.
      let head = change.insertText.find('\n')
      if head > 0:
        yield SpanEdit(
          start: pos,
          oldEnd: pos,
          newEnd: BufferPosition(
            line: pos.line, column: pos.column + change.insertText[0 ..< head].charLen
          ),
          atLineEnd: true,
        )
      yield rowEdit(pos.line + 1, 0, rows)
    elif rows > 0 or (change.seamLine < 0 and change.insertColDelta > 0):
      yield SpanEdit(
        start: pos,
        oldEnd: pos,
        newEnd:
          if rows > 0:
            BufferPosition(line: pos.line + rows, column: change.insertText.tailColumns)
          else:
            BufferPosition(line: pos.line, column: pos.column + change.insertColDelta),
        atLineEnd: change.insertSplitTailLen <= 0,
        rowsAt: if pos.column == 0 and rows > 0: raSplitStart else: raBelow,
      )
  of ckDeleteText:
    let
      pos = change.deletePos
      rows = countNewlines(change.deletedText)
    if rows > 0 or (change.seamLine < 0 and change.deleteColDelta < 0):
      yield SpanEdit(
        start: pos,
        oldEnd:
          if rows > 0:
            BufferPosition(
              line: pos.line + rows, column: change.deletedText.tailColumns
            )
          else:
            BufferPosition(line: pos.line, column: pos.column - change.deleteColDelta),
        newEnd: pos,
      )
  of ckInsertLine:
    yield rowEdit(change.insertLineIdx, 0, 1)
  of ckDeleteLine:
    yield rowEdit(change.deleteLineIdx, 1, 0)
  of ckDeleteRange:
    let
      start = change.deleteStartPos
      last = change.deleteEndPos
      inLine = start.line == last.line and not change.deleteJoinedNextLine
    if change.seamLine < 0:
      let oldEnd =
        if change.deleteJoinedNextLine:
          BufferPosition(line: last.line + 1)
        elif inLine:
          BufferPosition(
            line: start.line, column: start.column - change.deleteRangeColDelta
          )
        else:
          BufferPosition(
            line: start.line + countNewlines(change.deletedRangeText),
            column: change.deletedRangeText.tailColumns,
          )
      if start < oldEnd:
        yield SpanEdit(start: start, oldEnd: oldEnd, newEnd: start)
  of ckReplaceLine:
    let edit = lineEdit(
      change.replaceLineIdx, change.replaceLineOldText, change.replaceLineNewText
    )
    if edit.isSome:
      yield edit.get
  of ckReplaceLines:
    for hunk in change.replaceLinesHunks:
      let
        row = hunk.start
        oldCount = hunk.oldText.len
        newCount = hunk.newText.len
      case change.replaceLinesRows
      of rrKeep:
        let overlap = min(oldCount, newCount)
        for i in 0 ..< overlap:
          let edit = lineEdit(row + i, hunk.oldText[i], hunk.newText[i])
          if edit.isSome:
            yield edit.get
        if oldCount != newCount:
          yield rowEdit(row + overlap, oldCount - overlap, newCount - overlap)
      of rrFilter:
        for step in hunk.filterSteps:
          yield step.edit
      of rrRewrite:
        if oldCount > 0 or newCount > 0:
          yield rowEdit(row, oldCount, newCount)
  of ckSnapshot:
    for i in 0 ..< change.snapshotEdits.len:
      yield change.snapshotEdits[i]
  of ckTransaction:
    discard

iterator madeSteps(change: BufferChange): MadeStep =
  ## The edits `change` makes, with what a filter hands over between them.
  if change.kind == ckReplaceLines and change.replaceLinesRows == rrFilter:
    for hunk in change.replaceLinesHunks:
      for step in hunk.filterSteps:
        yield step
  else:
    for edit in change.spanEdits:
      yield MadeStep(edit: edit)

iterator savedRows(change: BufferChange): RowSpan =
  ## Rows `change` rewrote, as Vim's undo saves them. Skipped when it added or
  ## dropped none.
  case change.kind
  of ckInsertText:
    let added = countNewlines(change.insertText)
    if added > 0:
      let pos = change.insertPos
      yield (
        case change.insertOpenLine
        of olNone: RowSpan(start: pos.line, before: 1, after: added + 1)
        of olBelow: RowSpan(start: pos.line + 1, after: added)
        of olAbove: RowSpan(start: pos.line, after: added)
      )
  of ckDeleteText:
    let dropped = countNewlines(change.deletedText)
    if dropped > 0:
      yield RowSpan(start: change.deletePos.line, before: dropped + 1, after: 1)
  of ckInsertLine:
    yield RowSpan(start: change.insertLineIdx, after: 1)
  of ckDeleteLine:
    yield RowSpan(start: change.deleteLineIdx, before: 1)
  of ckDeleteRange:
    let dropped =
      change.deleteEndPos.line - change.deleteStartPos.line +
      ord(change.deleteJoinedNextLine)
    if dropped > 0:
      yield RowSpan(start: change.deleteStartPos.line, before: dropped + 1, after: 1)
  of ckReplaceLines:
    if change.replaceLinesRestored:
      for rows in change.replaceLinesSavedRows:
        yield rows
    else:
      for hunk in change.replaceLinesHunks:
        let
          old = hunk.oldText.len
          new = hunk.newText.len
        if change.replaceLinesRows != rrKeep and old > 0 and new > 0:
          # As Vim's filter saves them: the new rows added below the old ones,
          # then the old ones deleted.
          yield RowSpan(start: hunk.start + old, after: new)
          yield RowSpan(start: hunk.start, before: old)
        elif old != new:
          yield RowSpan(start: hunk.start, before: old, after: new)
  of ckSnapshot:
    for i in 0 ..< change.snapshotRows.len:
      yield change.snapshotRows[i]
  of ckTransaction:
    if change.transactionRows.isSome:
      for rows in change.transactionRows.get:
        yield rows
  of ckReplaceLine:
    discard

proc addSavedRowSpans(spans: var seq[RowSpan], change: BufferChange) =
  if change.kind == ckTransaction and change.transactionRows.isNone:
    for inner in change.transactionChanges:
      spans.addSavedRowSpans(inner)
  else:
    for rows in change.savedRows:
      spans.add rows

proc savedRowSpans*(change: BufferChange): seq[RowSpan] =
  ## The rows undo and redo of `change` move the folds, the named marks, the
  ## last Visual area and the jump list across, in the order redo meets them;
  ## undo meets them backwards, each turned around.
  result.addSavedRowSpans(change)

proc addNotedRows(rows: var seq[int], change: BufferChange) =
  case change.kind
  of ckTransaction:
    if change.transactionNotedRow.isSome:
      rows.add change.transactionNotedRow.get
    else:
      for inner in change.transactionChanges:
        rows.addNotedRows(inner)
  of ckSnapshot:
    let noted = change.snapshotNotedRows
    if noted.len == 0:
      rows.add change.snapshotCursorPos.line
    else:
      for i in 0 ..< noted.len:
        rows.add noted[i]
  else:
    let first = rows.len
    if change.kind == ckReplaceLines and change.replaceLinesRestored:
      for row in change.replaceLinesNotedRows:
        rows.add row
    else:
      # The rows a snapshot of the same change records, so backends agree.
      for edit in change.spanEdits:
        rows.add edit.start.line
    if rows.len == first:
      rows.add getChangePosition(change).line

proc notedRows*(change: BufferChange): seq[int] =
  ## The rows undo and redo of `change` put on the changelist, in the order
  ## redo meets them; undo meets them backwards.
  result.addNotedRows(change)

proc restoredAsSnapshot*(b: TextBuffer, change: BufferChange): BufferChange =
  ## The PieceTable entry on the other side of the read entry `change`, about
  ## to be applied: the tree and markers as they are now, the rest from it.
  ## Its `modifiedLinesDelta` is left to the caller, who has both sides.
  result = BufferChange(kind: ckSnapshot)
  result.copyCommonFields(change)
  result.snapshotData = b.storage.pieceTable.takeSnapshot()
  result.snapshotCursorPos = getChangePosition(change)
  result.snapshotLineMarkers = b.lineMarkers
  result.snapshotBookmarks = b.bookmarks
  var edits: seq[SpanEdit]
  for edit in change.spanEdits:
    edits.add edit
  result.snapshotEdits = initCowSeq(move edits)
  result.snapshotRows = initCowSeq(change.replaceLinesSavedRows)
  result.snapshotNotedRows = initCowSeq(change.notedRows)
  result.snapshotRanges = initCowSeq(change.rowsOf)

proc notifyRowsMoved(b: TextBuffer, move: RowMove) =
  if b.rowMovesStopped > 0 or b.rowsMovedHook == nil:
    return
  if b.inTransaction and b.rowsRestore == nil and b.rowsSaveHook != nil:
    b.rowsRestore = b.rowsSaveHook(b)
  b.rowsMovedHook(b, move)

proc stopRowMoves(b: TextBuffer) =
  inc b.rowMovesStopped

proc resumeRowMoves(b: TextBuffer) =
  dec b.rowMovesStopped

proc putRowsBack(b: TextBuffer) =
  ## Put the positions `rowsMovedHook` moved in the open transaction back as
  ## it found them.
  if b.rowsRestore != nil:
    let restore = b.rowsRestore
    b.rowsRestore = nil
    restore()

proc forgetSavedRows*(b: TextBuffer) =
  ## Drop what a rollback of the open transaction would put back: it ended.
  b.rowsRestore = nil

template rollingBackRows*(b: TextBuffer, body: untyped) =
  ## Run `body`, rolling back the open transaction, and put the positions
  ## `rowsMovedHook` moved in it back as it found them, rather than move them
  ## back: rows its edits deleted took what was on them to one row.
  bind stopRowMoves, resumeRowMoves, putRowsBack
  stopRowMoves(b)
  try:
    body
  finally:
    resumeRowMoves(b)
    putRowsBack(b)

template replacingSpan*(b: TextBuffer, edit: SpanEdit, body: untyped) =
  ## Run `body`, edits replacing a span, and move the last Visual area and
  ## the rows kept outside the buffer once, across `edit` as `body` leaves
  ## it, as Neovim's nvim_buf_set_text moves them: not across each of the
  ## edits.
  bind stopRowMoves, resumeRowMoves, moveLastVisual, notifyRowsMoved, replaceMove
  let visualBefore = b.lastVisual
  stopRowMoves(b)
  try:
    body
  finally:
    resumeRowMoves(b)
    if edit.oldEnd != edit.start or edit.newEnd != edit.start:
      let move = replaceMove(edit)
      b.lastVisual = visualBefore
      moveLastVisual(b, move)
      notifyRowsMoved(b, move)

func handedOver(pos: BufferPosition, move: RowMove): Option[BufferPosition] =
  ## Where a named mark at `pos` goes across `move`; none when it goes.
  if move.drops(pos.line):
    none(BufferPosition)
  else:
    some(BufferPosition(line: pos.line.moved(move), column: pos.column))

iterator restoreMoves(rows: openArray[RowSpan], undone: bool): RowMove =
  ## The moves undo (`undone`) or redo of edits to `rows` makes, as Vim's
  ## u_undoredo does.
  if undone:
    for i in countdown(rows.high, 0):
      yield restoreMove(
        RowSpan(start: rows[i].start, before: rows[i].after, after: rows[i].before)
      )
  else:
    for r in rows:
      yield restoreMove(r)

proc restoreRows*(
    b: TextBuffer, rows: openArray[RowSpan], undone: bool, visual = false
) =
  ## Move the named marks, the jump list and, when `visual`, the last Visual
  ## area across undo (`undone`) or redo of edits to `rows`.
  for move in rows.restoreMoves(undone):
    if visual:
      b.moveLastVisual(move)
    for mark in b.namedMarks.mitems:
      if mark.isSome:
        mark = mark.get.handedOver(move)
    b.notifyRowsMoved(move)

proc rowsAcrossUndo*(b: TextBuffer, change: BufferChange, undone: bool) =
  ## Move the folds, the named marks, the last Visual area, unless `change`
  ## restores it, and the jump list across undo/redo of `change`.
  if b.rowsHeld > 0:
    return
  let visual = change.visualAcross == nil and b.lastVisual.isSome
  if not visual and b.rowsMovedHook == nil and b.foldState.folds.len == 0 and
      b.namedMarks == default(NamedMarks):
    return
  var rows: seq[RowSpan]
  for r in change.savedRows:
    rows.add r
  if b.foldState.folds.len > 0:
    if undone:
      for i in countdown(rows.high, 0):
        b.foldState.restore(
          RowSpan(start: rows[i].start, before: rows[i].after, after: rows[i].before)
        )
    else:
      for r in rows:
        b.foldState.restore(r)
  b.restoreRows(rows, undone, visual)

template holdingRows*(b: TextBuffer, change: BufferChange, body: untyped) =
  ## Run `body`, undoing or redoing the changes of the transaction `change`,
  ## without moving what sits on rows across each when it saved its rows.
  let held = change.transactionRows.isSome
  if held:
    inc b.rowsHeld
  try:
    body
  finally:
    if held:
      dec b.rowsHeld

proc moveDiagnostics(b: TextBuffer, edit: SpanEdit) =
  ## Move diagnostics across `edit`; drop those it deleted.
  for source in DiagnosticSource:
    template items(): untyped =
      b.diagnostics[source].items

    var
      kept = 0
      changed = false
    for i in 0 ..< items.len:
      let span = items[i].span
      if not (span.last < edit.start):
        if edit.deletes(span):
          changed = true
          continue
        let after = span.moved(edit)
        if after != span:
          items[i].setSpan(after)
          changed = true
      if kept != i:
        items[kept] = move(items[i])
      inc kept
    items.setLen(kept)
    if changed and source == dsrcLsp:
      b.diagnosticsDirty = true
    if b.awaitedReports[source].id != 0:
      b.awaitedReports[source].edits.record(edit)

const AllFollowers* = {EditFollower.low .. EditFollower.high}

func takenBackInOrder(edits: openArray[SpanEdit]): seq[SpanEdit] =
  ## The edits that take back `edits`, top down when `edits` go top down so
  ## the followers can shift in one pass.
  if edits.goesTopDown:
    var shift = 0
    for edit in edits:
      # The edits above move this one up by what they added.
      var back = edit.reversed
      back.start.line -= shift
      back.oldEnd.line -= shift
      back.newEnd.line -= shift
      result.add back
      shift += edit.newEnd.line - edit.oldEnd.line
  else:
    for i in countdown(edits.high, 0):
      result.add edits[i].reversed

const BatchedFollowers = {efSemantic, efLineArrays}
  ## Followers moved across all of a change's edits at once; moving them per
  ## edit is quadratic.

proc shiftLineArrays(
    b: TextBuffer, edits: openArray[SpanEdit], fresh: LineModificationKind
) =
  ## Shift `lineMarkers` and `modifiedLines` across `edits`; added rows get no
  ## marker and `fresh`.
  var rows: seq[RowSpan]
  for edit in edits:
    let r = edit.rows
    if r.isSome:
      rows.add r.get
  shiftPerLineArrayAcross(b.lineMarkers, none(LineMarkerKind), rows)
  shiftPerLineArrayAcross(b.modifiedLines, fresh, rows)

proc followAll(
    b: TextBuffer, edits: openArray[SpanEdit], followers: set[EditFollower]
) =
  ## Move the batched ones of `followers` across `edits`, applied in order.
  if efSemantic in followers:
    b.highlight.semanticMoveAcross(edits)
  if efLineArrays in followers:
    b.shiftLineArrays(edits, lmkInserted)

func joins(j: FoldJoin, added: int): bool =
  case j
  of fjNone:
    false
  of fjTyped:
    added == 1
  of fjPasted:
    true

proc moveEditAnchor(b: TextBuffer, move: RowMove) =
  ## Move the edit anchor across `move`; rows that go take it.
  if b.editAnchor.isSome and b.editAnchor.get.line >= 0:
    let line = b.editAnchor.get.line
    b.editAnchor.get.line =
      if move.drops(line):
        -1
      else:
        line.moved(move)

proc follow(
    b: TextBuffer, edit: SpanEdit, followers: set[EditFollower], join = fjNone
) {.raises: [].} =
  ## Move `followers` across `edit`, whose added rows below a fold's last line
  ## join it by `join`.
  if efSemantic in followers:
    b.highlight.semanticMoveAcross(edit)
  let rows = edit.rows
  let move =
    if rows.isSome and (
      (efEditAnchor in followers and b.editAnchor.isSome) or
      followers * {efLastVisual, efRowsMoved} != {}
    ):
      edit.rowMove
    else:
      none(RowMove)
  if rows.isSome:
    let rows = rows.get
    template shift(onDelete, onInsert: untyped) =
      if rows.before > 0:
        onDelete(rows.start, rows.before)
      if rows.after > 0:
        onInsert(rows.start, rows.after)

    if efFolds in followers:
      if rows.before == 0 and join.joins(rows.after):
        b.foldState.insertRows(edit.markRows.get.start, rows.after, join = true)
      elif edit.rowsAt == raStart and rows.before > 0 and rows.after > 0:
        # Whole rows replaced at once, as only a coarse rewrite does.
        b.foldState.filterRows(rows)
      else:
        shift(b.foldState.deleteRows, b.foldState.insertRows)
    if efEditAnchor in followers and move.isSome:
      b.moveEditAnchor(move.get)
    if efBookmarks in followers:
      shift(b.adjustBookmarksForDelete, b.adjustBookmarksForInsert)
    if efLineArrays in followers:
      shiftPerLineArray(b.lineMarkers, none(LineMarkerKind), rows)
      shiftPerLineArray(b.modifiedLines, lmkInserted, rows)
  if move.isSome:
    if efLastVisual in followers:
      b.moveLastVisual(move.get)
    if efRowsMoved in followers:
      b.notifyRowsMoved(move.get)
  if efNamedMarks in followers:
    b.moveNamedMarks(edit)
  if efDiagnostics in followers:
    b.moveDiagnostics(edit)

proc handOver(b: TextBuffer, rows: RowSpan, followers: set[EditFollower]) =
  ## Move what follows the rows across a filter handing its old rows' marks
  ## over to its output; see handOverAdjusts.
  for (line1, last, amount) in rows.handOverAdjusts:
    let move = adjustMove(line1, last, amount)
    if efFolds in followers:
      b.foldState.markAdjust(line1, last - 1, amount, 0)
    if efEditAnchor in followers:
      b.moveEditAnchor(move)
    if efLastVisual in followers:
      b.moveLastVisual(move)
    if efRowsMoved in followers:
      b.notifyRowsMoved(move)
    if efNamedMarks in followers:
      for mark in b.namedMarks.mitems:
        if mark.isSome:
          mark = mark.get.handedOver(move)

proc dropRowsAbove*(b: TextBuffer, count: int) =
  ## The top `count` rows went before the text is refreshed, as Neovim's
  ## terminal moves its marks for the scrollback it cut: the named marks on
  ## them go, jumps and other positions on them land on the first row, and the
  ## rest move up. `count` may pass the rows the text still holds. Folds move
  ## with the text.
  if count <= 0:
    return
  let move = restoreMove(RowSpan(start: 0, before: count, after: 0))
  b.moveLastVisual(move)
  for mark in b.namedMarks.mitems:
    if mark.isSome:
      mark = mark.get.handedOver(move)
  b.notifyRowsMoved(move)

proc followBack*(
    b: TextBuffer, edits: openArray[SpanEdit], followers: set[EditFollower]
) =
  ## Move `followers` back across `edits` being undone.
  for i in countdown(edits.high, 0):
    b.follow(edits[i].reversed, followers)

# Folds made from the indent ('foldmethod' indent), which every change keeps
# up to date as Vim's changed_lines does: only around the rows it changed.

proc newIndentFoldFlag(parent, sibling: Option[Fold]): FoldFlag =
  ## The flag of a fold an edit made, as Vim's foldUpdateIEMSRecurse picks
  ## it: open in a fold opened by hand, else as the fold above it in the same
  ## fold, else as the fold it is in, else by 'foldlevel'.
  if parent.isSome and parent.get.flag == ffOpen:
    ffOpen
  elif sibling.isSome:
    sibling.get.flag
  elif parent.isSome:
    parent.get.flag
  else:
    ffLevel

proc placeIndentFolds(
    olds: openArray[Fold],
    oldDepths: openArray[int],
    runs: openArray[IndentFold],
    continues: openArray[int],
    prefixDepth: int,
    prefixSibling: proc(depth: int): Option[Fold],
): seq[Fold] =
  ## The folds for `runs`, each open or closed as the old fold it goes on from
  ## (`continues`, -1 for none), else as the first old fold of its depth it
  ## overlaps, else as a new fold. A new fold of depth up to `prefixDepth`
  ## with none above it among `runs` takes `prefixSibling`'s as the one above.
  var byDepth: seq[seq[int]] # the old folds of depth n + 1, which never overlap
  for i, depth in oldDepths:
    while byDepth.len < depth:
      byDepth.add @[]
    byDepth[depth - 1].add i
  var
    next = newSeq[int](byDepth.len)
    stack: seq[Fold] # the folds the current one is in
    lastAt: seq[Option[Fold]] # lastAt[n - 1]: the last fold of depth n so far
    prefixUntil = prefixDepth
  result = newSeqOfCap[Fold](runs.len)
  for k, run in runs:
    let d = run.depth - 1
    stack.setLen(min(stack.len, d))
    while lastAt.len <= d:
      lastAt.add none(Fold)
    var new = Fold(startLine: run.startLine, endLine: run.endLine, source: fsIndent)
    var old = continues[k]
    if old < 0 and d < byDepth.len:
      while next[d] < byDepth[d].len and
          olds[byDepth[d][next[d]]].endLine < run.startLine:
        inc next[d]
      if next[d] < byDepth[d].len and olds[byDepth[d][next[d]]].startLine <= run.endLine:
        old = byDepth[d][next[d]]
    if old >= 0:
      new.flag = olds[old].flag
    else:
      var sibling = lastAt[d]
      if sibling.isNone and run.depth <= prefixUntil:
        sibling = prefixSibling(run.depth)
      let parent =
        if stack.len > 0:
          some(stack[^1])
        else:
          none(Fold)
      new.flag = newIndentFoldFlag(parent, sibling)
    result.add new
    stack.add new
    lastAt[d] = some(new)
    # The folds deeper than it are in another fold from the ones to come.
    for deeper in d + 1 ..< lastAt.len:
      lastAt[deeper] = none(Fold)
    if continues[k] < 0:
      prefixUntil = min(prefixUntil, d)

proc noPrefix(depth: int): Option[Fold] =
  none(Fold)

proc rebuildIndentFolds(b: TextBuffer) =
  ## Make the indent folds from the whole text.
  let key = b.foldState.indentKey
  var levels = newSeqOfCap[int](b.len)
  for line in b.lines:
    levels.add indentFoldLevel(line, key.shiftWidth, key.tabStop)
  levels.resolveIndentFoldLevels
  let runs = foldsFromLevels(levels)
  var continues = newSeq[int](runs.len)
  for k in 0 ..< continues.len:
    continues[k] = -1
  b.foldState.replaceFolds(
    placeIndentFolds(
      b.foldState.folds, b.foldState.foldDepths, runs, continues, 0, noPrefix
    )
  )
  b.foldState.indentKey.stale = false

proc siblingAbove(state: FoldState, parent, before, lo: int): Option[Fold] =
  ## The last fold right in the fold at `parent` (-1: in none) among those
  ## before `before` that ends above row `lo`.
  proc lastChildBefore(state: FoldState, parent, before: int): int =
    result = before - 1
    while result >= 0 and result != parent and state.parentOf(result) != parent:
      result = state.parentOf(result)
    if result == parent:
      result = -1

  var i = state.lastChildBefore(parent, before)
  # Only the last one can hold `lo`: the ones before end above where it starts.
  if i >= 0 and state.folds[i].endLine >= lo:
    i = state.lastChildBefore(parent, i)
  if i >= 0:
    return some(state.folds[i])

proc updateIndentFolds(b: TextBuffer, first, last: int) =
  ## Make the indent folds again for a change to rows `first .. last`, as
  ## Vim's foldUpdateIEMS: only between the nearest rows above and below with
  ## a level of their own, which no change moves, the folds going on past
  ## them as they were.
  let n = b.len
  if n == 0:
    b.foldState.clearFolds()
    return
  let key = b.foldState.indentKey
  template level(row: int): int =
    indentFoldLevel(b.getLine(row), key.shiftWidth, key.tabStop)

  let
    first = clamp(first, 0, n - 1)
    last = clamp(last, first, n - 1)
  var
    p = first - 1
    q = last + 1
  while p >= 0 and level(p) < 0:
    dec p
  while q < n and level(q) < 0:
    inc q
  if p < 0 and q >= n:
    b.rebuildIndentFolds()
    return
  let
    lo = max(p, 0)
    hi = min(q, n - 1)
  var levels = newSeq[int](hi - lo + 1)
  for i in 0 ..< levels.len:
    levels[i] = level(lo + i)
  levels.resolveIndentFoldLevels
  let
    levelAbove =
      if p >= 0:
        levels[0]
      else:
        0
    levelBelow =
      if q < n:
        levels[^1]
      else:
        0

  # The old folds there: those starting in the rows and those around row `lo`.
  template folds(): untyped =
    b.foldState.items

  let
    blockStart = folds.lowerBound(lo, byStartLine)
    blockEnd = folds.lowerBound(hi + 1, byStartLine)
  var atLo = 0
  while blockStart + atLo < blockEnd and folds[blockStart + atLo].startLine == lo:
    inc atLo
  let around = levelAbove - (if p >= 0: atLo else: 0)
  if around < 0:
    b.rebuildIndentFolds()
    return
  var
    ancestors = newSeq[int](around) # outer first
    found = 0
  for i in b.foldState.foldsAround(lo):
    if found == around:
      break
    if folds[i].startLine < lo:
      inc found
      ancestors[around - found] = i
  if found < around:
    b.rebuildIndentFolds()
    return

  var
    olds: seq[int] # indices in `folds`, outer first
    oldDepths: seq[int]
    ends: seq[int]
  for a in ancestors:
    olds.add a
  for j in blockStart ..< blockEnd:
    olds.add j
  for j in olds:
    while ends.len > 0 and ends[^1] < folds[j].startLine:
      discard ends.pop
    ends.add folds[j].endLine
    oldDepths.add ends.len
  # The old folds holding rows `lo` and `hi`, by depth, which the folds of
  # the rows go on as past them.
  var holdingLo, holdingHi: seq[int]
  for k, j in olds:
    if p >= 0 and folds[j].startLine <= lo and folds[j].endLine >= lo:
      holdingLo.add k
    if q < n and folds[j].startLine <= hi and folds[j].endLine >= hi:
      holdingHi.add k
  if holdingLo.len != levelAbove or holdingHi.len != levelBelow:
    b.rebuildIndentFolds()
    return

  var
    runs = foldsFromLevels(levels, lo)
    continues = newSeq[int](runs.len)
  for k in 0 ..< runs.len:
    continues[k] = -1
    let depth = runs[k].depth
    if p >= 0 and runs[k].startLine == lo:
      continues[k] = holdingLo[depth - 1]
      runs[k].startLine = folds[olds[holdingLo[depth - 1]]].startLine
    if q < n and runs[k].endLine == hi and depth <= levelBelow:
      runs[k].endLine = folds[olds[holdingHi[depth - 1]]].endLine
  var oldFolds = newSeq[Fold](olds.len)
  for k, j in olds:
    oldFolds[k] = folds[j]
  let made = placeIndentFolds(
    oldFolds,
    oldDepths,
    runs,
    continues,
    if p >= 0:
      levelAbove + 1
    else:
      1,
    proc(depth: int): Option[Fold] =
      let parent =
        if depth == 1:
          -1
        else:
          olds[holdingLo[depth - 2]]
      siblingAbove(b.foldState, parent, blockStart, lo),
  )

  # Bump the gens only for what changed, so an edit leaving the folds as
  # they were keeps the index.
  var shape, flags = false
  template put(i: int, fold: Fold) =
    let was = b.foldState.items[i]
    if was.startLine != fold.startLine or was.endLine != fold.endLine:
      shape = true
    if was.flag != fold.flag:
      flags = true
    b.foldState.items[i] = fold

  # The folds going on from the ones around row `lo` keep their places.
  for k in 0 ..< around:
    put(ancestors[k], made[k])
  let inRows = made.len - around
  if inRows == blockEnd - blockStart:
    for k in 0 ..< inRows:
      put(blockStart + k, made[around + k])
  else:
    let below = folds[blockEnd .. ^1]
    folds.setLen(blockStart)
    for k in around ..< made.len:
      folds.add made[k]
    folds.add below
    shape = true
    flags = true
  if shape:
    b.foldState.shapeChanged
  if flags:
    b.foldState.flagsChanged

func changedRows(
    change: BufferChange, undone: bool
): tuple[all: bool, rows: Slice[int]] =
  ## The rows whose text `change` changed, as the text is after it or, when
  ## `undone`, before it; maybe more. `all` when it may be any row.
  case change.kind
  of ckInsertText:
    let p = change.insertPos.line
    (false, p .. p + countNewlines(change.insertText))
  of ckDeleteText:
    let p = change.deletePos.line
    (false, p .. p + countNewlines(change.deletedText))
  of ckInsertLine:
    (false, change.insertLineIdx .. change.insertLineIdx)
  of ckDeleteLine:
    (false, change.deleteLineIdx .. change.deleteLineIdx)
  of ckDeleteRange:
    (false, change.deleteStartPos.line .. change.deleteEndPos.line + 1)
  of ckReplaceLine:
    (false, change.replaceLineIdx .. change.replaceLineIdx)
  of ckReplaceLines:
    # Each hunk starts where the ones above it left the text.
    var
      rows = high(int) .. -1
      shift = 0
    for hunk in change.replaceLinesHunks:
      let
        start =
          if undone:
            hunk.start - shift
          else:
            hunk.start
        count = if undone: hunk.oldText.len else: hunk.newText.len
      rows = min(rows.a, start) .. max(rows.b, start + max(count, 1) - 1)
      shift += hunk.newText.len - hunk.oldText.len
    (false, rows)
  of ckTransaction:
    (false, 1 .. 0)
  of ckSnapshot:
    (true, 0 .. -1)

proc followIndentFolds(b: TextBuffer, change: BufferChange, undone: bool) =
  ## Keep the indent folds up to date across `change`, which the text and the
  ## other followers have taken already.
  if b.foldMethod != fmIndent or b.isUtilityBuffer or not b.foldState.indentKey.synced:
    return
  let (all, rows) = change.changedRows(undone)
  if all or b.foldState.indentKey.stale:
    b.rebuildIndentFolds()
  elif rows.a <= rows.b:
    b.updateIndentFolds(rows.a, rows.b)

proc syncIndentFolds*(b: TextBuffer, shiftWidth, tabStop: int) =
  ## With 'foldmethod' indent, make the folds from the whole text when they
  ## are not made yet or were made with other indent options. The changes keep
  ## them up to date otherwise.
  if b.foldMethod != fmIndent or b.isUtilityBuffer:
    return
  let key = b.foldState.indentKey
  if key.synced and key.shiftWidth == shiftWidth and key.tabStop == tabStop:
    return
  b.foldState.indentKey =
    IndentFoldKey(synced: true, shiftWidth: shiftWidth, tabStop: tabStop)
  b.rebuildIndentFolds()

proc remakeAllIndentFolds*(b: TextBuffer) =
  ## Make the indent folds from the whole text again, with the indent options
  ## they were made with: after the text was read anew, or undone or redone.
  if b.foldMethod == fmIndent and not b.isUtilityBuffer and b.foldState.indentKey.synced:
    b.rebuildIndentFolds()

proc followChange*(
    b: TextBuffer,
    change: BufferChange,
    followers: set[EditFollower] = AllFollowers,
    undone = false,
    recording = false,
    foldJoin = fjNone,
    indentFolds = true,
    made = false,
) =
  ## Move `followers` across `change` (or back when `undone`), joining folds by
  ## `foldJoin`. `recording` saves replaced text for the snapshot entry. Marks
  ## the semantic overlay up to date. `indentFolds` false leaves the indent
  ## folds as they are. `made` is `change` being made: a filter hands the
  ## marks on its old rows over to its output then, not when it is redone.
  var
    edits: seq[SpanEdit]
    handOvers: seq[Option[RowSpan]]
  for step in change.madeSteps:
    edits.add step.edit
    handOvers.add step.handOver
  let each = followers - BatchedFollowers
  if undone:
    b.followBack(edits, each)
    if followers * BatchedFollowers != {}:
      b.followAll(edits.takenBackInOrder, followers)
  else:
    for i, edit in edits:
      b.follow(edit, each, foldJoin)
      if made and handOvers[i].isSome:
        b.handOver(handOvers[i].get, each)
      if recording and b.pendingSnapshot.isSome:
        # Noting a row again just after itself changes nothing.
        if b.pendingSnapshotNotedRows.len == 0 or
            b.pendingSnapshotNotedRows[^1] != edit.start.line:
          b.pendingSnapshotNotedRows.add edit.start.line
        b.pendingSnapshotEdits.record(edit)
    if recording and edits.len == 0 and b.pendingSnapshot.isSome:
      # As `addNotedRows` does for a change that left the text as it was.
      b.pendingSnapshotNotedRows.add getChangePosition(change).line
    b.followAll(edits, followers)
  if efSemantic in followers and not b.highlight.isNil:
    let seam = change.seamLine
    if seam >= 0:
      # Its columns are stale.
      b.highlight.semantic.del(seam)
    b.highlight.semanticContentVersion = b.contentVersion
  # Undo and redo move the folds afterwards, and make the indent ones again
  # once done.
  if efFolds in followers and indentFolds:
    b.followIndentFolds(change, undone)

func markAcross*(pos: BufferPosition, change: BufferChange): Option[BufferPosition] =
  ## Where a mark at `pos` goes across `change` as it is made; none when its
  ## row is deleted.
  result = some(pos)
  # A change of spans edits top down, so the rest are below; a filter reads
  # its output in below the rows it then deletes.
  let topDown = change.kind == ckReplaceLines and change.replaceLinesRows != rrFilter
  for step in change.madeSteps:
    if topDown and step.edit.start.line > result.get.line:
      return
    result = markAcrossEdit(result.get, step.edit)
    if result.isNone:
      return
    if step.handOver.isSome:
      for (first, last, amount) in step.handOver.get.handOverAdjusts:
        result = result.get.handedOver(adjustMove(first, last, amount))
        if result.isNone:
          return

var awaitedReportIds = 0

proc awaitReport*(b: TextBuffer, source: DiagnosticSource): int =
  ## Watch edits from now on for a `source` report on current text; return its
  ## id for `setDiagnostics`. Replaces any earlier wait.
  inc awaitedReportIds
  b.awaitedReports[source] = AwaitedReport(id: awaitedReportIds)
  awaitedReportIds

proc stopAwaiting*(b: TextBuffer, source: DiagnosticSource, awaited: int) =
  ## Drop the wait for `awaited`, if still pending.
  if b.awaitedReports[source].id == awaited:
    b.awaitedReports[source] = AwaitedReport()

proc setDiagnostics*(
    b: TextBuffer,
    source: DiagnosticSource,
    items: sink seq[BufferDiagnostic],
    awaited = 0,
    owner = "",
): bool {.discardable.} =
  ## Replace `source` diagnostics with `owner`'s, saying whether taken. Moves
  ## the `awaited` report across edits since; drops it after. Empty ranges collapse.
  var
    items = items
    edits: seq[SpanEdit]
  if awaited != 0:
    if b.awaitedReports[source].id != awaited:
      return false
    edits = move(b.awaitedReports[source].edits)
    b.awaitedReports[source] = AwaitedReport()
  # Sort first; edits preserve order.
  items.sort(
    proc(x, y: BufferDiagnostic): int =
      cmp((x.startLine, x.startCol), (y.startLine, y.startCol))
  )
  var kept = 0
  for i in 0 ..< items.len:
    var
      span = items[i].span
      deleted = false
    if span.last < span.first:
      span.last = span.first
    for edit in edits:
      if edit.deletes(span):
        deleted = true
        break
      span = span.moved(edit)
    if not deleted and span.first.line < b.len:
      items[i].setSpan(span)
      if kept != i:
        items[kept] = move(items[i])
      inc kept
  items.setLen(kept)
  # A server may resend the same report on every change; it draws nothing new.
  let changed = b.diagnostics[source].items != items
  b.diagnostics[source] = DiagnosticReport(items: move(items), owner: owner)
  if changed:
    inc b.decorationVersion
    if source == dsrcLsp:
      b.highlightNeedsUpdate = true
      b.diagnosticsDirty = true
  true

proc clearDiagnostics*(
    b: TextBuffer,
    sources: set[DiagnosticSource] = {DiagnosticSource.low .. DiagnosticSource.high},
) =
  ## Drop `sources` diagnostics (all by default) and their awaited reports.
  for source in sources:
    if b.diagnostics[source].items.len > 0:
      inc b.decorationVersion
    if source == dsrcLsp and b.diagnostics[source].items.len > 0:
      b.highlightNeedsUpdate = true
      b.diagnosticsDirty = true
    b.diagnostics[source] = DiagnosticReport()
    b.awaitedReports[source] = AwaitedReport()

proc setContentReplacedHook*(b: TextBuffer, cb: BufferContentReplacedHook) =
  ## Install the hook run after a wholesale content replacement. Replaces any
  ## previous one.
  b.contentReplacedHook = cb

proc setRowsMovedHook*(
    b: TextBuffer, cb: BufferRowsMovedHook, save: BufferRowsSaveHook
) =
  ## Install the hook run whenever rows move, and `save` for what it moves.
  ## Replaces any previous ones and drops what the old `save` saved, so a
  ## rollback no longer puts back what the old hook moved.
  b.rowsMovedHook = cb
  b.rowsSaveHook = save
  b.forgetSavedRows()

proc setChangeMadeHook*(b: TextBuffer, cb: BufferChangeMadeHook) =
  ## Install the hook run as each change is made. Replaces any previous one.
  b.changeMadeHook = cb

proc setFileReadHook*(b: TextBuffer, cb: BufferFileReadHook) =
  ## Install the hook run whenever `lastLoadedContent` is taken from the file.
  ## Replaces any previous one.
  b.fileReadHook = cb

proc emitFileRead*(b: TextBuffer) =
  ## Announce that `lastLoadedContent` is what the file held just now.
  if b.fileReadHook == nil:
    return
  try:
    b.fileReadHook(b)
  except CatchableError as e:
    logError("buffer", "fileReadHook raised: " & e.msg)

proc emitContentReplaced*(b: TextBuffer) =
  ## Announce that `b` now holds different contents, invalidating every
  ## position taken before this point. Called at the end of every load.
  if b.contentReplacedHook == nil:
    return
  try:
    b.contentReplacedHook(b)
  except CatchableError as e:
    logError("buffer", "contentReplacedHook raised: " & e.msg)

# Memory usage monitoring
proc estimateMemoryUsage*(buffer: TextBuffer): int =
  result = sizeof(TextBuffer)

  case buffer.backendKind
  of GapBuffer:
    result += buffer.storage.gapBuffer.estimateMemoryUsage()
  of SqrtDecomp:
    result += buffer.storage.sqrtDecomp.estimateMemoryUsage()
  of Rope:
    result += buffer.storage.rope.estimateMemoryUsage()
  of PieceTable:
    result += buffer.storage.pieceTable.estimateMemoryUsage()

proc getPerformanceStats*(
    buffer: TextBuffer
): tuple[backend: string, memoryUsage: int, length: int] =
  let backendName =
    case buffer.backendKind
    of GapBuffer: "GapBuffer"
    of SqrtDecomp: "SqrtDecomp"
    of Rope: "Rope"
    of PieceTable: "PieceTable"

  (backend: backendName, memoryUsage: buffer.estimateMemoryUsage(), length: buffer.len)

const ChangeListMaxLen* = 100

type ChangeListState* = object
  list: seq[BufferPosition]
  pos, adds: int
  newChange: bool

proc changeListState*(b: TextBuffer): ChangeListState =
  ChangeListState(
    list: b.changeList,
    pos: b.changeListPos,
    adds: b.changeListAdds,
    newChange: b.changeListNewChange,
  )

proc restoreChangeListState*(b: TextBuffer, state: ChangeListState) =
  b.changeList = state.list
  b.changeListPos = state.pos
  b.changeListAdds = state.adds
  b.changeListNewChange = state.newChange

proc recordChangePosition*(b: TextBuffer, pos: BufferPosition) =
  ## Add a position to the changelist, keeping it within the max limit.
  b.changeList.add(pos)
  b.changeListAdds.inc
  if b.changeList.len > ChangeListMaxLen:
    b.changeList.delete(0)
  b.changeListPos = b.changeList.len
  b.changeListNewChange = false

const ChangeListNearColumns = 79
  ## As Vim with 'textwidth' 0: a change on the newest position's line within
  ## this many columns adds no position.

proc putChangePosition(b: TextBuffer, pos: BufferPosition) =
  ## As Vim's changed_common: a new position while the change has added none
  ## and `pos` is away from the newest, else the newest moves to `pos`.
  if b.changeList.len == 0 or (
    b.changeListNewChange and (
      b.changeList[^1].line != pos.line or
      abs(b.changeList[^1].column - pos.column) > ChangeListNearColumns
    )
  ):
    b.recordChangePosition(pos)
  else:
    b.changeList[^1] = pos
    b.changeListPos = b.changeList.len

proc noteChangePosition*(b: TextBuffer, pos: BufferPosition) =
  ## Put a change at `pos` on the changelist. One in a block after the first
  ## is part of the block's change.
  case b.changeListMode
  of clmKept:
    b.changeListNewChange = true
    return
  of clmBlockHeld:
    discard
  of clmBlock:
    b.changeListMode = clmBlockHeld
    b.changeListNewChange = true
  of clmEach:
    b.changeListNewChange = true
  b.putChangePosition(pos)

proc noteUndoRow(b: TextBuffer, row: int) =
  ## A row an undo or redo changed. Column 0, as Vim's u_undoredo gives.
  if b.changeListMode != clmKept:
    b.putChangePosition(BufferPosition(line: row, column: 0))

proc noteUndoRows*(b: TextBuffer, change: BufferChange, redone: bool) =
  ## Put the rows `change` edits on the changelist in the order Vim's
  ## u_undoredo meets them: the newest edit first on undo, the oldest on redo.
  let rows = change.notedRows
  if redone:
    for row in rows:
      b.noteUndoRow(row)
  else:
    for i in countdown(rows.high, 0):
      b.noteUndoRow(rows[i])

proc shiftedPositions*(
    b: TextBuffer, positions: seq[BufferPosition], shifts: openArray[LineShift]
): seq[BufferPosition] =
  ## Move `positions` across `shifts`. One inside a replaced span keeps its row
  ## in it while the new span has that row, so shifting back restores it;
  ## otherwise it goes to the span's last row, or above a span that went, as
  ## Vim's mark_adjust.
  result = newSeqOfCap[BufferPosition](positions.len)
  let lastLine = max(0, b.len - 1)
  for pos in positions:
    var
      line = pos.line
      column = pos.column
      offset = 0
      inside = false
    for shift in shifts:
      if pos.line < shift.start:
        break
      if pos.line < shift.start + shift.delete:
        let row = pos.line - shift.start
        if row < shift.insert:
          line = shift.start + offset + row
        else:
          line = max(0, shift.start + offset + shift.insert - 1)
          column = 0
        inside = true
        break
      offset += shift.insert - shift.delete
    if not inside:
      line = pos.line + offset
    line = clamp(line, 0, lastLine)
    result.add BufferPosition(line: line, column: min(column, b.getLineLen(line)))

proc invertedShifts*(shifts: openArray[LineShift]): seq[LineShift] =
  ## The shifts that take the text after `shifts` back to the text before.
  var offset = 0
  for shift in shifts:
    result.add LineShift(
      start: shift.start + offset, delete: shift.insert, insert: shift.delete
    )
    offset += shift.insert - shift.delete

template withChangeListMode(b: TextBuffer, mode: ChangeListMode, body: untyped) =
  let wasMode = b.changeListMode
  b.changeListMode = mode
  try:
    body
  finally:
    b.changeListMode = wasMode

template withChangeListBlock*(b: TextBuffer, body: untyped) =
  ## Run `body` as one change on the changelist, as a write's changes are: as
  ## Vim's changed_common sees the rows of one undoable change.
  b.withChangeListMode(clmBlock, body)

template withKeptChangeList*(b: TextBuffer, body: untyped) =
  ## Run `body` with its changes kept off the changelist, as Vim's `:keepjumps`.
  ## In a block that has noted its change, they are part of it.
  let
    blockHeld = b.changeListMode == clmBlockHeld
    newChange = b.changeListNewChange
  try:
    b.withChangeListMode(clmKept, body)
  finally:
    if blockHeld:
      b.changeListNewChange = newChange

proc shiftLineArraysUnmarked*(b: TextBuffer, change: BufferChange, undone = false) =
  ## Shift `lineMarkers` and `modifiedLines` across `change` (or back when
  ## `undone`), unmarked, for a change undo does not record.
  var edits: seq[SpanEdit]
  for edit in change.spanEdits:
    edits.add edit
  b.shiftLineArrays((if undone: edits.takenBackInOrder else: edits), lmkUnmodified)

proc ensureMarkersSize*(b: TextBuffer) =
  ## Ensure lineMarkers length matches buffer length; grown slots default to none.
  ## One setLen clones a frozen/shared node at most once (vs an add-loop that also
  ## reallocates per element).
  if b.lineMarkers.len != b.len:
    b.lineMarkers.setLen(b.len)

proc ensureModifiedLinesSize*(b: TextBuffer) =
  ## Ensure modifiedLines array matches buffer length
  let bufferLen = b.len
  if b.modifiedLines.len < bufferLen:
    for i in b.modifiedLines.len ..< bufferLen:
      b.modifiedLines.add(lmkUnmodified)
  elif b.modifiedLines.len > bufferLen:
    b.modifiedLines.setLen(bufferLen)

proc markChangedLines(b: TextBuffer, change: BufferChange) =
  ## Mark the lines `change`, already applied, left modified.
  b.ensureMarkersSize()
  b.ensureModifiedLinesSize()
  for line in modifiedLinesOf(change):
    # Only upgrade to lmkModified if not already marked as inserted
    if line in 0 ..< b.modifiedLines.len and b.modifiedLines[line] != lmkInserted:
      b.modifiedLines[line] = lmkModified

proc shiftLineArraysMarkedBack*(b: TextBuffer, change: BufferChange) =
  ## Shift `lineMarkers` and `modifiedLines` back across the ckReplaceLines
  ## `change`, marking what taking it back changes as an edit would.
  var
    back = BufferChange(kind: ckReplaceLines, replaceLinesRows: rrKeep)
    shift = 0
  for hunk in change.replaceLinesHunks:
    back.replaceLinesHunks.add LineHunk(
      start: hunk.start - shift, oldText: hunk.newText, newText: hunk.oldText
    )
    shift += hunk.newText.len - hunk.oldText.len
  var edits: seq[SpanEdit]
  for edit in back.spanEdits:
    edits.add edit
  b.shiftLineArrays(edits, lmkInserted)
  b.markChangedLines(back)

proc captureSnapshotIfNeeded*(b: TextBuffer) {.inline.} =
  ## Capture snapshots before mutation for undo/redo.
  ## For PieceTable: captures full snapshot for O(1) undo/redo.
  ## For all backends: captures modifiedLines once per undo entry.
  b.editTextIdBefore = b.textId
  if b.backendKind == PieceTable and b.pendingSnapshot.isNone:
    b.pendingSnapshot = some(b.storage.pieceTable.takeSnapshot())
    b.pendingSnapshotTextId = b.textId
    # COW-share markers: snapshots that don't touch lineMarkers reference one
    # frozen array (O(1)). A line-count-changing edit resizes lineMarkers right
    # after this and clones once; same-line edits never clone.
    b.pendingSnapshotMarkers = b.lineMarkers
    b.pendingSnapshotModifiedLines = b.modifiedLines
    b.pendingSnapshotBookmarks = b.bookmarks
  # Capture modifiedLines snapshot for non-PieceTable backends (once per undo entry).
  # PieceTable diffs pendingSnapshotModifiedLines into a ckSnapshot delta instead.
  # A transaction is one undo entry whose first recorded change carries the
  # pre-transaction arrays, so re-capturing would copy them per inner change.
  let alreadyRecorded =
    b.inTransaction and b.currentTransaction.isSome and
    b.currentTransaction.get.changes.len > 0
  if b.backendKind != PieceTable and not alreadyRecorded:
    if not b.hasPendingModifiedLinesSnapshot:
      b.pendingModifiedLinesSnapshot = b.modifiedLines
      b.hasPendingModifiedLinesSnapshot = true
    if not b.hasPendingLineMarkersSnapshot:
      b.pendingLineMarkersSnapshot = b.lineMarkers
      b.hasPendingLineMarkersSnapshot = true

proc takePendingSnapshotEdits*(b: TextBuffer): CowSeq[SpanEdit] =
  ## Move replaced text since the snapshot into its undo entry; nil when none.
  if b.pendingSnapshotEdits.len > 0:
    result = initCowSeq(move(b.pendingSnapshotEdits))

proc snapshotRowsOf*(rows: sink seq[RowSpan]): CowSeq[RowSpan] =
  ## Saved rows for a snapshot undo entry; nil when none.
  if rows.len > 0:
    result = initCowSeq(rows)

proc takePendingSnapshotNotedRows*(b: TextBuffer): CowSeq[int] =
  ## Move the rows to note since the snapshot into its undo entry; nil when
  ## none.
  if b.pendingSnapshotNotedRows.len > 0:
    result = initCowSeq(move(b.pendingSnapshotNotedRows))

proc discardPendingSnapshot*(b: TextBuffer) {.inline.} =
  ## Drop every pending snapshot artifact captured for a mutation that ended up
  ## not happening (e.g. backend raised after captureSnapshotIfNeeded). Symmetric
  ## inverse of captureSnapshotIfNeeded; keeps the next pushUndoChange from
  ## attaching stale data.
  b.pendingSnapshot = none(PieceTableSnapshot)
  b.pendingSnapshotTextId = UnknownTextId
  b.editTextIdBefore = UnknownTextId
  b.pendingSnapshotMarkers.clear()
  b.pendingSnapshotModifiedLines.setLen(0)
  b.pendingSnapshotBookmarks.setLen(0)
  # Released, not truncated: one large edit would otherwise leave its capacity
  # on the buffer for good.
  b.pendingSnapshotEdits = @[]
  b.pendingSnapshotNotedRows = @[]
  b.hasPendingModifiedLinesSnapshot = false
  b.pendingModifiedLinesSnapshot.setLen(0)
  b.hasPendingLineMarkersSnapshot = false
  b.pendingLineMarkersSnapshot.clear()

proc discardEditSnapshot*(b: TextBuffer) =
  ## Drop what `captureSnapshotIfNeeded` took for an edit that failed. In a
  ## transaction it is the transaction's base, which its commit or rollback
  ## consumes, so it stays.
  b.editTextIdBefore = UnknownTextId
  if not b.inTransaction:
    b.discardPendingSnapshot()

proc clearUndoRedoState*(b: TextBuffer) =
  ## Drop all undo/redo history, the in-flight transaction and any pending
  ## snapshot. A reload replaces the content wholesale, so every recorded change
  ## (and the positions it stores) is invalid against the new content; loadFile
  ## calls this on its single reload path regardless of the backend swap.
  b.undoStack.clear()
  b.redoStack.clear()
  b.reloadUndoLines = 0
  b.reloadUndoBytes = 0
  b.inTransaction = false
  b.currentTransaction = none(BufferTransaction)
  b.forgetSavedRows()
  b.discardPendingSnapshot()
  # The counter keeps going: an id names one change for the buffer's whole life.
  b.baseTextId = b.textId
  b.historyResets.inc

proc markLastEntryReloadChangeList*(b: TextBuffer, reload: ReloadChangeList) =
  ## Hand the newest undo entry how the reload moved the changelist.
  if b.undoStack.len > 0:
    b.undoStack[^1].reloadChangeList = new ReloadChangeList
    b.undoStack[^1].reloadChangeList[] = reload

proc moveChangeListAcrossReload*(
    b: TextBuffer, reload: ReloadChangeList, undone: bool
) =
  ## Move the changelist back across a reload, or forward again. A position
  ## the reload saw that nothing has moved since gets its exact place back;
  ## the rest shift through its spans.
  let
    (seen, exact) =
      if undone:
        (reload.after, reload.before)
      else:
        (reload.before, reload.after)
    added = b.changeListAdds - reload.adds
    still = clamp(b.changeList.len - added, 0, seen.len)
    first = seen.len - still
  var moved = b.shiftedPositions(
    b.changeList, if undone: reload.shifts.invertedShifts else: reload.shifts
  )
  for i in 0 ..< still:
    if b.changeList[i] == seen[first + i]:
      moved[i] = exact[first + i]
  b.changeList = moved

proc markLastEntryReload*(b: TextBuffer) =
  ## Mark the newest undo entry as a reload, for `reloadedSince`.
  if b.undoStack.len > 0:
    b.undoStack[^1].isReload = true

proc chargeReloadUndoBudget*(b: TextBuffer, lines, bytes: int) =
  ## Charge the newest undo entry against the reload budget so it can be
  ## refunded when the entry leaves history. No-op if there is no entry.
  if b.undoStack.len == 0:
    return
  b.reloadUndoLines += lines
  b.reloadUndoBytes += bytes
  b.undoStack[^1].reloadChargeLines = lines
  b.undoStack[^1].reloadChargeBytes = bytes

proc refundReloadUndoBudget*(b: TextBuffer, entry: BufferChange) =
  ## Refund `entry`'s reload-budget charge as it leaves history. Call on every
  ## path that drops an entry without replaying it.
  b.reloadUndoLines -= entry.reloadChargeLines
  b.reloadUndoBytes -= entry.reloadChargeBytes

proc settleRows*(t: var BufferTransaction) =
  ## Have the next edit save rows of its own.
  t.settled = t.rows.len

proc settleRows*(b: TextBuffer) =
  ## Have the next edit of the open transaction, if any, save rows of its own.
  if b.currentTransaction.isSome:
    b.currentTransaction.get.settleRows()

proc beginTyping*(b: TextBuffer) =
  ## Typing starts in the open transaction. Vim saves rows for it once, so from
  ## here a line break added or taken back within the rows last saved only
  ## grows or shrinks them.
  if b.currentTransaction.isSome and not b.currentTransaction.get.typing:
    b.currentTransaction.get.typing = true
    b.currentTransaction.get.settleRows()

proc setSavedRows*(b: TextBuffer, rows: sink seq[RowSpan]) =
  ## Have the open transaction save `rows`, in the order redo meets them, not
  ## those its changes so far tell.
  b.currentTransaction.get.rows = rows

func grow(saved: var RowSpan, rows: RowSpan): bool =
  ## Take `rows`, saved next, into `saved`; false when they reach out of it.
  result =
    rows.start >= saved.start and rows.start + rows.before <= saved.start + saved.after
  if result:
    saved.after += rows.after - rows.before

func covering(first, next: RowSpan): RowSpan =
  ## The one span that `first` and then `next` rewrite between them.
  let
    start = min(first.start, next.start)
    reach = max(first.start + first.after, next.start + next.before) - start
  RowSpan(
    start: start,
    before: reach + first.before - first.after,
    after: reach + next.after - next.before,
  )

proc saveJoined(t: var BufferTransaction, rows: RowSpan) =
  ## Save `rows`, which drop more than the typing saved last holds, as one span
  ## with those they overlap. Vim's undo fails there (E340).
  var joined = t.rows.pop.covering(rows)
  while t.rows.len > t.settled and joined.start <= t.rows[^1].start + t.rows[^1].after and
      t.rows[^1].start <= joined.start + joined.before:
    joined = t.rows.pop.covering(joined)
  t.rows.add joined

proc saveRows(t: var BufferTransaction, change: BufferChange) =
  ## Note the rows `change` saved, or grow those saved for the typing going on.
  for rows in change.savedRows:
    let growing = t.typing and t.rows.len > t.settled
    if growing and t.unsaved:
      # Wherever they are, as Vim's u_getbot counts the lines.
      let after = t.rows[^1].after + rows.after - rows.before
      if after >= 0:
        t.rows[^1].after = after
      else:
        t.saveJoined(rows)
    elif not (growing and t.rows[^1].grow(rows)):
      t.rows.add rows

template withoutSavingRows*(b: TextBuffer, body: untyped) =
  ## Run `body`, typing for which Vim calls no u_save: the lines it adds or
  ## drops count for the rows saved last.
  if b.currentTransaction.isSome:
    b.currentTransaction.get.unsaved = true
  try:
    body
  finally:
    if b.currentTransaction.isSome:
      b.currentTransaction.get.unsaved = false

proc savedRowsCount*(b: TextBuffer): int =
  ## How many rows the open transaction has saved so far; see joinSavedRows.
  if b.currentTransaction.isSome:
    result = b.currentTransaction.get.rows.len

proc joinSavedRows*(b: TextBuffer, first: int) =
  ## Have the rows the open transaction saved from the `first` on count as
  ## saved once, for edits that replace one span. Typing may still grow them.
  if b.currentTransaction.isNone:
    return
  template rows(): untyped =
    b.currentTransaction.get.rows

  while rows.len > first + 1 and rows[first].grow(rows[first + 1]):
    rows.delete(first + 1)

proc pushUndoChange*(b: TextBuffer, change: BufferChange, foldJoin = fjNone) =
  ## Add a change to the undo stack (or current transaction)
  ## Always increments changeSeq to mark buffer as modified. Rows the change
  ## adds below a fold's last line join it by `foldJoin`.

  # Clear redo; refund reload-budget charges those entries still held.
  for dropped in b.redoStack:
    b.refundReloadUndoBudget(dropped)
  b.redoStack.clear()

  # Snapshot changeSeq before and after this mutation so undo()/redo() can
  # restore it by direct assignment instead of inc/dec. Required for transactions
  # which collapse N inc'd changes into a single undo entry.
  let preSeq = b.changeSeq
  b.changeSeq.inc
  b.advanceContentVersion()
  let postSeq = b.changeSeq

  # Shift the semantic overlay to match the new content BEFORE the frame
  # reaches updateHighlight; without this the version bump above would trip
  # updateHighlight's mismatch guard and wipe the overlay every keystroke.
  let marksBefore = b.namedMarks
  let visualBefore = b.lastVisual
  # Dropped rows take bookmarks for good, so save them with the change.
  let needsBookmarkRestore = change.givesRowsUp
  var bookmarksBefore: seq[int]
  if needsBookmarkRestore:
    bookmarksBefore = b.bookmarks
  if b.editAnchor.isSome:
    b.editAnchor.get.edited = true
  b.followChange(change, recording = true, foldJoin = foldJoin, made = true)
  let join = change.joinSpan
  if join.isSome:
    for name in 'a' .. 'z':
      if marksBefore[name].isSome:
        let moved = join.get.acrossJoin(marksBefore[name].get, keepDropped = false)
        if moved.isSome:
          b.namedMarks[name] = moved
    if visualBefore.isSome:
      b.moveLastVisualEnds(
        join.get.acrossJoin(visualBefore.get.start, keepDropped = true),
        join.get.acrossJoin(visualBefore.get.cursor, keepDropped = true),
      )

  b.markChangedLines(change)

  if not b.inTransaction:
    b.noteChangePosition(getChangePosition(change))

  # Attach pre-mutation modifiedLines snapshot to the change
  var changeWithSnapshot = change
  changeWithSnapshot.time = unixNow()
  if needsBookmarkRestore:
    changeWithSnapshot.replaceLinesSavedBookmarks = bookmarksBefore
  changeWithSnapshot.startSeq = preSeq
  changeWithSnapshot.endSeq = postSeq
  changeWithSnapshot.textIdBefore = b.editTextIdBefore
  changeWithSnapshot.textIdAfter = b.textId
  b.editTextIdBefore = UnknownTextId
  if b.hasPendingModifiedLinesSnapshot:
    changeWithSnapshot.savedModifiedLines = b.pendingModifiedLinesSnapshot
    b.hasPendingModifiedLinesSnapshot = false
  if b.hasPendingLineMarkersSnapshot:
    changeWithSnapshot.savedLineMarkers = b.pendingLineMarkersSnapshot
    b.hasPendingLineMarkersSnapshot = false

  if b.inTransaction and b.currentTransaction.isSome:
    # Inner changes carry id 0; the wrapper committed later gets the id.
    # Appended in place: copying the transaction out and back would re-copy
    # every change already in it, which is quadratic once an edit records one
    # change per line.
    template t(): untyped =
      b.currentTransaction.get

    if changeWithSnapshot.textIdBefore != t.lastTextId:
      t.chained = false
    t.lastTextId = b.textId
    t.saveRows(change)
    t.changes.add(changeWithSnapshot)
  elif b.pendingSnapshot.isSome:
    # PieceTable: convert to O(1) snapshot undo entry
    b.undoStack.addLast(
      BufferChange(
        startSeq: preSeq,
        endSeq: postSeq,
        id: b.allocateChangeId(),
        textIdBefore: b.pendingSnapshotTextId,
        textIdAfter: b.textId,
        kind: ckSnapshot,
        snapshotData: b.pendingSnapshot.get,
        snapshotCursorPos: getChangePosition(change),
        snapshotLineMarkers: b.pendingSnapshotMarkers,
        modifiedLinesDelta:
          computeDelta(b.pendingSnapshotModifiedLines, b.modifiedLines),
        snapshotBookmarks: b.pendingSnapshotBookmarks,
        snapshotEdits: b.takePendingSnapshotEdits(),
        snapshotRows: snapshotRowsOf(change.savedRowSpans),
        snapshotNotedRows: b.takePendingSnapshotNotedRows(),
        marksAcross: marksBefore.savedMarks,
        snapshotRanges: initCowSeq(
          if b.pendingSnapshotTextId == changeWithSnapshot.textIdBefore:
            change.rowsOf
          else:
            everyRow(b.pendingSnapshot.get.lineCount, b.len)
        ),
        visualAcross: visualBefore.boxed,
        time: changeWithSnapshot.time,
      )
    )
    # Pending snapshot state is now consumed into the entry; reset it all.
    b.discardPendingSnapshot()
  else:
    # Add directly to undo stack
    changeWithSnapshot.id = b.allocateChangeId()
    changeWithSnapshot.marksAcross = marksBefore.savedMarks
    changeWithSnapshot.visualAcross = visualBefore.boxed
    b.undoStack.addLast(changeWithSnapshot)

  # Last, once the change is recorded: what the hook does cannot leave it
  # made but not recorded.
  if b.changeMadeHook != nil:
    b.changeMadeHook(b, changeWithSnapshot)
