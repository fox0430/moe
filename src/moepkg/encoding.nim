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

## Character encoding detection and transcoding for text files
##
## This module provides utilities for detecting character encodings from
## raw file content. It supports various Unicode encodings (UTF-8, UTF-16, UTF-32)
## with BOM and without BOM detection, plus decoding to / encoding from the
## editor's internal UTF-8 representation.

import std/unicode

import pkg/results

type CharacterEncoding* = enum
  ## Supported character encodings
  utf8
  utf16
  utf16Be
  utf16Le
  utf32
  utf32Be
  utf32Le
  unknown

proc encodingToString*(encoding: CharacterEncoding): string =
  ## Convert encoding enum to display string
  case encoding
  of CharacterEncoding.utf8:
    return "UTF-8"
  of CharacterEncoding.utf16:
    return "UTF-16"
  of CharacterEncoding.utf16Be:
    return "UTF-16BE"
  of CharacterEncoding.utf16Le:
    return "UTF-16LE"
  of CharacterEncoding.utf32:
    return "UTF-32"
  of CharacterEncoding.utf32Be:
    return "UTF-32BE"
  of CharacterEncoding.utf32Le:
    return "UTF-32LE"
  of CharacterEncoding.unknown:
    return "UNKNOWN"

proc validateUtf16Be(s: string): bool =
  ## Validate if string is valid UTF-16 Big Endian
  if (s.len mod 2) != 0:
    return false

  var i = 0

  proc advance(): int =
    result = 256 * ord(s[i]) + ord(s[i + 1])
    i += 2

  while i < s.len:
    let curr = advance()
    if curr <= 0xD7FF or (0xE000 <= curr and curr <= 0xFFFF):
      continue
    if i >= s.len:
      return false
    let next = advance()
    if (not (0xD800 <= curr and curr <= 0xDBFF)) or
        (not (0xDC00 <= next and next <= 0xDFFF)):
      return false

  return true

proc validateUtf16Le(s: string): bool =
  ## Validate if string is valid UTF-16 Little Endian
  if (s.len mod 2) != 0:
    return false

  var i = 0

  proc advance(): int =
    result = ord(s[i]) + 256 * ord(s[i + 1])
    i += 2

  while i < s.len:
    let curr = advance()
    if curr <= 0xD7FF or (0xE000 <= curr and curr <= 0xFFFF):
      continue
    if i >= s.len:
      return false
    let next = advance()
    if (not (0xD800 <= curr and curr <= 0xDBFF)) or
        (not (0xDC00 <= next and next <= 0xDFFF)):
      return false

  return true

proc validateUtf32Be(s: string): bool =
  ## Validate if string is valid UTF-32 Big Endian
  if (s.len mod 4) != 0:
    return false

  var i = 0
  proc advance(): uint32 =
    result =
      0x1000000'u32 * uint32(ord(s[i])) + 0x10000'u32 * uint32(ord(s[i + 1])) +
      0x100'u32 * uint32(ord(s[i + 2])) + uint32(ord(s[i + 3]))
    i += 4

  while i < s.len:
    let curr = advance()
    if curr > 0x10FFFF'u32:
      return false

  return true

proc validateUtf32Le(s: string): bool =
  ## Validate if string is valid UTF-32 Little Endian
  if (s.len mod 4) != 0:
    return false

  var i = 0
  proc advance(): uint32 =
    result =
      uint32(ord(s[i])) + 0x100'u32 * uint32(ord(s[i + 1])) +
      0x10000'u32 * uint32(ord(s[i + 2])) + 0x1000000'u32 * uint32(ord(s[i + 3]))
    i += 4

  while i < s.len:
    let curr = advance()
    if curr > 0x10FFFF'u32:
      return false

  return true

proc count0000(s: string): int =
  ## Count consecutive null bytes (used for UTF-16 detection heuristic)
  var i = 0
  while i + 1 < s.len:
    if ord(s[i]) == 0x00 and ord(s[i + 1]) == 0x00:
      inc(result)
    i += 2

const EncodingDetectionSampleSize* = 8 * 1024
  ## Number of bytes to sample from the beginning of a file for encoding
  ## detection. 8 KB is enough to reliably detect BOM markers and encoding
  ## patterns while avoiding full-file scans on large files.

proc utf8SequenceLen(s: string, i: int): int =
  ## Length of the UTF-8 sequence starting at byte `i`, or 0 when the bytes
  ## there are not one: a bad leading byte, a truncated or mis-continued
  ## sequence, an overlong encoding, a surrogate, or a code point past
  ## U+10FFFF.
  let b = ord(s[i])
  if b < 0x80:
    return 1

  var byteLen = 0
  if (b and 0xE0) == 0xC0:
    byteLen = 2
  elif (b and 0xF0) == 0xE0:
    byteLen = 3
  elif (b and 0xF8) == 0xF0:
    byteLen = 4
  if byteLen == 0 or i + byteLen > s.len:
    # Invalid leading byte or truncated sequence
    return 0

  var cp: uint32 =
    case byteLen
    of 2:
      uint32(b and 0x1F)
    of 3:
      uint32(b and 0x0F)
    else:
      uint32(b and 0x07)
  for j in 1 ..< byteLen:
    let cb = ord(s[i + j])
    if (cb and 0xC0) != 0x80:
      return 0
    cp = (cp shl 6) or uint32(cb and 0x3F)

  # Reject overlong encodings, surrogates, and code points above U+10FFFF
  if byteLen == 2 and cp < 0x80:
    return 0
  if byteLen == 3 and (cp < 0x800 or cp in 0xD800'u32 .. 0xDFFF'u32):
    return 0
  if byteLen == 4 and (cp < 0x10000'u32 or cp > 0x10FFFF'u32):
    return 0
  byteLen

proc invalidUtf8At*(s: string): int =
  ## Byte offset of the first invalid UTF-8 sequence, or -1 if `s` is valid
  ## UTF-8. `s` must be a complete string: a sequence truncated by the end of
  ## `s` is reported as invalid, so a caller splitting a stream into chunks
  ## must rejoin a split sequence before calling this.
  var i = 0
  while i < s.len:
    let byteLen = utf8SequenceLen(s, i)
    if byteLen == 0:
      return i
    i += byteLen
  -1

proc sanitizeInvalidUtf8*(s: sink string): string =
  ## Replace invalid UTF-8 sequences with U+FFFD. Applied at input boundaries
  ## (paste, clipboard, PTY) where untrusted text enters the editor. Valid
  ## text is handed back as it came, without a copy.
  let firstInvalid = s.invalidUtf8At
  if firstInvalid < 0:
    return s
  result = newStringOfCap(s.len + 2)
  result.add s[0 ..< firstInvalid]
  var i = firstInvalid
  while i < s.len:
    let byteLen = utf8SequenceLen(s, i)
    if byteLen == 0:
      # Invalid sequence: substitute U+FFFD for the leading byte only, so a
      # stray continuation byte is not consumed along with a valid one.
      result.add("\xEF\xBF\xBD")
      inc i
    elif byteLen == 1:
      # Fast path: appending a char avoids the allocation a slice would make.
      result.add(s[i])
      inc i
    else:
      result.add(s[i ..< i + byteLen])
      inc i, byteLen

const EncodingDetectionSampleLen = EncodingDetectionSampleSize div 4 * 4
  ## Sample length for `detectCharacterEncoding`, 4-byte aligned.

proc utf8TruncatedTailStart*(s: string): int =
  ## Start offset of a UTF-8 sequence cut short by the end of `s`, or -1 when
  ## `s` does not end in one. Only the last 3 bytes can begin such a sequence.
  for i in countdown(s.len - 1, max(0, s.len - 3)):
    let b = ord(s[i])
    if (b and 0xC0) == 0x80:
      # Continuation byte: walk back to the leading byte.
      continue
    var byteLen = 0
    if (b and 0xE0) == 0xC0:
      byteLen = 2
    elif (b and 0xF0) == 0xE0:
      byteLen = 3
    elif (b and 0xF8) == 0xF0:
      byteLen = 4
    if byteLen > s.len - i:
      return i
    return -1
  -1

proc endsInHighSurrogateAt(s: string, endByte: int): bool =
  ## True if the two bytes before `endByte` form a high surrogate in BE or LE.
  ## Such a cut can split a surrogate pair.
  if endByte < 2 or endByte > s.len:
    return false
  let
    be = 256 * ord(s[endByte - 2]) + ord(s[endByte - 1])
    le = ord(s[endByte - 2]) + 256 * ord(s[endByte - 1])
  (0xD800 <= be and be <= 0xDBFF) or (0xD800 <= le and le <= 0xDBFF)

proc endsInHighSurrogate(s: string): bool =
  ## `endsInHighSurrogateAt` for the end of `s`.
  s.endsInHighSurrogateAt(s.len)

proc detectCharacterEncoding*(s: string): CharacterEncoding =
  ## Detect character encoding from raw file content
  ##
  ## This function attempts to guess the character encoding of a string by:
  ## 1. Checking for BOM (Byte Order Mark) headers
  ## 2. Validating against known Unicode formats
  ## 3. Using heuristics to disambiguate similar encodings
  ##
  ## Only the first `EncodingDetectionSampleSize` bytes are examined to avoid
  ## expensive full-file scans on large files.
  ##
  ## Returns:
  ## - `utf8` if only ASCII characters are included or UTF-8 BOM is found
  ## - Specific encoding type if detected with confidence
  ## - `unknown` if encoding format cannot be determined
  ##
  ## Note: Currently only Unicode formats are supported

  # Check UTF-8 BOM
  if s.len >= 3 and s[0 .. 2] == "\xEF\xBB\xBF":
    return CharacterEncoding.utf8

  if s.len >= 4:
    # Check UTF-32 BOM (must be before UTF-16: FF FE 00 00 shares prefix FF FE)
    if s[0 .. 3] == "\x00\x00\xFE\xFF" or s[0 .. 3] == "\xFF\xFE\x00\x00":
      return CharacterEncoding.utf32

  if s.len >= 2:
    # Check UTF-16 BOM
    if s[0 .. 1] == "\xFE\xFF" or s[0 .. 1] == "\xFF\xFE":
      return CharacterEncoding.utf16

  # Validate only a prefix to avoid O(n) scans. Extend it if it ends on a
  # high surrogate so a surrogate pair is not split at the cut.
  let sample =
    if s.len > EncodingDetectionSampleSize:
      var sampleLen = EncodingDetectionSampleLen
      if sampleLen + 2 <= s.len and s.endsInHighSurrogateAt(sampleLen):
        if sampleLen + 4 <= s.len:
          sampleLen += 4
        else:
          sampleLen += 2
      s[0 ..< sampleLen]
    else:
      s

  # Try UTF-8 validation first (most common). Uses the full validation
  # (overlongs, surrogates, > U+10FFFF rejected) shared with input sanitizing.
  # The sample cut can split a multi-byte sequence, which `invalidUtf8At`
  # reports as invalid, so drop a truncated trailing sequence before the check.
  let utf8Sample =
    if s.len > EncodingDetectionSampleSize:
      let tailStart = sample.utf8TruncatedTailStart
      if tailStart >= 0:
        sample[0 ..< tailStart]
      else:
        sample
    else:
      sample
  if utf8Sample.invalidUtf8At == -1:
    return CharacterEncoding.utf8

  # If the sample ends on a high surrogate, re-validate UTF-16 on the full
  # string; UTF-8/UTF-32 are unaffected.
  var utf16Sample = sample
  if s.len > EncodingDetectionSampleSize and sample.endsInHighSurrogate:
    utf16Sample = s

  # Try other Unicode encodings
  var validEncodings: seq[CharacterEncoding]
  if utf16Sample.validateUtf16Be:
    validEncodings.add(CharacterEncoding.utf16Be)
  if utf16Sample.validateUtf16Le:
    validEncodings.add(CharacterEncoding.utf16Le)
  if sample.validateUtf32Be:
    validEncodings.add(CharacterEncoding.utf32Be)
  if sample.validateUtf32Le:
    validEncodings.add(CharacterEncoding.utf32Le)

  # Use heuristic to filter out UTF-16 if there are too many null bytes
  # (UTF-32 is more likely in that case)
  let threshold = (sample.len / 2) * (2 / 5)
  if float(count0000(sample)) >= threshold:
    # If there are too many 0x000, assume it is not UTF-16.
    if validEncodings.contains(CharacterEncoding.utf16Be):
      validEncodings.delete(validEncodings.find(CharacterEncoding.utf16Be))
    if validEncodings.contains(CharacterEncoding.utf16Le):
      validEncodings.delete(validEncodings.find(CharacterEncoding.utf16Le))

  if validEncodings.len == 1:
    return validEncodings[0]

  return CharacterEncoding.unknown

proc utf16ToUtf8(s: openArray[char], littleEndian: bool): Result[string, string] =
  if (s.len mod 2) != 0:
    return Result[string, string].err "byte length is not a multiple of 2"

  var i = 0

  template advance(): int =
    let unit =
      if littleEndian:
        ord(s[i]) + 256 * ord(s[i + 1])
      else:
        256 * ord(s[i]) + ord(s[i + 1])
    i += 2
    unit

  # Sized first so the buffer that keeps the text holds no spare room: ASCII
  # needs half of `s.len`. Each surrogate counts half of its pair's 4 bytes.
  var size = 0
  while i < s.len:
    let unit = advance()
    if unit < 0x80:
      size += 1
    elif unit < 0x800 or (unit >= 0xD800 and unit <= 0xDFFF):
      size += 2
    else:
      size += 3
  var res = newStringOfCap(size)
  i = 0

  while i < s.len:
    let curr = advance()
    if curr >= 0xD800 and curr <= 0xDBFF:
      if i >= s.len:
        return Result[string, string].err "truncated surrogate pair"
      let next = advance()
      if next < 0xDC00 or next > 0xDFFF:
        return Result[string, string].err "invalid surrogate pair"
      let point = 0x10000 + ((curr - 0xD800) shl 10) + (next - 0xDC00)
      res.add Rune(point).toUTF8
    elif curr >= 0xDC00 and curr <= 0xDFFF:
      return Result[string, string].err "unpaired low surrogate"
    else:
      res.add Rune(curr).toUTF8

  Result[string, string].ok res

proc utf8ToUtf16(s: string, littleEndian: bool): string =
  result = newStringOfCap(s.len * 2)

  template addUnit(unit: int) =
    if littleEndian:
      result.add char(unit and 0xFF)
      result.add char((unit shr 8) and 0xFF)
    else:
      result.add char((unit shr 8) and 0xFF)
      result.add char(unit and 0xFF)

  for r in s.runes:
    let point = int(r)
    if point < 0x10000:
      addUnit(point)
    elif point <= 0x10FFFF:
      let v = point - 0x10000
      addUnit(0xD800 + (v shr 10))
      addUnit(0xDC00 + (v and 0x3FF))
    else:
      addUnit(0xFFFD)

proc utf32ToUtf8(s: openArray[char], littleEndian: bool): Result[string, string] =
  if (s.len mod 4) != 0:
    return Result[string, string].err "byte length is not a multiple of 4"

  var i = 0

  template advance(): uint32 =
    let point =
      if littleEndian:
        uint32(ord(s[i])) + 0x100'u32 * uint32(ord(s[i + 1])) +
          0x10000'u32 * uint32(ord(s[i + 2])) + 0x1000000'u32 * uint32(ord(s[i + 3]))
      else:
        0x1000000'u32 * uint32(ord(s[i])) + 0x10000'u32 * uint32(ord(s[i + 1])) +
          0x100'u32 * uint32(ord(s[i + 2])) + uint32(ord(s[i + 3]))
    i += 4
    point

  # Sized first so the buffer that keeps the text holds no spare room.
  var size = 0
  while i < s.len:
    let point = advance()
    if point < 0x80'u32:
      size += 1
    elif point < 0x800'u32:
      size += 2
    elif point < 0x10000'u32:
      size += 3
    else:
      size += 4
  var res = newStringOfCap(size)
  i = 0

  while i < s.len:
    let point = advance()
    if point > 0x10FFFF'u32:
      return Result[string, string].err "code point out of range"
    if point >= 0xD800'u32 and point <= 0xDFFF'u32:
      # A surrogate is not a scalar value; encoding it would emit invalid UTF-8.
      return Result[string, string].err "surrogate code point"
    res.add Rune(int(point)).toUTF8

  Result[string, string].ok res

proc utf8ToUtf32(s: string, littleEndian: bool): string =
  result = newStringOfCap(s.len * 4)
  for r in s.runes:
    var point = uint32(r)
    if point > 0x10FFFF'u32:
      point = 0xFFFD
    if littleEndian:
      result.add char(point and 0xFF)
      result.add char((point shr 8) and 0xFF)
      result.add char((point shr 16) and 0xFF)
      result.add char((point shr 24) and 0xFF)
    else:
      result.add char((point shr 24) and 0xFF)
      result.add char((point shr 16) and 0xFF)
      result.add char((point shr 8) and 0xFF)
      result.add char(point and 0xFF)

proc decodeToUtf8*(
    s: openArray[char], encoding: CharacterEncoding
): Result[string, string] =
  ## Decode raw file bytes (BOM already stripped) to UTF-8 for internal
  ## storage. `utf8`/`unknown` are returned unchanged; the generic
  ## `utf16`/`utf32` values assume big endian (the Unicode default when
  ## the byte order is unspecified). Takes a view so a caller can skip a BOM
  ## without copying the bytes after it.
  case encoding
  of CharacterEncoding.utf16Le:
    utf16ToUtf8(s, littleEndian = true)
  of CharacterEncoding.utf16Be, CharacterEncoding.utf16:
    utf16ToUtf8(s, littleEndian = false)
  of CharacterEncoding.utf32Le:
    utf32ToUtf8(s, littleEndian = true)
  of CharacterEncoding.utf32Be, CharacterEncoding.utf32:
    utf32ToUtf8(s, littleEndian = false)
  of CharacterEncoding.utf8, CharacterEncoding.unknown:
    var copied = newString(s.len)
    if s.len > 0:
      copyMem(copied[0].addr, s[0].unsafeAddr, s.len)
    Result[string, string].ok copied

proc decodeToUtf8*(s: string, encoding: CharacterEncoding): Result[string, string] =
  if encoding in {CharacterEncoding.utf8, CharacterEncoding.unknown}:
    Result[string, string].ok s
  else:
    decodeToUtf8(s.toOpenArray(0, s.high), encoding)

proc encodeFromUtf8*(s: string, encoding: CharacterEncoding): string =
  ## Encode internal UTF-8 text to the given on-disk encoding (without BOM).
  ## Invalid code points are replaced with U+FFFD.
  case encoding
  of CharacterEncoding.utf16Le:
    utf8ToUtf16(s, littleEndian = true)
  of CharacterEncoding.utf16Be, CharacterEncoding.utf16:
    utf8ToUtf16(s, littleEndian = false)
  of CharacterEncoding.utf32Le:
    utf8ToUtf32(s, littleEndian = true)
  of CharacterEncoding.utf32Be, CharacterEncoding.utf32:
    utf8ToUtf32(s, littleEndian = false)
  of CharacterEncoding.utf8, CharacterEncoding.unknown:
    s

proc bomBytes*(encoding: CharacterEncoding): string =
  ## BOM byte sequence for the given encoding (big endian for the generic
  ## utf16/utf32 values). Empty for unknown.
  case encoding
  of CharacterEncoding.utf8: "\xEF\xBB\xBF"
  of CharacterEncoding.utf16Le: "\xFF\xFE"
  of CharacterEncoding.utf16Be, CharacterEncoding.utf16: "\xFE\xFF"
  of CharacterEncoding.utf32Le: "\xFF\xFE\x00\x00"
  of CharacterEncoding.utf32Be, CharacterEncoding.utf32: "\x00\x00\xFE\xFF"
  of CharacterEncoding.unknown: ""
