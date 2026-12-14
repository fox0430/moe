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

## A listing for the picker: the files under a directory, or a search's
## hits, whichever tool runs it. The rest of the picker sees only `PickerRun`:
## shirabe's types stay in here, so another tool comes in as another way to
## make one. Free of chronos and of the editor, as `types` imports it.

import std/[monotimes, options, times]

import pkg/shirabe

import ../cpu_count

const SettleTime = initDuration(milliseconds = 20)
  ## How long, a look each time, the jobs still at work when a run was
  ## stopped are waited for, for their messages. One stuck on a dead mount
  ## is left.

type
  PickerSearchCase* = enum
    pscSensitive
    pscInsensitive

  PickerScope* = object
    ## Which of the files under a root a listing or a search goes through,
    ## the same for both.
    hidden*: bool ## Hidden ones too, `.git` among them, as `rg --hidden`
    ignored*: bool ## Those ignore files leave out too, as `rg --no-ignore`
    follow*: bool ## Through symlinks too, as `rg --follow`

  PickerSearchSpec* = object ## What to search for, whichever tool runs it.
    root*: string ## Paths are relative to it
    scope*: PickerScope
    pattern*: string
    fixed*: bool
    caseMode*: PickerSearchCase
    crlf*: bool

  PickerRunKind* = enum
    prkFiles ## The files under a directory
    prkSearch ## The lines of those files that match

  PickerRunEnd* = enum
    preNone ## Still running, or its last messages are still to come
    preDone
    preStopped
    preFailed ## Did not start; see the messages

  PickerSearchLine* = object ## A matching line, as the picker takes it.
    line*: int ## 1-based
    column*: int ## Byte offset of the first match in the line, 0-based
    text*: string
    textStart*: int ## Byte offset of `text` in the line
    truncated*: bool

  PickerSearchHits* = object
    ## Matching lines of a file, in line order. A file may come in a few of
    ## them in a row.
    path*: string ## Relative to the root
    lines*: seq[PickerSearchLine]

  PickerRun* = ref object
    ## A listing for the picker. Kept after a stop, so a resume still takes
    ## what it queued, and after its end, which tells how the list went.
    case kind*: PickerRunKind
    of prkFiles:
      files: FilesRun # Let go once it ended
    of prkSearch:
      spec*: PickerSearchSpec
      search: SearchRun # Let go once it ended
    live: bool # The tool's run is held
    endedAt: Option[MonoTime]
    ended: PickerRunEnd # How it ended, once told; preNone until then
    failure: string # Why it never started
    diagnostics, warnings: seq[string] # The tool's, kept once it ended
    passedLinks: seq[string]
      # Followed links that loop or lead nowhere, kept once it ended: they
      # have nothing to list, so they are only logged
    binaryStops: seq[string] # Files whose search stopped at a NUL, as warnings

var runPool: Option[Pool]
  ## Kept for the life of the process, as shirabe asks; made on first use.

proc pickerPool(): Pool =
  if runPool.isNone:
    runPool = some(newPool(usableProcessors()))
  runPool.get

proc failedRun*(kind: PickerRunKind, failure: string): PickerRun =
  ## A run of `kind` that never started, for `failure`.
  result = PickerRun(kind: kind, ended: preFailed, failure: failure)

proc walkOptions(scope: PickerScope): WalkOptions =
  ## shirabe's defaults, widened as `scope` says.
  result = defaultWalkOptions()
  result.followLinks = scope.follow
  if scope.hidden:
    result.hidden = true
  if scope.ignored:
    result.ignoreFiles = {}

proc startFiles*(root: string, scope: PickerScope): PickerRun =
  ## Start listing all the files of `scope` under `root`, as rg lists them.
  # No limit, as telescope's find_files.
  let files = pickerPool().startFiles(root, walkOptions(scope), maxFiles = 0)
  PickerRun(kind: prkFiles, files: files, live: true)

proc toCaseMode(mode: PickerSearchCase): CaseMode =
  case mode
  of pscSensitive: cmSensitive
  of pscInsensitive: cmInsensitive

proc startSearch*(spec: PickerSearchSpec): PickerRun {.raises: [].} =
  ## Start searching for `spec`. A pattern the tool refuses makes a run over
  ## from the start, failed, with the reason in its messages.
  result = PickerRun(kind: prkSearch, spec: spec)
  let opts = SearchOptions(
    pattern: spec.pattern,
    fixed: spec.fixed,
    caseMode: spec.caseMode.toCaseMode,
    crlf: spec.crlf,
  )
  try:
    # `PatternError` is no `ValueError`.
    result.search = pickerPool().startSearch(spec.root, walkOptions(spec.scope), opts)
    result.live = true
  except CatchableError as error:
    result.failure = error.msg
    result.ended = preFailed

proc takePaths*(run: PickerRun, max: int): seq[string] =
  ## Up to `max` files listed so far, relative to the root. Never waits.
  assert run.kind == prkFiles
  if run.live:
    result = run.files.take(max)

proc takeHits*(run: PickerRun, max: int): seq[PickerSearchHits] =
  ## Up to `max` matching lines queued so far, in groups by file. Never waits.
  assert run.kind == prkSearch
  if not run.live:
    return
  var groups = run.search.take(max)
  for group in groups.mitems:
    if group.binaryStop:
      # Worded as rg's warning, which shirabe leaves to its caller.
      run.binaryStops.add group.path &
        ": stopped searching binary file after match (found \"\\0\" byte around " &
        "offset " & $group.nulOffset & ")"
    var hits = PickerSearchHits(path: move group.path)
    hits.lines = newSeqOfCap[PickerSearchLine](group.lines.len)
    for hit in group.lines.mitems:
      # Read before `text` is moved: it counts the text's length.
      let truncated = hit.truncated
      hits.lines.add PickerSearchLine(
        line: hit.line,
        column: hit.column,
        text: move hit.text,
        textStart: hit.textStart,
        truncated: truncated,
      )
    result.add move(hits)

proc toolState(run: PickerRun): RunState =
  case run.kind
  of prkFiles: run.files.state
  of prkSearch: run.search.state

proc toolSettled(run: PickerRun): bool =
  case run.kind
  of prkFiles:
    run.files.settle(0)
  of prkSearch:
    run.search.settle(0)

proc keepDiagnostics(run: PickerRun, diagnostics: seq[Diagnostic]) =
  ## Keep the tool's failures to tell and the links it passed over to log.
  for diagnostic in diagnostics:
    case diagnostic.kind
    of dkFailure:
      run.diagnostics.add diagnostic.message
    of dkBrokenLink, dkLoop:
      run.passedLinks.add diagnostic.message

proc finish(run: PickerRun, ended: PickerRunEnd) =
  ## Keep how `run` ended and its messages, and let go of the tool's run.
  case run.kind
  of prkFiles:
    run.keepDiagnostics(run.files.diagnostics)
    run.warnings = run.files.warnings
    run.files = FilesRun()
  of prkSearch:
    run.keepDiagnostics(run.search.diagnostics)
    run.warnings = run.search.warnings & move(run.binaryStops)
    run.search = SearchRun()
  run.ended = ended
  run.live = false

proc state*(run: PickerRun): PickerRunEnd =
  ## How `run` ended, once all it found is taken; `preNone` until then. A
  ## stopped run waits a little for the messages of its other jobs.
  if run.ended != preNone or not run.live:
    return run.ended
  let state = run.toolState
  case state
  of rsRunning:
    discard
  of rsDone:
    run.finish(preDone)
  of rsCut, rsStopped:
    let now = getMonoTime()
    if run.endedAt.isNone:
      run.endedAt = some(now)
    if run.toolSettled or now - run.endedAt.get >= SettleTime:
      # With no limit, only a stop cuts the run.
      run.finish(preStopped)
  run.ended

proc ended*(run: PickerRun): PickerRunEnd =
  ## How `run` ended as last told, without asking the tool again.
  run.ended

proc messages*(run: PickerRun): tuple[diagnostics, warnings: seq[string]] =
  ## What the tool said, kept once `run` ended. Why it never started comes
  ## first.
  result.diagnostics =
    if run.failure.len > 0:
      @[run.failure] & run.diagnostics
    else:
      run.diagnostics
  result.warnings = run.warnings

proc passedLinks*(run: PickerRun): seq[string] =
  ## The followed links that loop or lead nowhere, kept once `run` ended. Not
  ## among `messages`: they are only logged.
  run.passedLinks

proc hasDiagnostics*(run: PickerRun): bool =
  ## Whether the tool said anything but warnings, or `run` never started.
  run.failure.len > 0 or run.diagnostics.len > 0

proc firstMessage*(run: PickerRun): string =
  ## The first of `messages`, the diagnostics before the warnings; empty when
  ## the tool said nothing. Copies no list.
  if run.failure.len > 0:
    run.failure
  elif run.diagnostics.len > 0:
    run.diagnostics[0]
  elif run.warnings.len > 0:
    run.warnings[0]
  else:
    ""

proc failure*(run: PickerRun): string =
  ## Why `run` never started; empty when it did.
  run.failure

proc stop*(run: PickerRun) =
  ## Stop `run`, keeping what it queued for a resume to take. Returns at once.
  if not run.live:
    return
  case run.kind
  of prkFiles:
    run.files.stop()
  of prkSearch:
    run.search.stop()
