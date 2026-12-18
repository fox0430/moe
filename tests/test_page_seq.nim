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

import std/[unittest, atomics, typedthreads]

import ../src/moepkg/page_seq {.all.}

const Big = (4 shl 20) div sizeof(int) ## Items that fill 4 MiB, mapped

var given: Atomic[int]

proc countGiven() {.nimcall, gcsafe, raises: [].} =
  discard given.fetchAdd(1)

proc cmpInt(a, b: int): int =
  cmp(a, b)

suite "PageSeq":
  test "add grows past the mapped size and keeps the items":
    var x: PageSeq[int]
    for i in 0 ..< Big:
      x.add i
    check x.len == Big
    var same = true
    for i, v in x:
      if v != i:
        same = false
    check same

  test "a copy shares the buffer until one changes":
    var a = newPageSeq[int](Big)
    a[7] = 1
    var b = a
    check b.dataOf == a.dataOf
    b[7] = 2
    check b.dataOf != a.dataOf
    check a[7] == 1
    check b[7] == 2

  test "the last of the copies changes in place":
    var a = newPageSeq[int](10)
    var b = a
    a = PageSeq[int]()
    let p = b.dataOf
    b[0] = 5
    check b.dataOf == p

  test "a move leaves the source empty":
    var a = newPageSeq[int](10)
    let b = move a
    check b.len == 10
    check a.len == 0

  test "setLen zeroes the items it adds":
    var x = newPageSeqUninit[int](3)
    for i in 0 ..< 3:
      x[i] = 9
    x.setLen 1
    x.setLen Big
    check x[0] == 9
    check x[1] == 0
    check x[Big - 1] == 0

  test "a shared list grows or shrinks leaving the other copy alone":
    var a = newPageSeqUninit[int](Big)
    for i in 0 ..< Big:
      a[i] = 9
    var b = a
    b.setLen 2 * Big
    check b.dataOf != a.dataOf
    check b[Big - 1] == 9 and b[Big] == 0 and b[2 * Big - 1] == 0
    var c = a
    c.add 5
    check c.dataOf != a.dataOf
    check c[Big] == 5 and c[0] == 9
    var d = a
    d.setLen Big - 1
    check d.dataOf == a.dataOf
    check a.len == Big and a[Big - 1] == 9

  test "a shrunk shared list grows into a buffer of its own":
    var a = newPageSeq[int](10)
    var b = a
    b.setLen 5
    b.add 1
    check b.dataOf != a.dataOf
    check b.len == 6 and b[5] == 1 and a.len == 10
    check b.capacity >= b.len
    var c = a
    c.setLen 5
    c.setLen 8
    check c.dataOf != a.dataOf
    check c.len == 8 and c[7] == 0
    check c.capacity >= c.len

  test "sort orders a shared list in a copy of its own":
    let a = toPageSeq([3, 1, 2])
    var b = a
    b.sort(cmpInt)
    check @(b.toOpenArray) == @[1, 2, 3]
    check @(a.toOpenArray) == @[3, 1, 2]
    check @(b.toOpenArray(1, 2)) == @[2, 3]

  test "an index past the end is a defect":
    let x = newPageSeq[int](2)
    expect IndexDefect:
      discard x[2]

  test "a range past the end is a defect":
    let x = newPageSeq[int](2)
    expect IndexDefect:
      discard @(x.toOpenArray(1, 2))
    check x.toOpenArray(2, 1).len == 0
    expect IndexDefect:
      discard x.toOpenArray(2, 0).len

  when not defined(windows):
    test "a large buffer is not taken from the thread's heap":
      let before = getTotalMem()
      block:
        let x = newPageSeq[int](4 * Big)
        check x.len == 4 * Big
        check getTotalMem() - before < 1 shl 20
      check getTotalMem() - before < 1 shl 20

    test "a list of mappedLen items is mapped, one shorter is not":
      type Wide = array[64, byte] # Its size does not divide the mapped room
      var maps = pagesMapped()
      discard newPageSeqUninit[char](mappedLen(char))
      check pagesMapped() == maps + 1
      maps = pagesMapped()
      discard newPageSeqUninit[Wide](mappedLen(Wide))
      check pagesMapped() == maps + 1
      maps = pagesMapped()
      discard newPageSeqUninit[Wide](mappedLen(Wide) - 1)
      check pagesMapped() == maps

    test "with no hook a dropped buffer is unmapped at once":
      setPagesBackHook(nil)
      block:
        discard newPageSeq[int](Big)
      check pagesHeld() == 0

    test "a buffer given back serves the next list that fits, as the spare":
      setPagesBackHook(countGiven)
      given.store(0)
      var spare: PageBuffer
      block:
        var x = newPageSeqUninit[int](Big + 1, spare)
        var y = x # Shared: given back once, when both went
        x = PageSeq[int]()
        check given.load == 0
        y = PageSeq[int]()
      check given.load == 1
      check pagesHeld() == 1
      block:
        discard newPageSeq[int](Big div 2)
      settlePages(spare, keep = true)
      check pagesHeld() == 1 # The one that fits kept, the other unmapped
      # Too large for this one.
      let small = newPageSeqUninit[int](Big div 4, spare)
      check pagesHeld() == 1
      let maps = pagesMapped()
      let again = newPageSeqUninit[int](Big + Big div 8, spare)
      check pagesHeld() == 0
      check pagesMapped() == maps
      check again.len == Big + Big div 8
      check small.dataOf != again.dataOf
      settlePages(spare, keep = false)
      check pagesHeld() == 0
      setPagesBackHook(nil)

    test "a buffer not fitting the list last asked of the spare is not kept":
      setPagesBackHook(countGiven)
      var spare: PageBuffer
      block:
        discard newPageSeq[int](4 * Big)
        discard newPageSeq[int](Big div 2)
      # The list made in the spare is far smaller than the one and larger
      # than the other.
      let list = newPageSeqUninit[int](Big, spare)
      settlePages(spare, keep = true)
      check pagesHeld() == 0
      check list.len == Big
      setPagesBackHook(nil)

    test "a list takes a spare at most half again as large, kept as it shrinks a little":
      setPagesBackHook(countGiven)
      var spare: PageBuffer
      block:
        discard newPageSeqUninit[int](Big + Big div 2, spare) # 7 MiB
      settlePages(spare, keep = true)
      check pagesHeld() == 1
      var x = newPageSeqUninit[int](Big + Big div 8, spare) # 5 MiB
      check pagesHeld() == 0
      let p = x.dataOf
      x.setLen x.len - 1
      check x.dataOf == p
      block:
        discard newPageSeqUninit[int](2 * Big + Big div 4, spare) # 10 MiB
      settlePages(spare, keep = true)
      check pagesHeld() == 1
      let maps = pagesMapped()
      let y = newPageSeqUninit[int](Big + Big div 8, spare)
      check pagesMapped() == maps + 1
      check pagesHeld() == 1
      check y.len == Big + Big div 8
      settlePages(spare, keep = false)
      check pagesHeld() == 0
      setPagesBackHook(nil)

    test "shrinking a mapped list far moves it to a buffer that fits":
      var x = newPageSeq[int](4 * Big)
      x[1] = 1
      let p = cast[uint](x.dataOf)
      x.setLen 3 * Big
      check cast[uint](x.dataOf) == p
      x.setLen 10
      check cast[uint](x.dataOf) != p
      check x.len == 10 and x[1] == 1
      x.setLen 0
      check x.dataOf == nil

    test "shrinking a shared mapped list far keeps the buffer":
      let a = newPageSeq[int](4 * Big)
      var b = a
      b.setLen 10
      check b.dataOf == a.dataOf

    test "settling without keeping unmaps the spare and every buffer given back":
      setPagesBackHook(countGiven)
      var spare: PageBuffer
      block:
        discard newPageSeqUninit[int](Big, spare)
      settlePages(spare, keep = true)
      check pagesHeld() == 1
      block:
        discard newPageSeq[int](Big)
        discard newPageSeq[int](2 * Big)
      check pagesHeld() == 3
      settlePages(spare, keep = false)
      check pagesHeld() == 0
      setPagesBackHook(nil)

  test "another thread may drop a buffer, shared or not":
    proc drop(x: ptr PageSeq[int]) {.thread.} =
      `=destroy`(x[])
      `=wasMoved`(x[])

    var big = newPageSeq[int](Big)
    big[3] = 3
    var copy = big
    var small = newPageSeq[int](10)
    var t1, t2: Thread[ptr PageSeq[int]]
    createThread(t1, drop, copy.addr)
    createThread(t2, drop, small.addr)
    joinThreads(t1, t2)
    check copy.len == 0
    check small.len == 0
    check big[3] == 3
