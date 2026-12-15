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

## Buffer search: regex-based forward/backward search, per-line match ranges,
## literal (* and #) / current-word match enumeration. Compiled patterns are
## memoised in a single private slot to avoid recompiling on every keystroke.

import std/[algorithm, monotimes, options, sequtils, strutils, times, unicode]

import pkg/regex

import ../[primitives, unicode_utils, char_case, char_class, regex_syntax]
import core, valid_utf8

export SearchMatch

type
  LiteralChar = object
    ## A pattern's character, as Vim's regexp compiler splits a pattern.
    base: Rune # Folded when compared ignoring case
    floating: bool # No base: composing characters, which any character may hold
    composing: seq[Rune]

  LiteralPattern = object
    ## Text a search looks for as it is, ready to match against each line.
    text: string
    chars: seq[LiteralChar]
    ignorecase: bool
    boundsStart, boundsEnd: bool # Vim's `\<` and `\>`
    exact: bool # A match is `text` byte for byte
    notFirst: set[char] # ASCII characters no match starts with

proc literalChars(runes: openArray[Rune], ignorecase: bool): seq[LiteralChar] =
  ## `runes` as characters. As in Vim's match_composing(), only a character
  ## without composing characters folds, and one that starts with a composing
  ## character has no base.
  var i = 0
  while i < runes.len:
    let next = runes.nextCharColumn(i)
    var c = LiteralChar(base: runes[i], floating: runes[i].isComposing)
    c.composing = @(runes.toOpenArray(i + (if c.floating: 0 else: 1), next - 1))
    if ignorecase and c.composing.len == 0:
      c.base = c.base.utfFold
    result.add(c)
    i = next

proc takes(want: LiteralChar, r: Rune, ignorecase: bool): bool =
  ## Whether `want` can match a character of the line whose first rune is `r`,
  ## its composing characters aside.
  want.floating or
    (if ignorecase and want.composing.len == 0: r.utfFold else: r) == want.base

proc literalPattern(
    text: string, ignorecase, boundsStart, boundsEnd: bool
): LiteralPattern =
  ## `text`, not empty, ready to match.
  let runes = text.toCharRunes
  result = LiteralPattern(
    text: text,
    chars: runes.literalChars(ignorecase),
    ignorecase: ignorecase,
    boundsStart: boundsStart,
    boundsEnd: boundsEnd,
    exact: not ignorecase and runes.allIt(not it.isComposing),
  )
  for c in '\0' .. '\x7f':
    if not result.chars[0].takes(Rune(c.ord), ignorecase):
      result.notFirst.incl(c)

type
  SearchProgramKind = enum
    spNothing ## An empty pattern, which matches nothing
    spLiteral ## Walked as a literal
    spRegex
    spInvalid

  SearchProgram = ref object ## A pattern compiled as a search matches it.
    pattern: string
    ignorecase: bool
    match: SearchMatch
    case kind: SearchProgramKind
    of spNothing:
      discard
    of spLiteral:
      literal: LiteralPattern
    of spRegex:
      re: Regex2
      required: string ## Text every match has in it, empty when not known
    of spInvalid:
      error: string

let nothing = SearchProgram(kind: spNothing)

var programCache: SearchProgram

proc compileRegex(pattern: string, ignorecase: bool): Option[Regex2] =
  let flags =
    if ignorecase:
      {regexCaseless}
    else:
      default(set[RegexFlag])
  try:
    some(pattern.toRegex(flags))
  except RegexError:
    none(Regex2)

proc withoutBounds(pattern: string, at: openArray[int]): string =
  ## `pattern` with the two bytes of each bound at `at` cut out.
  var kept = 0
  for i in at:
    result.add pattern[kept ..< i]
    kept = i + 2
  result.add pattern[kept .. ^1]

proc regexProgram(pattern: string, ignorecase: bool): SearchProgram =
  ## `pattern` as / reads it. Plain text, as the regex parses it, with Vim's
  ## `\<` first and `\>` last, is walked as a literal, as Vim's regexp matches
  ## plain text. A bound anywhere else is an error until the regex reads one;
  ## it would take it as `<` or `>`. So is one in a pattern that turns on
  ## verbose mode, where whitespace and comments would hide where it stands.
  let
    bounds = pattern.vimBounds
    bare = pattern.withoutBounds(bounds.at)
    first = bounds.afterFlags
    boundsStart =
      bounds.at.len > 0 and bounds.at[0] == first and pattern[first + 1] == '<'
    boundsEnd =
      bounds.at.len > 0 and bounds.at[^1] == pattern.len - 2 and pattern[^1] == '>'
  if bounds.at.len > 0 and bare.turnsOnVerbose:
    return SearchProgram(
      kind: spInvalid,
      error: "Invalid regex: \\< and \\> do not work with (?x): " & pattern,
    )
  if bounds.at.len == ord(boundsStart) + ord(boundsEnd):
    let plain = bare.plainText
    if plain.isSome:
      let p = plain.get
      return SearchProgram(
        kind: spLiteral,
        literal:
          literalPattern(p.text, p.caseless.get(ignorecase), boundsStart, boundsEnd),
      )
  if bounds.at.len == 0:
    let re = pattern.compileRegex(ignorecase)
    if re.isSome:
      return SearchProgram(
        kind: spRegex,
        re: re.get,
        required: if ignorecase: "" else: pattern.requiredText,
      )
  let error =
    if bounds.at.len > 0 and bare.compileRegex(ignorecase).isSome:
      "Invalid regex: \\< and \\> only go around plain text: "
    else:
      "Invalid regex: "
  SearchProgram(kind: spInvalid, error: error & pattern)

proc searchProgram(
    pattern: string, ignorecase: bool, match: SearchMatch
): SearchProgram =
  ## `pattern` compiled to match as `match` says. * and # (smWord) put Vim's
  ## `\<` before a word character at its start and `\>` after one at its end,
  ## as Vim's * puts them only there (`->` gets neither); g* and g#
  ## (smLiteral) put neither. The last one is kept, a failure too: callers
  ## match line by line, and a pattern still being typed often does not
  ## compile. An empty one leaves it.
  if pattern.len == 0:
    return nothing
  let c = programCache
  if c != nil and c.pattern == pattern and c.ignorecase == ignorecase and
      c.match == match:
    return c
  case match
  of smRegex:
    result = pattern.regexProgram(ignorecase)
  of smWord:
    let runes = pattern.toCharRunes
    result = SearchProgram(
      kind: spLiteral,
      literal: literalPattern(
        pattern,
        ignorecase,
        boundsStart = mbClass(runes[0]) >= 2,
        boundsEnd = mbClass(runes[runes.baseColumn(runes.high)]) >= 2,
      ),
    )
  of smLiteral:
    result = SearchProgram(
      kind: spLiteral, literal: literalPattern(pattern, ignorecase, false, false)
    )
  result.pattern = pattern
  result.ignorecase = ignorecase
  result.match = match
  programCache = result

proc isSearchable(p: SearchProgram): bool =
  ## Whether `p` is one a search can look for.
  p.kind in {spLiteral, spRegex}

proc mayMatch(p: SearchProgram, line: string): bool =
  ## False when `line` surely has no match of `p`. A regex costs far more to
  ## start on a line than its required text does to look for.
  p.kind != spRegex or p.required.len == 0 or p.required in line

proc invalidRegex*(pattern: string, ignorecase: bool, match: SearchMatch): string =
  ## Why `match` cannot read `pattern` as a regex, empty when it can.
  let p = searchProgram(pattern, ignorecase, match)
  if p.kind == spInvalid: p.error else: ""

type LiteralMatch = object
  endByte: int # The byte after the match, -1 when there is none
  length: int # How many characters of the line it takes
  last: Rune # The match's last character
  lastBase: Rune # The character that one is part of

proc holdsComposing(line: string, bytePos: int, want: openArray[Rune]): bool =
  ## Whether the character at `bytePos` holds each of the composing characters
  ## `want`, in any order, as in Vim's match_composing().
  for c in want:
    var
      pos = bytePos
      prev = Rune(0)
      found = false
    while pos < line.len and not found:
      let (r, size) = line.charAtByte(pos)
      if pos > bytePos:
        if not continuesChar(prev, r):
          break
        found = r == c
      prev = r
      pos += size
    if not found:
      return false
  true

proc literalMatchAt(line: string, bytePos: int, p: LiteralPattern): LiteralMatch =
  ## The match of `p` that starts at `bytePos`, if any. A pattern's character
  ## with composing characters takes all the line's character holds. One
  ## without takes only the base, which a composing character can't then follow.
  result = LiteralMatch(endByte: -1)
  var
    pos = bytePos
    length = 0
    last, lastBase: Rune
  for want in p.chars:
    if pos >= line.len:
      return
    let (r, size) = line.charAtByte(pos)
    let held = want.floating or want.composing.len > 0
    if not want.takes(r, p.ignorecase) or
        (held and not line.holdsComposing(pos, want.composing)):
      return
    lastBase = r
    last = r
    pos += size
    length.inc
    while held and pos < line.len:
      let (next, nextSize) = line.charAtByte(pos)
      if not continuesChar(last, next):
        break
      last = next
      pos += nextSize
      length.inc
  result = LiteralMatch(endByte: pos, length: length, last: last, lastBase: lastBase)

type LiteralRange = object
  startCol, endCol: int # Half-open, in characters
  startByte, endByte: int # Half-open
  groups: seq[Slice[int]] # A regex match's groups, bytes in the line; empty when unset
  checkpoint: bool # No match, only how far the walk has gone

const CheckpointBytes = 4096
  ## How far a literal walk goes without a match before it yields a checkpoint

iterator literalMatchRanges(
    line: string, p: LiteralPattern, place: var MatchWalkPlace
): LiteralRange =
  ## Matches of `p` on `line`, left to right. Each one is looked for after the
  ## one before ends, as Vim's search does with 'cpoptions' c. A character and
  ## its composing characters are one, as in Vim: no match starts or ends
  ## between them. Vim's `\<` takes a match that starts with a word character
  ## (mb_get_class 2 or more) of another class than the character before it,
  ## and `\>` one that ends with a word character of another class than the
  ## character after it.
  ## Walks the line without materialising a folded copy or its rune seq:
  ## callers that only need the first or last match stop early. The walk goes
  ## on from `place`, which it keeps where it goes on from, also at a
  ## checkpoint every `CheckpointBytes` without a match.
  if p.chars.len > 0 and not (p.exact and line.find(p.text, place.pos) < 0):
    var mark = place.pos
    while place.pos < line.len:
      if place.pos - mark >= CheckpointBytes:
        mark = place.pos
        yield LiteralRange(checkpoint: true)
      if line[place.pos] in p.notFirst:
        place.prev = Rune(line[place.pos].ord)
        place.prevBase = place.prev
        inc place.pos
        inc place.col
        continue
      let (r, size) = line.charAtByte(place.pos)
      if size == 0:
        break
      let
        bytePos = place.pos
        charIdx = place.col
        composed = charIdx > 0 and continuesChar(place.prev, r)
      var
        found = false
        m: LiteralMatch
      if not composed and charIdx >= place.free and p.chars[0].takes(r, p.ignorecase):
        m = line.literalMatchAt(bytePos, p)
        found = m.endByte >= 0
        if found and p.boundsStart:
          let class = mbClass(r)
          found = class >= 2 and (charIdx == 0 or mbClass(place.prevBase) != class)
        if found and m.endByte < line.len:
          let next = line.charAtByte(m.endByte)[0]
          found = not continuesChar(m.last, next)
          if found and p.boundsEnd:
            let class = mbClass(m.lastBase)
            found = class >= 2 and mbClass(next) != class
        elif found and p.boundsEnd:
          found = mbClass(m.lastBase) >= 2
        if found:
          place.free = charIdx + m.length
      if not composed:
        place.prevBase = r
      place.prev = r
      place.pos += size
      inc place.col
      if found:
        mark = place.pos
        yield LiteralRange(
          startCol: charIdx,
          endCol: charIdx + m.length,
          startByte: bytePos,
          endByte: m.endByte,
        )

type LineWalk = object ## A place reached walking `line` and its `toValidUtf8` together.
  valid, pos, col: int # Bytes in the valid text and in `line`, and the column

proc walkTo(w: var LineWalk, line: string, valid: int) =
  ## `w` moved forward to the character starting at byte `valid` of the valid
  ## text.
  while w.valid < valid and w.pos < line.len:
    let step = line.validUtf8Step(w.pos)
    w.valid += step.validBytes
    w.pos += step.lineBytes
    w.col.inc

type MatchWalk = enum
  ## How a walk over a line's matches goes on from each, as Vim's
  mwSearch ## searchit does with 'cpoptions' c
  mwHighlight ## hlsearch does (next_search_hl)
  mwSubstitute ## do_sub does

proc goesOn(place: MatchWalkPlace, textLen: int, walk: MatchWalk): bool =
  ## Whether a regex walk over a valid text `textLen` bytes long looks on.
  place.next <= textLen and
    (place.next == 0 or place.next < textLen or walk == mwHighlight)

proc walkPast(
    place: var MatchWalkPlace,
    lastEnd: var int,
    line, searchable: string,
    walk: MatchWalk,
    bounds: Slice[int],
): Option[LiteralRange] =
  ## The regex match at `bounds` of `searchable`, none for one the walk skips,
  ## with `place` moved past it.
  let
    a = bounds.a
    b = bounds.b + 1
  if a < place.next:
    return
  place.next =
    if a == b and b >= searchable.len:
      searchable.len + 1
    elif a == b:
      b + max(searchable.runeSizeAt(b), 1)
    else:
      b
  if walk == mwSubstitute and a == b and a == lastEnd:
    return
  var at = LineWalk(valid: place.valid, pos: place.pos, col: place.col)
  at.walkTo(line, a)
  var to = at
  to.walkTo(line, b)
  place.valid = to.valid
  place.pos = to.pos
  place.col = to.col
  lastEnd = b
  some LiteralRange(
    startCol: at.col, endCol: to.col, startByte: at.pos, endByte: to.pos
  )

proc walkGroup(w: var LineWalk, line: string, s: Slice[int]): Slice[int] =
  ## The byte range on `line` of `s` of the valid text, `w` moved to its start.
  w.walkTo(line, s.a)
  var last = w
  last.walkTo(line, s.b + 1)
  w.pos .. last.pos - 1

proc groupRanges(
    m: RegexMatch2, line: string, r: LiteralRange, behind: var LineWalk
): seq[Slice[int]] =
  ## The byte ranges on `line` of the groups of `m`, found as `r`. `behind` is
  ## kept where the first group before a match started.
  result = newSeq[Slice[int]](m.groupsCount)
  let at = LineWalk(valid: m.boundaries.a, pos: r.startByte, col: r.startCol)
  var before: seq[(int, int)]
  for g in 0 ..< m.groupsCount:
    let s = m.group(g)
    if s.a < 0 or s.a > s.b:
      result[g] = 1 .. 0
    elif s.a >= at.valid:
      var w = at
      result[g] = w.walkGroup(line, s)
    else:
      before.add((s.a, g))
  if before.len == 0:
    return
  # A group inside a lookbehind may start before the match.
  before.sort()
  var w =
    if behind.valid <= before[0][0]:
      behind
    else:
      LineWalk()
  w.walkTo(line, before[0][0])
  behind = w
  for (_, g) in before:
    result[g] = w.walkGroup(line, m.group(g))

iterator matchRanges(
    line, searchable: string,
    p: SearchProgram,
    walk: MatchWalk,
    place: var MatchWalkPlace,
    withGroups = false,
): LiteralRange =
  ## The matches of `p` on `line`, left to right, with a regex match's groups
  ## when `withGroups`. Each one is looked for where the one before ends, a
  ## character on after an empty one, and the end of the line only from its
  ## start, so an empty line has its empty match. After a match mwHighlight
  ## looks at the end of the line too, and mwSubstitute skips an empty match
  ## where the one before ended. A pattern that is not searchable has no
  ## matches. The walk goes on from `place`, which it
  ## keeps where it goes on from, also at the checkpoints a literal walk
  ## yields. A regex looks through `searchable`, the `toValidUtf8` of `line`.
  case p.kind
  of spLiteral:
    for r in literalMatchRanges(line, p.literal, place):
      yield r
  of spRegex:
    var lastEnd = -1
    if withGroups:
      var behind: LineWalk
      for m in findAll(searchable, p.re, place.next):
        if not place.goesOn(searchable.len, walk):
          break
        let r = place.walkPast(lastEnd, line, searchable, walk, m.boundaries)
        if r.isSome:
          var withThem = r.get
          withThem.groups = m.groupRanges(line, withThem, behind)
          yield withThem
    else:
      for bounds in findAllBounds(searchable, p.re, place.next):
        if not place.goesOn(searchable.len, walk):
          break
        let r = place.walkPast(lastEnd, line, searchable, walk, bounds)
        if r.isSome:
          yield r.get
  of spNothing, spInvalid:
    discard

iterator matchRanges(
    line: string, p: SearchProgram, walk: MatchWalk, withGroups = false
): LiteralRange =
  ## The matches of `p` on the whole of `line`, as the walk above finds.
  if p.mayMatch(line):
    var place = MatchWalkPlace()
    let searchable = if p.kind == spRegex: line.toValidUtf8 else: ""
    for r in line.matchRanges(searchable, p, walk, place, withGroups):
      if not r.checkpoint:
        yield r

proc cursorColumn(r: LiteralRange, line: string): int =
  ## The column the cursor goes to on match `r` of `line`. As in Vim's
  ## searchit, one at the end of the line counts as on its last character.
  if r.startByte == line.len and line.len > 0:
    r.startCol - 1
  else:
    r.startCol

proc findSearchMatchRanges*(
    line: string, searchText: string, ignorecase = false, match = smRegex
): seq[ColumnRange] =
  ## The matches of `searchText` in `line` hlsearch highlights, matching as
  ## `match` says. Each is half-open [startCol, endCol), empty for an empty
  ## match. Takes the line its caller already holds: a second copy of a line
  ## of megabytes per frame costs as much memory as the line.
  for r in line.matchRanges(searchProgram(searchText, ignorecase, match), mwHighlight):
    result.add(ColumnRange(startCol: r.startCol, endCol: r.endCol))

proc regexText(line: SharedLine, p: SearchProgram): lent string =
  ## What `matchRanges` reads as the `searchable` of `line`: only a regex
  ## reads it, so the others are spared working it out.
  # Not an if expression: lent through one is nil once optimized.
  if p.kind == spRegex:
    return line.searchable
  return line.text

iterator matchRanges(
    line: SharedLine, p: SearchProgram, walk: MatchWalk
): LiteralRange =
  ## The matches of `p` on the whole text of `line`, a regex walking the
  ## valid UTF-8 `line` keeps rather than a copy of its own.
  # Cursors: an inline iterator binds a call passed to it to a copy.
  let text {.cursor.} = line.text
  if p.mayMatch(text):
    let searchable {.cursor.} = line.regexText(p)
    var place = MatchWalkPlace()
    for r in matchRanges(text, searchable, p, walk, place):
      if not r.checkpoint:
        yield r

proc findSearchMatchRanges*(
    line: SharedLine, searchText: string, ignorecase = false, match = smRegex
): seq[ColumnRange] =
  ## `findSearchMatchRanges` on the text of `line`.
  for r in line.matchRanges(searchProgram(searchText, ignorecase, match), mwHighlight):
    result.add(ColumnRange(startCol: r.startCol, endCol: r.endCol))

proc findSearchMatchRanges*(
    b: TextBuffer,
    lineIndex: int,
    searchText: string,
    ignorecase = false,
    match = smRegex,
): seq[ColumnRange] =
  ## `findSearchMatchRanges` on line `lineIndex` of `b`.
  if lineIndex < 0 or lineIndex >= b.len:
    return @[]
  b.sharedLine(lineIndex).findSearchMatchRanges(searchText, ignorecase, match)

type MatchCount* = object ## Where a position stands among a search's matches.
  current*: int ## The matches that start at or before it, as Vim's searchcount()
  total*: int
  complete*: bool ## False while the count has not gone through the buffer

proc holds(kept: SearchCountCache, b: TextBuffer, key: SearchCountKey): bool =
  kept.before.len > 0 and kept.contentVersion == b.contentVersion and kept.key == key

proc hold(held: var HeldLine, b: TextBuffer, index: int) =
  ## Line `index` of `b`, shared with the frames that draw it.
  if held.index != index or held.shared == nil:
    held = HeldLine(index: index, shared: b.passingSharedLine(index))

proc release(held: var HeldLine) =
  ## Let the line go, keeping which one it is: `hold` takes it again.
  held.shared = nil

proc countMatches*(
    b: TextBuffer,
    pos: BufferPosition,
    key: SearchCountKey,
    budget: Duration,
    keep = SearchCountKey(),
): MatchCount =
  ## Count the matches n goes through of the search `key` says, as Vim's
  ## searchcount(), for up to `budget`, though always at least one match, line
  ## or checkpoint. The count is kept in `b`, along with one other, and goes on
  ## from where it stopped, within a line too, on the next call, as the status
  ## line asks once per frame. So does the walk over the line at `pos`, which
  ## goes only as far as its column. A new count does not take the place of the
  ## one for `keep`.
  let
    p = searchProgram(key.pattern, key.ignorecase, key.match)
    asRegex = p.kind == spRegex
  if not p.isSearchable:
    return MatchCount(complete: true)

  var slot = -1
  # By index: `pairs` would copy each count, held lines of megabytes and all.
  for i in 0 ..< b.searchCounts.len:
    if b.searchCounts[i].holds(b, key):
      slot = i
  if slot < 0:
    slot = 1 - b.recentSearchCount
    if keep.pattern.len > 0 and b.searchCounts[slot].holds(b, keep):
      slot = b.recentSearchCount
    b.searchCounts[slot] = SearchCountCache(
      contentVersion: b.contentVersion,
      key: key,
      before: @[0],
      line: HeldLine(index: -1),
      at: HeldLine(index: -1),
    )
  b.recentSearchCount = slot
  # Only the count going on holds its lines: the other one, left part way
  # through as a search is typed, takes its line again if it goes on.
  b.searchCounts[1 - slot].line.release
  b.searchCounts[1 - slot].at.release

  template c(): untyped =
    b.searchCounts[slot]

  let deadline = getMonoTime() + budget
  var spent = 0
  template outOfTime(work: int): bool =
    spent += work
    if spent >= 64:
      spent = 0
      getMonoTime() >= deadline
    else:
      false

  template workSince(walked: var int, place: MatchWalkPlace): int =
    let work =
      if asRegex:
        64
      else:
        1 + (place.pos - walked) div 64
    walked = place.pos
    work

  block counting:
    while c.before.high < b.len:
      c.line.hold(b, c.before.high)
      # Cursors: an inline iterator binds a call passed to it to a copy.
      let text {.cursor.} = c.line.shared.text
      var walked = c.place.pos
      # A walk that goes on within the line has found the line may match.
      if c.place.next > 0 or p.mayMatch(text):
        let searchable {.cursor.} = c.line.shared.regexText(p)
        for r in matchRanges(text, searchable, p, mwSearch, c.place):
          if not r.checkpoint:
            c.lineCount.inc
          if outOfTime(walked.workSince(c.place)):
            break counting
      let rest = text.len - walked
      c.before.add c.before[^1] + c.lineCount
      c.line = HeldLine(index: -1)
      c.place = MatchWalkPlace()
      c.lineCount = 0
      if c.before.high < b.len and outOfTime(1 + rest div 64):
        break counting
  if c.before.high < b.len:
    return MatchCount(total: c.before[^1])

  let total = c.before[^1]
  if pos.line notin 0 ..< b.len:
    return MatchCount(total: total, complete: true)
  if c.at.index != pos.line:
    c.at = HeldLine(index: pos.line)
    c.atPlace = MatchWalkPlace()
    c.atStarts.setLen 0
    # The count has found whether the line has a match to walk to.
    c.atDone = c.before[pos.line + 1] == c.before[pos.line]
  if not c.atDone and (c.atStarts.len == 0 or c.atStarts[^1] <= pos.column):
    c.at.hold(b, pos.line)
    let
      text {.cursor.} = c.at.shared.text
      searchable {.cursor.} = c.at.shared.regexText(p)
    block walking:
      var walked = c.atPlace.pos
      for r in matchRanges(text, searchable, p, mwSearch, c.atPlace):
        if not r.checkpoint:
          c.atStarts.add r.startCol
          if r.startCol > pos.column:
            break walking
        if outOfTime(walked.workSince(c.atPlace)):
          return MatchCount(total: total)
      c.atDone = true
      # Done with it. A walk waiting for the cursor keeps holding the line,
      # which is on screen, so frames between keep its valid copy too.
      c.at.release
  MatchCount(
    current: c.before[pos.line] + c.atStarts.upperBound(pos.column),
    total: total,
    complete: true,
  )

proc countMatches*(
    b: TextBuffer,
    pos: BufferPosition,
    searchText: string,
    budget: Duration,
    ignorecase = false,
    match = smRegex,
    keep = SearchCountKey(),
): MatchCount =
  b.countMatches(
    pos,
    SearchCountKey(pattern: searchText, ignorecase: ignorecase, match: match),
    budget,
    keep,
  )

proc firstSubstituteMatch*(
    line, pattern: string, ignorecase: bool, match: SearchMatch
): Option[ColumnRange] =
  ## The columns of the first match of `pattern` :s would replace on `line`.
  for r in line.matchRanges(searchProgram(pattern, ignorecase, match), mwSubstitute):
    return some(ColumnRange(startCol: r.startCol, endCol: r.endCol))

proc countSubstituteMatches*(
    line, pattern: string, ignorecase, everyMatch: bool, match: SearchMatch
): int =
  ## How many matches of `pattern` :s would replace on `line`.
  for r in line.matchRanges(searchProgram(pattern, ignorecase, match), mwSubstitute):
    result.inc
    if not everyMatch:
      break

type
  LetterCase = enum
    lcKeep
    lcUpper
    lcLower

  ReplacementPieceKind = enum
    rpText
    rpGroup ## & and \0 to \9
    rpCase ## \u \l \U \L \e \E
    rpLineBreak ## \r and a typed CR

  ReplacementPiece = object
    case kind: ReplacementPieceKind
    of rpText:
      text: string
    of rpGroup:
      group: int
    of rpCase:
      oneChar: bool # \u and \l
      to: LetterCase # lcKeep for \e and \E, which end both
    of rpLineBreak:
      discard

  Replacement* = object ## The replacement of :s, as Vim's regsub() reads it
    pieces: seq[ReplacementPiece]
    usesGroups: bool # Has \1 to \9
    previous*: bool ## Has a `~`, which Vim reads as the previous replacement
    expression*: bool ## Starts with `\=`, which Vim reads as an expression

proc parseReplacement*(s: string): Replacement =
  ## `s` as Vim reads a :s replacement with 'magic': `&` and `\0` are the
  ## match, `\1` to `\9` its groups, `\u` `\l` `\U` `\L` `\e` `\E` change
  ## the case, `\r` and a typed CR break the line, `\n` and a typed NUL are a
  ## NUL, `\t` and `\b` are Tab and Ctrl-H, and a backslash before any
  ## other character takes it as it is. Unlike Vim, `~` is not the previous
  ## replacement and a leading `\=` is a plain `=`, not an expression.
  var text = ""
  template flush() =
    if text.len > 0:
      result.pieces.add(ReplacementPiece(kind: rpText, text: text))
      text = ""

  template add(piece: ReplacementPiece) =
    flush()
    result.pieces.add(piece)

  template caseChange(one: bool, letterCase: LetterCase) =
    add(ReplacementPiece(kind: rpCase, oneChar: one, to: letterCase))

  result.expression = s.startsWith("\\=")
  var i = 0
  while i < s.len:
    let c = s[i]
    if c == '&':
      add(ReplacementPiece(kind: rpGroup, group: 0))
    elif c == '~':
      result.previous = true
      text.add(c)
    elif c == '\\' and i + 1 < s.len:
      i.inc
      case s[i]
      of '0' .. '9':
        add(ReplacementPiece(kind: rpGroup, group: s[i].ord - '0'.ord))
        if s[i] != '0':
          result.usesGroups = true
      of 'u':
        caseChange(true, lcUpper)
      of 'l':
        caseChange(true, lcLower)
      of 'U':
        caseChange(false, lcUpper)
      of 'L':
        caseChange(false, lcLower)
      of 'e', 'E':
        caseChange(false, lcKeep)
      of 'n', '\n':
        text.add('\0')
      of 't':
        text.add('\t')
      of 'b':
        text.add('\b')
      of 'r':
        add(ReplacementPiece(kind: rpLineBreak))
      else:
        text.add(s[i])
    elif c == '\r':
      add(ReplacementPiece(kind: rpLineBreak))
    elif c == '\n':
      # A NUL typed on the command line, which keeps one as a line feed.
      text.add('\0')
    else:
      text.add(c)
    i.inc
  flush()

proc emit(res: var string, s: string, one: var LetterCase, all: LetterCase) =
  ## `s` added to `res` with the pending case changes applied. A byte that is
  ## not a character uses up a change of one, as in Vim, but stays as it is.
  if one == lcKeep and all == lcKeep:
    res.add(s)
    return
  var i = 0
  while i < s.len:
    let
      (rune, size) = s.charAtByte(i)
      change = if one != lcKeep: one else: all
    one = lcKeep
    if rune.isInvalidByteRune:
      res.add(s[i])
    else:
      case change
      of lcKeep:
        res.add(s[i ..< i + size])
      of lcUpper:
        res.add($rune.toUpper)
      of lcLower:
        res.add($rune.toLower)
    i += size

proc expand(r: Replacement, line: string, m: LiteralRange, lines: var seq[string]) =
  ## `r` for the match `m` on `line`, appended to `lines` with a line break
  ## starting a new one. A one-character case change waits for the next
  ## character and wins over an all-case change; a line break uses it up.
  var one, all = lcKeep
  for piece in r.pieces:
    case piece.kind
    of rpText:
      lines[^1].emit(piece.text, one, all)
    of rpGroup:
      let span =
        if piece.group == 0:
          m.startByte ..< m.endByte
        elif piece.group <= m.groups.len:
          m.groups[piece.group - 1]
        else:
          1 .. 0
      if span.a <= span.b:
        lines[^1].emit(line[span], one, all)
    of rpCase:
      if piece.oneChar:
        one = piece.to
      else:
        all = piece.to
        if piece.to == lcKeep:
          one = lcKeep
    of rpLineBreak:
      one = lcKeep
      lines.add("")

proc countCharsTo(text: string, chars, bytes: var int, pos: int) =
  ## Moves `chars`, the `charLen` of `text[0 ..< bytes]`, on to `pos`, which
  ## must not be before `bytes`. `bytes` is where `text` ended when last
  ## counted: a lead byte left waiting there is counted again, as the bytes
  ## since may complete it.
  assert pos >= bytes
  if text.mayAbsorbAtSeam(bytes):
    var lead = bytes - 1
    while text[lead].isContinuationByte:
      dec lead
    chars -= text.charLen(lead, bytes)
    bytes = lead
  chars += text.charLen(bytes, pos)
  bytes = pos

proc substituteLine(
    line, pattern: string,
    replacement: Replacement,
    ignorecase, everyMatch: bool,
    match: SearchMatch,
    replaced: var seq[ReplacedText],
    record: bool,
): tuple[lines: seq[string], count: int] =
  var
    copied = 0
    # The characters of the last line made so far, up to `countedBytes`: a
    # long line with many matches is not copied or counted again per match.
    countedChars = 0
    countedBytes = 0
  let
    withGroups = replacement.usesGroups
    p = searchProgram(pattern, ignorecase, match)
  for r in line.matchRanges(p, mwSubstitute, withGroups):
    if result.count == 0:
      result.lines = @[""]
    result.lines[^1].add(line[copied ..< r.startByte])
    let
      firstRow = result.lines.high
      firstByte = result.lines[^1].len
    replacement.expand(line, r, result.lines)
    if record:
      for row in firstRow .. result.lines.high:
        template text(): untyped =
          result.lines[row]

        let first = if row == firstRow: firstByte else: 0
        if row > firstRow:
          countedChars = 0
          countedBytes = 0
        text.countCharsTo(countedChars, countedBytes, first)
        let startCol = countedChars
        text.countCharsTo(countedChars, countedBytes, text.len)
        if text.len > first:
          replaced.add ReplacedText(
            line: row, cols: ColumnRange(startCol: startCol, endCol: countedChars)
          )
    result.count.inc
    copied = r.endByte
    if not everyMatch:
      break
  if result.count > 0:
    result.lines[^1].add(line[copied .. line.high])

proc substituteMatches*(
    line, pattern: string,
    replacement: Replacement,
    ignorecase, everyMatch: bool,
    match: SearchMatch,
): tuple[lines: seq[string], count: int] =
  ## The lines `line` becomes with the first match, or every match, replaced,
  ## and how many; no lines when none.
  var replaced: seq[ReplacedText]
  line.substituteLine(
    pattern, replacement, ignorecase, everyMatch, match, replaced, record = false
  )

iterator substitutions*(
    b: TextBuffer,
    rows: Slice[int],
    pattern: string,
    replacement: Replacement,
    ignorecase, everyMatch: bool,
    match: SearchMatch,
    withReplaced = false,
): tuple[line: int, lines: seq[string], count: int, replaced: seq[ReplacedText]] =
  ## What :s makes of each line of `rows` it changes, top down, and with
  ## `withReplaced` where in those lines the replacements went. The buffer
  ## must not change while it runs; the caller writes them all at once.
  for row in max(rows.a, 0) .. min(rows.b, b.len - 1):
    var replaced: seq[ReplacedText]
    var s = b.getLine(row).substituteLine(
        pattern, replacement, ignorecase, everyMatch, match, replaced, withReplaced
      )
    if s.count > 0:
      yield (line: row, lines: move s.lines, count: s.count, replaced: move replaced)

proc matchAt*(
    b: TextBuffer,
    pos: BufferPosition,
    searchText: string,
    ignorecase = false,
    match = smRegex,
): Option[ColumnRange] =
  ## The match of `searchText` a search goes through that the cursor at `pos`
  ## is on, matching as `match` says: one it stands in, an empty one where it
  ## stands, or one at the end of the line when it is on the last character,
  ## with its composing characters, where a search puts it.
  if pos.line < 0 or pos.line >= b.len or pos.column < 0:
    return none(ColumnRange)
  let
    line = b.getLine(pos.line)
    charEnd = line.nextCharColumn(pos.column)
  for r in line.matchRanges(searchProgram(searchText, ignorecase, match), mwSearch):
    let cols = ColumnRange(startCol: r.startCol, endCol: r.endCol)
    if cols.covers(pos.column) or r.cursorColumn(line) in pos.column ..< charEnd:
      return some(cols)
    if r.startCol > pos.column:
      break
  none(ColumnRange)

type LineMatch* = object ## A match a search reaches
  line*: int
  cols*: ColumnRange

proc start*(m: LineMatch): BufferPosition =
  ## Where `m` starts.
  BufferPosition(line: m.line, column: m.cols.startCol)

proc findMatchFrom*(
    b: TextBuffer,
    searchText: string,
    startPos: BufferPosition,
    ignorecase: bool,
    match: SearchMatch,
    direction: SearchDirection,
): Option[LineMatch] =
  ## The match of `searchText` a search from `startPos` reaches first, going
  ## `direction`, of those it goes through (`matchRanges`). It wraps around up
  ## to and including the start line, which it takes whole as the second
  ## round of Vim's searchit does: the only match is found again.
  let p = searchProgram(searchText, ignorecase, match)
  if startPos.line < 0 or startPos.line >= b.len or not p.isSearchable:
    return none(LineMatch)

  let forward = direction == Forward
  proc pick(row, limit: int): Option[LineMatch] =
    ## The first match on `row` past the character at column `limit` going
    ## forward, the last one before it going back; any when `limit` is
    ## negative. As in Vim's searchit, the character takes its composing
    ## characters with it.
    let shared = b.sharedLine(row)
    template line(): untyped =
      shared.text

    let past =
      if forward and limit >= 0:
        line.nextCharColumn(limit)
      else:
        0
    for r in shared.matchRanges(p, mwSearch):
      let found =
        LineMatch(line: row, cols: ColumnRange(startCol: r.startCol, endCol: r.endCol))
      if forward:
        if r.cursorColumn(line) >= past:
          return some(found)
      elif limit < 0 or r.startCol < limit:
        result = some(found)
      else:
        break

  # Going back from a negative column, nothing on the start line comes
  # before. Going forward from one, the first pick takes the line whole.
  let
    limit =
      if forward:
        startPos.column
      else:
        max(startPos.column, 0)
    rounds =
      if forward and startPos.column < 0:
        b.len - 1
      else:
        b.len
  result = pick(startPos.line, limit)
  for i in 1 .. rounds:
    if result.isSome:
      break
    result = pick((startPos.line + (if forward: i else: b.len - i)) mod b.len, -1)

template byteSliceEqualsWord(
    line: string, startByte, endByte: int, word: string
): bool =
  ## Compare `line[startByte..<endByte]` to `word` without allocation.
  ## Byte equality holds for UTF-8; allocation-free for render hot path.
  ## `block` expression (no `return`) — pass side-effect-free args only.
  block:
    var eq = endByte - startByte == word.len
    if eq:
      for k in 0 ..< word.len:
        if line[startByte + k] != word[k]:
          eq = false
          break
    eq

proc findWordMatchRanges*(
    line: string,
    word: string,
    excludeCol: int = -1,
    fromByte = 0,
    fromCol = 0,
    toByte = int.high,
): seq[ColumnRange] =
  ## Find all occurrences of `word` in `line`, returning ColumnRange results.
  ## If `excludeCol` >= 0, the word containing that column is excluded from results.
  ## Only occurrences overlapping bytes `fromByte ..< toByte` are found;
  ## `fromByte` must be the start of character `fromCol`. An inconsistent pair
  ## finds nothing instead of raising.
  if word.len == 0 or line.len == 0 or fromByte < 0 or fromByte > line.len or fromCol < 0 or
      (fromByte > 0 and fromCol == 0):
    return @[]

  # Scan word runs by column [runStartCol, col) and bytes [runStartByte, bytePos).
  # Byte-slice compare avoids allocating seq[Rune]/strings per frame.
  var
    col = fromCol
    bytePos = fromByte
    runStartCol = -1
    runStartByte = 0

  # Back up to the start of the word run `fromByte` cuts; once it is longer
  # than `word` it cannot match, so stop there.
  while bytePos > 0 and fromByte - bytePos <= word.len:
    let prev = line.prevCharStart(bytePos)
    if not isWordChar(line.charAtByte(prev)[0]):
      break
    if col == 0:
      return @[]
    bytePos = prev
    dec col

  while bytePos < line.len:
    if bytePos >= toByte and (runStartCol < 0 or bytePos - runStartByte > word.len):
      return
    # `charAtByte` keeps `col` in sync with buffer/renderer.
    let charStartByte = bytePos
    let (r, size) = line.charAtByte(bytePos)
    bytePos += size
    if isWordChar(r):
      if runStartCol < 0:
        runStartCol = col
        runStartByte = charStartByte
    elif runStartCol >= 0:
      # Word run ends; emit if matches.
      if byteSliceEqualsWord(line, runStartByte, charStartByte, word) and
          not (excludeCol >= 0 and excludeCol >= runStartCol and excludeCol < col):
        result.add(ColumnRange(startCol: runStartCol, endCol: col))
      runStartCol = -1
    inc col

  # Emit trailing word run at EOL.
  if runStartCol >= 0 and byteSliceEqualsWord(line, runStartByte, bytePos, word) and
      not (excludeCol >= 0 and excludeCol >= runStartCol and excludeCol < col):
    result.add(ColumnRange(startCol: runStartCol, endCol: col))

proc findWordMatchRanges*(
    b: TextBuffer, lineIndex: int, word: string, excludeCol: int = -1
): seq[ColumnRange] =
  ## `findWordMatchRanges` on line `lineIndex` of `b`.
  if word.len == 0 or lineIndex < 0 or lineIndex >= b.len:
    return @[]
  b.getLine(lineIndex).findWordMatchRanges(word, excludeCol)

proc identInLine*(line: string, column: int, ident = true): Option[ColumnRange] =
  ## The text * and # search for, as Vim's find_ident_under_cursor() finds it
  ## in `line`: the keyword under or after `column`, else the non-blank text
  ## there. A keyword is a run of word characters of one class (mb_get_class),
  ## so `日本` in `abc日本def` is one; the text runs on to a blank. A character
  ## takes its composing characters with it. Without `ident`, the whole run of
  ## non-blanks there (FIND_STRING alone).
  # Walks the bytes, keeping each place's byte and column: a decode of the
  # line would allocate four bytes a character for a word or two.
  proc class(b: int): int =
    ## The class of the character starting at `b`, which is not composing.
    if b < line.len:
      mbClass(line.charAtByte(b)[0])
    else:
      0

  proc next(b, col: var int) =
    let (n, ahead) = line.nextCharStart(b)
    b = n
    col += ahead

  var
    b = 0
    col = 0
  while col < max(column, 0) and b < line.len:
    b += line.runeSizeAt(b)
    col += 1
  if b < line.len:
    let (base, back) = line.baseCharStart(b)
    b = base
    col -= back
  let (startByte, startCol) = (b, col)
  var keyword = ident
  if ident:
    while b < line.len and class(b) < 2:
      next(b, col)
  if not ident or b >= line.len:
    keyword = false
    (b, col) = (startByte, startCol)
    while b < line.len and class(b) == 0:
      next(b, col)
    if b >= line.len:
      return none(ColumnRange)

  let startClass = class(b)
  proc sameRun(c: int): bool =
    if ident:
      c == startClass
    else:
      c != 0

  while col > 0:
    let (prev, back) = line.baseCharStart(line.prevCharStart(b))
    if not sameRun(class(prev)):
      break
    b = prev
    col -= back + 1
  var
    endByte = b
    endCol = col
  while endByte < line.len and
      (if keyword: class(endByte) == startClass else: class(endByte) != 0):
    next(endByte, endCol)
  some(ColumnRange(startCol: col, endCol: endCol))

proc identUnderCursor*(b: TextBuffer, pos: BufferPosition): Option[ColumnRange] =
  ## `identInLine` on the line of `pos`.
  if pos.line < 0 or pos.line >= b.len:
    return none(ColumnRange)
  b.getLine(pos.line).identInLine(pos.column)
