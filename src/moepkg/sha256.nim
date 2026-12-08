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

## SHA-256, from bearssl. Unlike `std/hashes`, its values hold across Nim
## versions, so they can be kept on disk.

import bearssl/abi/bearssl_hash

type
  Sha256* = object
    ctx: Sha256Context

  Sha256Digest* = array[32, byte]

proc initSha256*(): Sha256 =
  sha256Init(result.ctx)

proc update*(h: var Sha256, data: openArray[byte]) =
  if data.len > 0:
    sha256Update(h.ctx, unsafeAddr data[0], csize_t(data.len))

proc update*(h: var Sha256, data: openArray[char]) =
  if data.len > 0:
    sha256Update(h.ctx, unsafeAddr data[0], csize_t(data.len))

proc finish*(h: var Sha256): Sha256Digest =
  sha256Out(h.ctx, addr result[0])

proc sha256*(data: openArray[char]): Sha256Digest =
  var h = initSha256()
  h.update(data)
  h.finish()

proc toHex*(digest: Sha256Digest): string =
  const Digits = "0123456789abcdef"
  result = newStringOfCap(digest.len * 2)
  for b in digest:
    result.add Digits[int(b shr 4)]
    result.add Digits[int(b and 0x0f)]
