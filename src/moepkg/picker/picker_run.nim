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
import pkg/shirabe/matcher as shirabe_matcher

import ../cpu_count
import glob_error

const
  SettleTime = initDuration(milliseconds = 20)
    ## How long, a look each time, the jobs still at work when a run was
    ## stopped are waited for, for their messages. One stuck on a dead mount
    ## is left.
  VisibleMatchSteps = 2000
    ## The limit of steps at each byte when a hit's line is searched for a
    ## match that is not blank: far under the search's own, as the main thread
    ## does it.
  Blanks = {' ', '\t', '\v', '\f'}

type
  PickerSearchCase* = enum
    pscSensitive
    pscInsensitive
    pscSmart ## Sensitive when the pattern holds an upper case letter

  PickerScope* = object
    ## Which of the files under a root a listing or a search goes through,
    ## the same for both.
    hidden*: bool ## Hidden ones too, `.git` among them, as `rg --hidden`
    ignored*: bool ## Those ignore files leave out too, as `rg --no-ignore`
    follow*: bool ## Through symlinks too, as `rg --follow`
    ignore*: seq[string] ## Excluded globs, in rg's `--glob` syntax

  PickerSearchSpec* = object ## What to search for, whichever tool runs it.
    root*: string ## Paths are relative to it
    scope*: PickerScope
    pattern*: string
    fixed*: bool
    caseMode*: PickerSearchCase
    crlf*: bool

  PickerMatchFinder* = object
    ## Finds the matches of a search in lines, as the search's own `Matcher`
    ## does, on the thread that made it.
    matcher: Matcher

  StopCheck* = proc(): bool {.gcsafe, raises: [].}

  PickerSearchTarget* = object
    ## What a search typed at the prompt looks for, compared whole to tell
    ## whether a run answers the prompt.
    pattern*: string

  PickerRunKind* = enum
    prkFiles ## The files under a directory
    prkSearch ## The lines of those files that match

  PickerRunEnd* = enum
    preNone ## Still running, or its last messages are still to come
    preDone
    preStopped ## Stopped by a close; a resume shows what it found
    preDropped ## Dropped before its end, a search typed over; answers nothing
    preFailed ## Did not start; see the messages

  PickerSearchLine* = object ## A matching line, as the picker takes it.
    line*: int ## 1-based
    column*: int ## Byte offset of the first match in the line, 0-based
    matchEnd*: int ## Byte offset of that match's end in the line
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
    refused: bool # The tool had no thread to start it on
    ended: PickerRunEnd # How it ended, once told; preNone until then
    failure: string # Why it never started
    diagnostics, warnings: seq[string] # The tool's, kept once it ended
    passedLinks: seq[string]
      # Followed links that loop or lead nowhere, kept once it ended: they
      # have nothing to list, so they are only logged
    binaryStops: seq[string] # Files whose search stopped at a NUL, as warnings

var runPool: Option[Pool]
  ## Kept for the life of the process, as shirabe asks; made on first use.

var sparePool: Option[Pool]
  ## Takes the runs `runPool` has no thread for, but for a search typed at the
  ## prompt: typing starts many, and over a dead mount they may leave every
  ## thread of `runPool` stuck. Kept too, and made only once needed.

var dropped: seq[SearchRun]
  ## Dropped searches with jobs still at work when last looked at, whichever
  ## picker left them: over a dead mount each keeps a thread of `runPool`.

proc made(pool: var Option[Pool]): Pool =
  if pool.isNone:
    pool = some(newPool(usableProcessors()))
  pool.get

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
  for glob in scope.ignore:
    result.globs.add "!" & glob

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

proc failRefused(run: PickerRun) =
  ## End `run` as failed when the tool had no thread to start it on: to the
  ## tool such a run is done, as one that found nothing.
  let refused =
    case run.kind
    of prkFiles: run.files.refused
    of prkSearch: run.search.refused
  if refused:
    run.finish(preFailed)
    run.refused = true
    # The first diagnostic says why.
    run.failure = run.diagnostics[0]
    run.diagnostics.delete(0)

proc refused*(run: PickerRun): bool =
  ## Whether `run` failed only as the tool had no thread for it: started again
  ## later it may get one, where one that failed for its pattern fails again.
  run.refused

proc startFiles*(root: string, scope: PickerScope): PickerRun {.raises: [].} =
  ## Start listing all the files of `scope` under `root`, as rg lists them.
  # No limit, as telescope's find_files.
  try:
    let options = walkOptions(scope)
    result = PickerRun(
      kind: prkFiles,
      files: runPool.made.startFiles(root, options, maxFiles = 0),
      live: true,
    )
    if result.files.refused:
      result.files = sparePool.made.startFiles(root, options, maxFiles = 0)
    result.failRefused()
  except CatchableError as error:
    result = failedRun(prkFiles, globErrorReason(error.msg))

proc toCaseMode(mode: PickerSearchCase): CaseMode =
  case mode
  of pscSensitive: cmSensitive
  of pscInsensitive: cmInsensitive
  of pscSmart: cmSmart

proc searchOptions(spec: PickerSearchSpec): SearchOptions =
  SearchOptions(
    pattern: spec.pattern,
    fixed: spec.fixed,
    caseMode: spec.caseMode.toCaseMode,
    crlf: spec.crlf,
  )

proc matchPart*(spec: PickerSearchSpec): PickerSearchSpec =
  ## `spec` without where it searches: what decides the text it matches.
  result = spec
  result.root = ""
  result.scope = PickerScope()

proc newMatchFinder*(spec: PickerSearchSpec): Option[PickerMatchFinder] {.raises: [].} =
  ## A finder of the matches of `spec`; none for a pattern in error.
  try:
    some(PickerMatchFinder(matcher: newMatcher(spec.searchOptions)))
  except PatternError:
    none(PickerMatchFinder)

proc spansIn*(
    finder: var PickerMatchFinder,
    text: string,
    first, last: int,
    over: StopCheck,
    hit = -1,
): seq[Slice[int]] {.raises: [].} =
  ## The bytes of `text[first ..< last]` in a match, in order and apart, found
  ## until `over`, looked at after each match. The matches are those of a scan
  ## from the start of `text`, as each begins past the one before. Empty ones
  ## are left out, as rg colors none, and so are those after one past the limit
  ## of steps. The search may list a hit there: its limit grows with the bytes
  ## it scanned before the line. So `hit`, the byte a listed one starts at, is
  ## scanned from again when the limit ends the scan before it.
  if first >= last:
    return
  var
    done = first
    start = 0
    scanned = 0 # The end of the last match, shown or not
  while true:
    try:
      # Older Nim infers Exception of reni's calls.
      {.cast(raises: [CatchableError]).}:
        for span in finder.matcher.matches(text, start):
          if span.a >= last:
            break
          # A `\K` in a lookbehind reports bytes before where the scan stands.
          let (a, b) = (max(span.a, done), min(span.b, last))
          if a < b:
            result.add a ..< b
            done = b
          scanned = max(scanned, span.b)
          if done >= last or over():
            break
      return
    except CatchableError:
      # Past the limit of steps; the matches before it stay.
      if hit <= start or hit < scanned or hit >= last or over():
        return
      start = hit

proc searchTarget*(prompt: string): PickerSearchTarget =
  ## What the prompt `prompt` of a live search looks for.
  PickerSearchTarget(pattern: prompt)

proc target*(run: PickerRun): PickerSearchTarget =
  ## What the search `run` looks for.
  assert run.kind == prkSearch
  PickerSearchTarget(pattern: run.spec.pattern)

proc startSearch*(spec: PickerSearchSpec, typed = false): PickerRun {.raises: [].} =
  ## Start searching for `spec`. A pattern the tool refuses, or no thread left
  ## to search on, makes a run over from the start, failed, with the reason in
  ## its messages. One `typed` at the prompt leaves the spare threads to the
  ## others. Being refused costs little more than parsing the globs of the scope,
  ## so it may be asked for again at each frame.
  result = PickerRun(kind: prkSearch, spec: spec)
  let opts = spec.searchOptions
  try:
    # `PatternError` is no `ValueError`.
    let options = walkOptions(spec.scope)
    result.search = runPool.made.startSearch(spec.root, options, opts)
    if result.search.refused and not typed:
      result.search = sparePool.made.startSearch(spec.root, options, opts)
    result.live = true
    result.failRefused()
  except CatchableError as error:
    result.failure = globErrorReason(error.msg)
    result.ended = preFailed

proc takePaths*(run: PickerRun, max: int): seq[string] =
  ## Up to `max` files listed so far, relative to the root. Never waits.
  assert run.kind == prkFiles
  if run.live:
    result = run.files.take(max)

proc leadingBlanks*(text: openArray[char]): int =
  ## The length of the blanks at the start of `text`, which a hit's key leaves
  ## out.
  while result < text.len and text[result] in Blanks:
    inc result

proc isBlank*(text: openArray[char]): bool =
  ## Whether `text` is empty or only blanks: lit, it would show nothing.
  text.leadingBlanks == text.len

proc visibleMatchIn*(
    finder: var PickerMatchFinder, text: string
): Slice[int] {.raises: [].} =
  ## The first match in `text` that is not blank; empty for none, or when the
  ## scan passes the limit of steps before it.
  result = 0 ..< 0
  try:
    # Older Nim infers Exception of reni's calls.
    {.cast(raises: [CatchableError]).}:
      for span in finder.matcher.matches(text, stepLimit = VisibleMatchSteps):
        if span.a < span.b and not text.toOpenArray(span.a, span.b - 1).isBlank:
          return span.a ..< span.b
  except CatchableError:
    discard # Past the limit of steps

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
        matchEnd: hit.matchEnd,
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

proc abandon*(run: PickerRun) =
  ## Drop `run`, a search typed over or cleared, and let go of the tool's run.
  ## What it queued is lost. One the tool had already ended, all of it taken,
  ## keeps that end; any other ends dropped, its jobs left to end on their own
  ## (`droppedAtWork`). Returns at once.
  if not run.live:
    return
  if run.toolState == rsDone:
    run.finish(preDone)
    return
  run.stop()
  if run.kind == prkSearch and not run.toolSettled:
    # Only its jobs matter from here on, not what it queued.
    discard run.search.take(int.high)
    dropped.add move(run.search)
  run.finish(preDropped)

proc droppedAtWork*(): bool =
  ## Whether a dropped search still has jobs at work. Never waits.
  for i in countdown(dropped.high, 0):
    if dropped[i].settle(0):
      dropped.del(i)
  dropped.len > 0
