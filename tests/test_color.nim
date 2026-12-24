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

import std/[unittest, options]
when not defined(moe.embedded):
  import std/os

import pkg/celina

import ../src/moepkg/color {.all.}

suite "color - Rgb type":
  test "isTermDefaultColor with terminal default":
    check TerminalDefaultRgb.isTermDefaultColor

  test "isTermDefaultColor with regular color":
    let color = Rgb(red: 255, green: 128, blue: 0)
    check not color.isTermDefaultColor

suite "color - hexToRgb":
  test "parse with # prefix":
    let result = hexToRgb("#ff0000")
    check result.isOk
    check result.get.red == 255
    check result.get.green == 0
    check result.get.blue == 0

  test "parse without # prefix":
    let result = hexToRgb("00ff00")
    check result.isOk
    check result.get.red == 0
    check result.get.green == 255
    check result.get.blue == 0

  test "parse blue":
    let result = hexToRgb("#0000ff")
    check result.isOk
    check result.get.red == 0
    check result.get.green == 0
    check result.get.blue == 255

  test "parse mixed color":
    let result = hexToRgb("#1a2b3c")
    check result.isOk
    check result.get.red == 0x1a
    check result.get.green == 0x2b
    check result.get.blue == 0x3c

  test "parse white":
    let result = hexToRgb("#ffffff")
    check result.isOk
    check result.get.red == 255
    check result.get.green == 255
    check result.get.blue == 255

  test "parse black":
    let result = hexToRgb("#000000")
    check result.isOk
    check result.get.red == 0
    check result.get.green == 0
    check result.get.blue == 0

  test "invalid length":
    let result = hexToRgb("#fff")
    check result.isErr

  test "invalid characters":
    let result = hexToRgb("#gggggg")
    check result.isErr

  test "underscores and 0x prefixes are not hex digits":
    check hexToRgb("face_1").isErr
    check hexToRgb("#fa_e01").isErr
    check hexToRgb("0x0x0x").isErr

  test "empty string":
    let result = hexToRgb("")
    check result.isErr

  test "6-char string with # prefix is rejected without crashing":
    # "#" + 5 hex chars is 6 long; the prefixed branch must not slice past the end
    check hexToRgb("#abcde").isErr

  test "leading double # is rejected without crashing":
    check hexToRgb("##abcd").isErr

suite "color - parseThemeColor":
  test "parse termDefault":
    let result = parseThemeColor("termDefault")
    check result.isOk
    check result.get == TerminalDefaultRgb

  test "parse hex color with prefix":
    let result = parseThemeColor("#ff5500")
    check result.isOk
    check result.get.red == 255
    check result.get.green == 0x55
    check result.get.blue == 0

  test "parse hex color without prefix":
    let result = parseThemeColor("aabbcc")
    check result.isOk
    check result.get.red == 0xaa
    check result.get.green == 0xbb
    check result.get.blue == 0xcc

suite "color - toHex":
  test "convert red to hex":
    let color = Rgb(red: 255, green: 0, blue: 0)
    let result = color.toHex()
    check result.isSome
    check result.get == "#ff0000"

  test "convert green to hex":
    let color = Rgb(red: 0, green: 255, blue: 0)
    let result = color.toHex()
    check result.isSome
    check result.get == "#00ff00"

  test "convert blue to hex":
    let color = Rgb(red: 0, green: 0, blue: 255)
    let result = color.toHex()
    check result.isSome
    check result.get == "#0000ff"

  test "convert without prefix":
    let color = Rgb(red: 171, green: 205, blue: 239)
    let result = color.toHex(withPrefix = false)
    check result.isSome
    check result.get == "abcdef"

  test "terminal default returns none":
    let result = TerminalDefaultRgb.toHex()
    check result.isNone

suite "color - isHexColor":
  test "valid with prefix":
    check isHexColor("#ff0000")
    check isHexColor("#000000")
    check isHexColor("#ffffff")
    check isHexColor("#1a2b3c")

  test "valid without prefix":
    check isHexColor("ff0000", withPrefix = false)
    check isHexColor("abcdef", withPrefix = false)

  test "invalid format":
    check not isHexColor("#fff")
    check not isHexColor("fff")
    check not isHexColor("#gggggg")
    check not isHexColor("")
    check not isHexColor("ff0000", withPrefix = true)

suite "color - rgb helper":
  test "create from hex string":
    let c = color.rgb("#ff8800")
    check c.red == 255
    check c.green == 0x88
    check c.blue == 0

suite "color - inverseColor":
  test "inverse of black is white":
    let black = Rgb(red: 0, green: 0, blue: 0)
    let inv = inverseColor(black)
    check inv.red == 255
    check inv.green == 255
    check inv.blue == 255

  test "inverse of white is black":
    let white = Rgb(red: 255, green: 255, blue: 255)
    let inv = inverseColor(white)
    check inv.red == 0
    check inv.green == 0
    check inv.blue == 0

  test "inverse of red is cyan":
    let red = Rgb(red: 255, green: 0, blue: 0)
    let inv = inverseColor(red)
    check inv.red == 0
    check inv.green == 255
    check inv.blue == 255

  test "inverse of terminal default is terminal default":
    let inv = inverseColor(TerminalDefaultRgb)
    check inv == TerminalDefaultRgb

suite "color - rgbTo8Color":
  test "black":
    check rgbTo8Color(0, 0, 0) == 0'u8

  test "red":
    check rgbTo8Color(255, 0, 0) == 1'u8

  test "green":
    check rgbTo8Color(0, 255, 0) == 2'u8

  test "yellow":
    check rgbTo8Color(255, 255, 0) == 3'u8

  test "blue":
    check rgbTo8Color(0, 0, 255) == 4'u8

  test "magenta":
    check rgbTo8Color(255, 0, 255) == 5'u8

  test "cyan":
    check rgbTo8Color(0, 255, 255) == 6'u8

  test "white":
    check rgbTo8Color(255, 255, 255) == 7'u8

  test "threshold boundary - below":
    # Below threshold (128), should be black
    check rgbTo8Color(127, 127, 127) == 0'u8

  test "threshold boundary - at threshold":
    # At threshold (128), should be white
    check rgbTo8Color(128, 128, 128) == 7'u8

suite "color - rgbTo16Color":
  test "pure black":
    check rgbTo16Color(0, 0, 0) == 0'u8

  test "bright white":
    check rgbTo16Color(255, 255, 255) == 15'u8

  test "dark gray (grayscale)":
    check rgbTo16Color(100, 100, 100) == 8'u8

  test "light gray (grayscale)":
    check rgbTo16Color(170, 170, 170) == 7'u8

  test "bright red":
    check rgbTo16Color(255, 0, 0) == 9'u8

  test "bright green":
    check rgbTo16Color(0, 255, 0) == 10'u8

  test "bright blue":
    check rgbTo16Color(0, 0, 255) == 12'u8

  test "dark red":
    check rgbTo16Color(150, 0, 0) == 1'u8

  test "dark green":
    check rgbTo16Color(0, 150, 0) == 2'u8

  test "dark blue":
    check rgbTo16Color(0, 0, 150) == 4'u8

suite "color - rgbTo256Color":
  test "pure black":
    check rgbTo256Color(0, 0, 0) == 16'u8

  test "pure white":
    check rgbTo256Color(255, 255, 255) == 231'u8

  test "grayscale mid":
    # #808080 is gray ramp index 244.
    check rgbTo256Color(128, 128, 128) == 244'u8

  test "grayscale boundary near white does not overflow":
    # Regression: r=248 previously produced uint8(256) which either raised
    # RangeDefect or wrapped to index 0 (black).
    check rgbTo256Color(248, 248, 248) == 231'u8
    check rgbTo256Color(247, 247, 247) == 231'u8
    check rgbTo256Color(240, 240, 240) == 255'u8

  test "pure red":
    # Cube level (5, 0, 0): 16 + 36*5 = 196
    check rgbTo256Color(255, 0, 0) == 196'u8

  test "pure green":
    # Cube level (0, 5, 0): 16 + 6*5 = 46
    check rgbTo256Color(0, 255, 0) == 46'u8

  test "pure blue":
    # Cube level (0, 0, 5): 16 + 5 = 21
    check rgbTo256Color(0, 0, 255) == 21'u8

  test "out-of-range channels do not crash":
    check rgbTo256Color(0, 0, 300) == 21'u8
    check rgbTo256Color(1000, 1000, 1000) == 231'u8
    check rgbTo256Color(32767, 32767, 32767) == 231'u8
    check rgbTo256Color(-5, -5, -5) == 16'u8

  test "a cube color maps to itself":
    # #5f87af
    check rgbTo256Color(95, 135, 175) == 67'u8

  test "a channel takes the nearest cube level, not a sixth of 256":
    # #800000 is nearest to #870000 (88), not #5f0000 (52).
    check rgbTo256Color(128, 0, 0) == 88'u8

  test "a dark tinted gray takes the gray ramp":
    # One Dark's #21252b went to #00005f (17), a navy.
    check rgbTo256Color(0x21, 0x25, 0x2b) == 235'u8
    # #282c34 went to #005f5f (23), a teal.
    check rgbTo256Color(0x28, 0x2c, 0x34) == 236'u8

  test "every color takes the nearest of 16-255":
    const Levels = [0, 95, 135, 175, 215, 255]
    proc channels(i: int): (int, int, int) =
      if i >= 232:
        let v = 8 + (i - 232) * 10
        (v, v, v)
      else:
        let k = i - 16
        (Levels[k div 36], Levels[(k div 6) mod 6], Levels[k mod 6])

    proc distance(i, r, g, b: int): int =
      let (x, y, z) = channels(i)
      (x - r) * (x - r) + (y - g) * (y - g) + (z - b) * (z - b)

    var wrong: seq[(int, int, int)]
    for r in countup(0, 255, 3):
      for g in countup(0, 255, 5):
        for b in countup(0, 255, 7):
          var best = high(int)
          for i in 16 .. 255:
            best = min(best, distance(i, r, g, b))
          let got = rgbTo256Color(r.int16, g.int16, b.int16).int
          if got notin 16 .. 255 or distance(got, r, g, b) != best:
            wrong.add (r, g, b)
    check wrong.len == 0

suite "color - toColorValue":
  setup:
    let originalMode = globalColorMode

  teardown:
    globalColorMode = originalMode

  test "terminal default color":
    let cv = TerminalDefaultRgb.toColorValue
    check cv.kind == Default

  test "cmkNone mode returns default":
    globalColorMode = cmkNone
    let color = Rgb(red: 255, green: 0, blue: 0)
    let cv = color.toColorValue
    check cv.kind == Default

  test "cmk8color mode returns indexed":
    globalColorMode = cmk8color
    let color = Rgb(red: 255, green: 0, blue: 0)
    let cv = color.toColorValue
    check cv.kind == Indexed256
    check cv.indexed256 == 1'u8

  test "cmk16color mode returns indexed":
    globalColorMode = cmk16color
    let color = Rgb(red: 255, green: 0, blue: 0)
    let cv = color.toColorValue
    check cv.kind == Indexed256
    check cv.indexed256 == 9'u8

  test "cmk256color mode returns indexed":
    globalColorMode = cmk256color
    let color = Rgb(red: 255, green: 0, blue: 0)
    let cv = color.toColorValue
    check cv.kind == Indexed256
    check cv.indexed256 == 196'u8

  test "cmk24bit mode returns rgb":
    globalColorMode = cmk24bit
    let color = Rgb(red: 100, green: 150, blue: 200)
    let cv = color.toColorValue
    check cv.kind == ColorKind.Rgb
    check cv.rgb.r == 100
    check cv.rgb.g == 150
    check cv.rgb.b == 200

suite "color - toStyle":
  test "basic conversion":
    let colorPair = ColorPair(
      foreground: ThemeColor(rgb: Rgb(red: 255, green: 255, blue: 255)),
      background: ThemeColor(rgb: Rgb(red: 0, green: 0, blue: 0)),
    )
    let style = colorPair.toStyle
    check style.modifiers == {}

  test "conversion with modifiers":
    let colorPair = ColorPair(
      foreground: ThemeColor(rgb: Rgb(red: 255, green: 0, blue: 0)),
      background: ThemeColor(rgb: TerminalDefaultRgb),
    )
    let style = colorPair.toStyle({Bold, Underline})
    check Bold in style.modifiers
    check Underline in style.modifiers

  test "italic is added to the style":
    let colorPair = ColorPair(
      foreground: ThemeColor(rgb: Rgb(red: 255, green: 255, blue: 255)),
      background: ThemeColor(rgb: Rgb(red: 0, green: 0, blue: 0)),
      italic: true,
    )
    check colorPair.toStyle.modifiers == {Italic}

  test "italic joins the modifiers passed in":
    let colorPair = ColorPair(
      foreground: ThemeColor(rgb: Rgb(red: 255, green: 0, blue: 0)),
      background: ThemeColor(rgb: TerminalDefaultRgb),
      italic: true,
    )
    let style = colorPair.toStyle({Bold, Underline})
    check style.modifiers == {Bold, Underline, Italic}

  test "bold is added to the style, with italic":
    let colorPair = ColorPair(
      foreground: ThemeColor(rgb: Rgb(red: 255, green: 255, blue: 255)),
      background: ThemeColor(rgb: Rgb(red: 0, green: 0, blue: 0)),
      bold: true,
    )
    check colorPair.toStyle.modifiers == {Bold}
    check colorPair.toStyle({Underline}).modifiers == {Bold, Underline}
    var both = colorPair
    both.italic = true
    check both.toStyle.modifiers == {Bold, Italic}

suite "color - theme colors":
  test "setThemeColors and getThemeColor":
    var colors: ThemeColors
    colors[EditorColorPairIndex.default] = ColorPair(
      foreground: ThemeColor(rgb: Rgb(red: 200, green: 200, blue: 200)),
      background: ThemeColor(rgb: Rgb(red: 30, green: 30, blue: 30)),
    )
    setThemeColors(colors)

    let retrieved = getThemeColor(EditorColorPairIndex.default)
    check retrieved.foreground.rgb.red == 200
    check retrieved.background.rgb.red == 30

  test "getThemeStyle adds the pair's italic to the modifiers":
    let saved = themeColors
    var colors: ThemeColors
    colors[EditorColorPairIndex.comment] = ColorPair(
      foreground: ThemeColor(rgb: Rgb(red: 100, green: 100, blue: 100)),
      background: ThemeColor(rgb: Rgb(red: 0, green: 0, blue: 0)),
      italic: true,
    )
    setThemeColors(colors)
    defer:
      setThemeColors(saved)

    let style = getThemeStyle(EditorColorPairIndex.comment, {Bold})
    check style.modifiers == {Bold, Italic}
    check getThemeStyle(EditorColorPairIndex.comment).modifiers == {Italic}

when not defined(moe.embedded):
  suite "color - colorModeRank":
    test "ranking order":
      check colorModeRank(cmkNone) == -1
      check colorModeRank(cmk8color) == 0
      check colorModeRank(cmk16color) == 1
      check colorModeRank(cmk256color) == 2
      check colorModeRank(cmk24bit) == 3

  suite "color - detectTerminalColorCapability":
    const Vars = ["TERM", "COLORTERM", "TERMINFO", "TERMINFO_DIRS", "HOME", "NO_COLOR"]
    var
      savedVars: seq[(string, bool, string)]
      savedCapability: Option[ColorModeKind]

    setup:
      savedCapability = cachedTerminalCapability
      savedVars = @[]
      for name in Vars:
        savedVars.add (name, existsEnv(name), getEnv(name))
        delEnv(name)
      cachedTerminalCapability = none(ColorModeKind)

    teardown:
      cachedTerminalCapability = savedCapability
      for (name, existed, value) in savedVars:
        if existed:
          putEnv(name, value)
        else:
          delEnv(name)

    test "every celina level has its mode":
      check toColorModeKind(NoColor) == cmk8color
      check toColorModeKind(Color8) == cmk8color
      check toColorModeKind(Color16) == cmk16color
      check toColorModeKind(Color256) == cmk256color
      check toColorModeKind(TrueColor) == cmk24bit

    test "modern terminals without COLORTERM have 256 colors":
      for term in ["xterm-kitty", "alacritty", "foot"]:
        checkpoint term
        putEnv("TERM", term)
        cachedTerminalCapability = none(ColorModeKind)
        check detectTerminalColorCapability() == cmk256color

    test "COLORTERM gives 24bit":
      putEnv("TERM", "xterm-256color")
      putEnv("COLORTERM", "truecolor")
      check detectTerminalColorCapability() == cmk24bit

    test "a terminal without color still gets 8 colors":
      for term in ["dumb", "vt100", "vt220", ""]:
        checkpoint term
        putEnv("TERM", term)
        cachedTerminalCapability = none(ColorModeKind)
        check detectTerminalColorCapability() == cmk8color
        check applyColorModeFallback(cmk24bit) == cmk8color
        check applyColorModeFallback(cmkNone) == cmkNone

    test "a terminal without color wins over COLORTERM":
      putEnv("TERM", "vt100")
      putEnv("COLORTERM", "truecolor")
      check detectTerminalColorCapability() == cmk8color

    test "NO_COLOR is ignored":
      putEnv("TERM", "xterm-256color")
      putEnv("NO_COLOR", "1")
      check detectTerminalColorCapability() == cmk256color

    test "the result is cached":
      putEnv("TERM", "xterm-256color")
      check detectTerminalColorCapability() == cmk256color
      putEnv("TERM", "dumb")
      check detectTerminalColorCapability() == cmk256color

suite "color - applyColorModeFallback":
  test "cmkNone always returns cmkNone":
    check applyColorModeFallback(cmkNone) == cmkNone

  when defined(moe.embedded):
    test "embedded frontends retain the requested color precision":
      check applyColorModeFallback(cmk8color) == cmk8color
      check applyColorModeFallback(cmk16color) == cmk16color
      check applyColorModeFallback(cmk256color) == cmk256color
      check applyColorModeFallback(cmk24bit) == cmk24bit
