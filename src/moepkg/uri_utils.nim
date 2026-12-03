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

## URI/URL detection and external program launching utilities.
## Used by the `gf` command to open URIs under the cursor.

import std/[options, sequtils, strutils, unicode, uri]

when defined(linux):
  import std/[oserrors, posix]
  import fork_exec_linux
elif not (defined(moe.embedded) and defined(windows)):
  import std/osproc
when defined(posix):
  import logger, posix_wait

import pkg/results

import unicode_utils

const
  UriSchemes* = ["https://", "http://", "file://", "mailto:", "ftp://", "ssh://"]

  # Characters that terminate a URI (all ASCII).
  UriBreakChars =
    Whitespace + {'<', '>', '"', '`', '[', ']', '{', '}', '|', '\\', '^', '\''}

  # Trailing characters that are usually punctuation, not part of the URI.
  TrailingPunctuation = {'.', ',', ';', ':', '!', '?'}

proc isUriBreakRune(r: Rune): bool =
  let c = r.int32
  if c > 127:
    return false
  return char(c) in UriBreakChars

proc stripTrailingPunctuation(runes: seq[Rune]): seq[Rune] =
  ## Remove trailing punctuation that is likely not part of the URI.
  ## Handle balanced parentheses (common in Wikipedia URLs).
  result = runes
  while result.len > 0:
    let last = result[^1]
    if last == Rune(')'):
      if result.count(Rune(')')) > result.count(Rune('(')):
        result.setLen(result.len - 1)
      else:
        break
    elif last == Rune(']'):
      if result.count(Rune(']')) > result.count(Rune('[')):
        result.setLen(result.len - 1)
      else:
        break
    elif last.int32 < 128 and char(last.int32) in TrailingPunctuation:
      result.setLen(result.len - 1)
    else:
      break

proc findSchemeAtRune(runes: seq[Rune], pos: int): int =
  ## Check if any URI scheme starts at the given rune position.
  ## Returns the length (in runes) of the scheme if found, -1 otherwise.
  ## Since URI schemes are ASCII, rune length == byte length.
  for scheme in UriSchemes:
    if pos + scheme.len <= runes.len:
      var matches = true
      for j in 0 ..< scheme.len:
        let r = runes[pos + j]
        if r.int32 > 127 or char(r.int32).toLowerAscii != scheme[j]:
          matches = false
          break
      if matches:
        return scheme.len
  return -1

type UriMatch* = tuple[start, finish: int, uri: string]

proc findAllUris*(line: string, maxChars: int = 0): seq[UriMatch] =
  ## Find all URIs in a line of text.
  ## Returns a sequence of (start column, end column, uri string), in the
  ## character columns buffer positions use.
  ##
  ## `maxChars > 0` bounds the scan to the first `maxChars` characters (matching
  ## the syntax-highlight cap); URIs past the cap aren't highlighted anyway, and
  ## one straddling it is underlined only up to it. `charSubStr` scans at most
  ## `maxChars` characters, keeping the cost O(cap), and `toCharRunes` steps the
  ## same way `charLen` does, so its indices are the columns the buffer uses.
  let scanned =
    if maxChars > 0 and line.len > maxChars:
      line.charSubStr(0, maxChars)
    else:
      line
  # Every scheme has a ':'; most lines have none, so skip the rune decode.
  if ':' notin scanned:
    return
  let runes = scanned.toCharRunes
  var pos = 0
  while pos < runes.len:
    let schemeLen = findSchemeAtRune(runes, pos)
    if schemeLen < 0:
      inc pos
      continue

    # Found a scheme. Now scan forward for the URI body.
    let uriStart = pos
    var uriEnd = pos + schemeLen
    while uriEnd < runes.len and not runes[uriEnd].isUriBreakRune:
      inc uriEnd
    dec uriEnd # uriEnd is now the last rune index

    if uriEnd < uriStart + schemeLen:
      # Scheme only, no body
      pos = uriStart + schemeLen
      continue

    let rawRunes = runes[uriStart .. uriEnd]
    let strippedRunes = stripTrailingPunctuation(rawRunes)
    # Sliced out of the line rather than rebuilt from the runes: `$` on an
    # undecodable byte would emit invalid UTF-8 into a URI handed to a browser.
    let uri = line.charSubStr(uriStart, strippedRunes.len)
    let finish = uriStart + strippedRunes.len - 1
    result.add((start: uriStart, finish: finish, uri: uri))
    pos = uriEnd + 1

proc extractUriAtPosition*(line: string, column: int): Option[string] =
  ## Extract the URI at the given cursor column, if any.
  for m in findAllUris(line):
    if column >= m.start and column <= m.finish:
      return some(m.uri)
  return none(string)

proc extractFilePathAtPosition*(line: string, column: int): Option[string] =
  ## Extract a file path at the given cursor column.
  ## Recognizes absolute paths (/...) and relative paths (./..., ../).
  let runes = line.toCharRunes
  if column >= runes.len:
    return none(string)

  let pathBreakChars =
    Whitespace + {'<', '>', '"', '`', '[', ']', '{', '}', '(', ')', '\''}

  proc isPathBreak(r: Rune): bool =
    let c = r.int32
    if c > 127:
      return false
    return char(c) in pathBreakChars

  # Find the start of the path: scan backward from cursor
  var start = column
  while start > 0 and not runes[start - 1].isPathBreak:
    dec start

  # Find the end of the path: scan forward from cursor
  var finish = column
  while finish < runes.len - 1 and not runes[finish + 1].isPathBreak:
    inc finish

  if finish < start:
    return none(string)

  let path = line.charSubStr(start, finish - start + 1)

  # Must look like a file path
  if path.startsWith("/") or path.startsWith("./") or path.startsWith("../") or
      path.startsWith("~"):
    return some(path)

  return none(string)

proc isLocalFileUri*(uri: string): bool =
  ## Returns true if the URI uses the file:// scheme.
  uri.startsWith("file://")

proc isExternalUri*(uri: string): bool =
  ## Returns true if the URI uses an external scheme (http, https, mailto, etc).
  uri.startsWith("http://") or uri.startsWith("https://") or uri.startsWith("mailto:") or
    uri.startsWith("ftp://") or uri.startsWith("ssh://")

proc fileUriToPath*(uri: string): string =
  ## Convert a file:// URI to a local file path, percent-decoding it.
  if uri.startsWith("file://"):
    return decodeUrl(uri[7 ..^ 1], decodePlus = false)
  return uri

proc openExternalUri*(uri: string): Result[void, string] =
  ## Open an external URI using the platform's default handler, without
  ## waiting for it. Returns an error when the handler is missing or cannot
  ## be launched.
  when defined(moe.embedded) and defined(windows):
    return err("Opening external URIs is unavailable in embedded mode on Windows")
  else:
    let cmd = when defined(macosx): "open" else: "xdg-open"

    when defined(posix):
      discard reapLeft()
    when defined(linux):
      # Never the terminal moe draws on, nor moe's descriptors: started as
      # child_process starts one where posix_spawn cannot do it all.
      let null = posix.open("/dev/null", O_RDWR or O_CLOEXEC)
      if null < 0:
        return err("Failed to open " & uri & ": " & osErrorMsg(osLastError()))
      let started = forkExec(cmd, "", @[uri], null, null, null)
      discard posix.close(null)
      if started.isErr:
        if started.error == OSErrorCode(ENOENT):
          return err("Failed to open " & uri & ": " & cmd & " not found")
        return err("Failed to open " & uri & ": " & osErrorMsg(started.error))
      let pid = started.get.int
    else:
      var pid: int
      try:
        let p = startProcess(cmd, args = @[uri], options = {poUsePath})
        pid = p.processID
        p.close()
      except OSError as e:
        return err("Failed to open " & uri & ": " & e.msg)
    # It may run on as the browser; reaped once it exits.
    when defined(posix):
      if not leaveToReaper(pid):
        logWarn("uri", cmd & " left with no room to reap it")
    ok()
