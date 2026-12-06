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

import std/[unittest, os]

import ../src/moepkg/highlight
import ../src/moepkg/syntax/[tokenizer, dispatch, syntax_hyprland]

proc tokens(code: string): seq[(TokenClass, int)] =
  var g: GeneralTokenizer
  g.initGeneralTokenizer(code)
  while true:
    g.hyprlandNextToken()
    if g.kind == gtEof:
      break
    result.add (g.kind, g.length)

proc tokensFrom(code: string, start: int): seq[(TokenClass, int)] =
  ## Tokens from `start`, as a re-highlight that resumes at a line start sees.
  var g: GeneralTokenizer
  g.initGeneralTokenizer(code)
  g.pos = start
  while true:
    g.hyprlandNextToken()
    if g.kind == gtEof:
      break
    result.add (g.kind, g.length)

suite "syntax_hyprland - indented lines start over":
  const
    Listener =
      "listener {\n    timeout = 300\n    on-timeout = hyprctl dispatch dpms off\n}"
    General = "general {\n    lock_cmd = hyprlock\n    ignore_dbus_inhibit = false\n}"
    Animations = "animations {\n    enabled = true\n    bezier = b, 0, 1\n}"

  test "a command after a value":
    check tokens(Listener)[^3] == (gtIdentifier, 3)

  test "a value after a command":
    check tokens(General)[^3] == (gtBoolean, 5)

  test "a keyword after a value":
    check (gtKeyword, 6) in tokens(Animations)

  test "in a Markdown fenced block":
    # Markdown lexes the newline and the indent there, not this lexer.
    let code = "```hyprlang\n" & General & "\n" & Animations & "\n```\n"
    var
      g: GeneralTokenizer
      found: seq[(TokenClass, string)]
    g.initGeneralTokenizer(code)
    while true:
      g.getNextToken(langMarkdown)
      if g.kind == gtEof:
        break
      found.add (g.kind, code[g.start ..< g.start + g.length])
    check (gtBoolean, "false") in found
    check (gtKeyword, "bezier") in found
    check (gtIdentifier, "hyprlock") in found

  test "resuming at a line start gives the same tokens":
    for code in [Listener, General, Animations]:
      # A full pass lexes the newline and the indent as one token, so compare
      # what follows the indent.
      let
        all = tokens(code)
        rest = tokensFrom(code, code.find('\n') + 1)
      check rest[0] == (gtWhitespace, 4)
      check all[^(rest.len - 1) .. ^1] == rest[1 .. ^1]

suite "syntax_hyprland - comments":
  test "hash comment":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("# this is a comment")
    g.hyprlandNextToken()
    check g.kind == gtComment

suite "syntax_hyprland - escaped hash":
  test "## is not a comment":
    check tokens("color = ##ff2222 $USER") ==
      @[
        (gtIdentifier, 5),
        (gtWhitespace, 1),
        (gtOperator, 1),
        (gtWhitespace, 1),
        (gtEscapeSequence, 2),
        (gtIdentifier, 6),
        (gtWhitespace, 1),
        (gtSpecialVar, 5),
      ]

  test "a comment after ## still is one":
    check tokens("a = ## # c")[^1] == (gtComment, 3)

  test "a line of only hashes is a comment":
    check tokens("####") == @[(gtComment, 4)]

  test "a banner line is a comment":
    check tokens("### MONITORS ###") == @[(gtComment, 16)]

  test "## after leading blanks is a comment":
    check tokens("  ## note") == @[(gtWhitespace, 2), (gtComment, 7)]

  test "## after { is an escape, as hyprlang reads it":
    check tokens("a { ## b")[4] == (gtEscapeSequence, 2)

  test "## at the start of a later line is a comment":
    check tokens("a = b\n## note")[^1] == (gtComment, 7)

suite "syntax_hyprland - keywords":
  test "bind keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("bind")
    g.hyprlandNextToken()
    check g.kind == gtKeyword
    check g.length == 4

  test "exec-once keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("exec-once")
    g.hyprlandNextToken()
    check g.kind == gtKeyword
    check g.length == 9

  test "monitor keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("monitor")
    g.hyprlandNextToken()
    check g.kind == gtKeyword
    check g.length == 7

  test "source keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("source")
    g.hyprlandNextToken()
    check g.kind == gtKeyword
    check g.length == 6

  test "windowrulev2 keyword":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("windowrulev2")
    g.hyprlandNextToken()
    check g.kind == gtKeyword
    check g.length == 12

suite "syntax_hyprland - hyprpaper keywords":
  test "preload and wallpaper":
    check tokens("preload")[0] == (gtKeyword, 7)
    check tokens("wallpaper")[0] == (gtKeyword, 9)

suite "syntax_hyprland - keywords only as the key":
  test "after leading blanks":
    check tokens("  bind = a")[1] == (gtKeyword, 4)

  test "not in a path":
    check tokens("path = ~/Pictures/wallpaper.png")[7] == (gtIdentifier, 9)

  test "not in a command":
    check tokens("exec-once = swww img ~/wallpaper.jpg")[9] == (gtIdentifier, 9)

  test "a dispatcher in a bind":
    check tokens("bind = SUPER, R, submap, resize")[10] == (gtKeyword, 6)

  test "a rule name in a value":
    check tokens("windowrule = workspace 2")[4] == (gtKeyword, 9)

  test "not in a field after the dispatcher":
    check tokens("bind = SUPER, X, exec, a, workspace")[^1] == (gtIdentifier, 9)

  test "not in a bindd description":
    let t = tokens("bindd = SUPER, 1, workspace one, workspace, 1")
    check t[10] == (gtIdentifier, 9)
    check t[15] == (gtKeyword, 9)

  test "any bind flags and exec variant as the key":
    for key in ["bindle", "bindn", "bindlr", "exec-shutdown", "execr", "execr-once"]:
      check tokens(key & " = a")[0] == (gtKeyword, key.len)

  test "the binds category is a table":
    check tokens("binds {")[0] == (gtTable, 5)

  test "not after another word":
    check tokens("a bind")[2] == (gtIdentifier, 4)

suite "syntax_hyprland - booleans":
  test "true":
    check tokens("x = true")[^1] == (gtBoolean, 4)

  test "false":
    check tokens("x = false")[^1] == (gtBoolean, 5)

  test "yes":
    check tokens("x = yes")[^1] == (gtBoolean, 3)

  test "no":
    check tokens("x = no")[^1] == (gtBoolean, 2)

  test "on":
    check tokens("x = on")[^1] == (gtBoolean, 2)

  test "off":
    check tokens("x = off")[^1] == (gtBoolean, 3)

  test "right after = with no blank":
    check tokens("x=on")[^1] == (gtBoolean, 2)

  test "a word later in a value is not a boolean":
    check tokens("on-timeout = hyprctl dispatch dpms off")[^1] == (gtIdentifier, 3)

  test "after the rule name in a windowrule":
    check tokens("windowrule = float on, match:class kitty")[6] == (gtBoolean, 2)

  test "after a colon with no blank":
    check tokens("windowrule = match:xwayland true")[^1] == (gtBoolean, 4)

  test "not in a label":
    check tokens("text = Hello, yes I am here")[7] == (gtIdentifier, 3)

  test "not in a bind":
    check tokens("bind = SUPER, X, exec, true")[^1] == (gtIdentifier, 4)

  test "a binds: option is not a bind":
    check tokens("binds:allow_workspace_cycles = true")[^1] == (gtBoolean, 4)

  test "not in a path":
    check tokens("path = ~/Pictures/no/bg.png")[7] == (gtIdentifier, 2)
    check tokens("preload = ~/on.png")[5] == (gtIdentifier, 2)

  test "not in a plugin or permission path":
    check tokens("plugin = ~/plugins/on/bars.so")[7] == (gtIdentifier, 2)
    check tokens("permission = /usr/bin/yes, screencopy, allow")[7] == (gtIdentifier, 3)

  test "not in envd or a keyboard layout":
    check tokens("envd = MY_FLAG,off")[^1] == (gtIdentifier, 3)
    check tokens("kb_layout = us,no")[^1] == (gtIdentifier, 2)
    check tokens("input:kb_layout = no")[^1] == (gtIdentifier, 2)

  test "not in a label key ending in message":
    check tokens("fingerprint:present_message = Scanning, hold on")[^1] ==
      (gtIdentifier, 2)

  test "not in a label key ending in text":
    check tokens("placeholder_text = Say yes")[^1] == (gtIdentifier, 3)

  test "not in a variable's value":
    check tokens("$dpmsoff = hyprctl dispatch dpms off")[^1] == (gtIdentifier, 3)

  test "the next line starts over":
    check tokens("exec = a\nx = on")[^1] == (gtBoolean, 2)

  test "not in a hypridle command":
    check tokens("lock_cmd = hyprlock --on")[^1] == (gtIdentifier, 2)

  test "after a colon in a rule argument":
    var booleans = 0
    for t in tokens("workspace = 3, persistent:true, default: true"):
      if t[0] == gtBoolean:
        inc booleans
    check booleans == 2

  test "after a comma":
    check tokens("windowrule = float, on")[^1] == (gtBoolean, 2)

  test "a word at the start of a line is not a boolean":
    check tokens("on")[0] == (gtIdentifier, 2)

suite "syntax_hyprland - variables":
  test "variable reference":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("$terminal")
    g.hyprlandNextToken()
    check g.kind == gtSpecialVar
    check g.length == 9

  test "dollar sign alone":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("$ ")
    g.hyprlandNextToken()
    check g.kind == gtSpecialVar
    check g.length == 1

suite "syntax_hyprland - numbers":
  test "decimal number":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("42")
    g.hyprlandNextToken()
    check g.kind == gtDecNumber
    check g.length == 2

  test "float number":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("1.5")
    g.hyprlandNextToken()
    check g.kind == gtFloatNumber
    check g.length == 3

  test "zero-prefixed decimal number":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("042")
    g.hyprlandNextToken()
    check g.kind == gtDecNumber
    check g.length == 3

  test "hex number":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("0xDEADBEEF")
    g.hyprlandNextToken()
    check g.kind == gtHexNumber
    check g.length == 10

suite "syntax_hyprland - strings":
  test "double quoted string":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("\"hello world\"")
    g.hyprlandNextToken()
    check g.kind == gtStringLit
    check g.length == 13

suite "syntax_hyprland - strings with escape sequences":
  test "string with escape sequence":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("\"hello\\nworld\"")
    # First token: "hello
    g.hyprlandNextToken()
    check g.kind == gtStringLit
    check g.length == 6
    # Second token: \n (escape sequence)
    g.hyprlandNextToken()
    check g.kind == gtEscapeSequence
    check g.length == 2
    # Third token: world"
    g.hyprlandNextToken()
    check g.kind == gtStringLit
    check g.length == 6

suite "syntax_hyprland - string cut off after an escape":
  test "at the end of the input":
    check tokens("\"a\\n") == @[(gtStringLit, 2), (gtEscapeSequence, 2)]

  test "at the end of the line":
    check tokens("\"a\\n\nb") ==
      @[(gtStringLit, 2), (gtEscapeSequence, 2), (gtWhitespace, 1), (gtIdentifier, 1)]

  test "a backslash at the end of the line leaves the newline alone":
    check tokens("\"a\\\nb") ==
      @[(gtStringLit, 2), (gtEscapeSequence, 1), (gtWhitespace, 1), (gtIdentifier, 1)]

  test "a backslash before CRLF leaves the line ending alone":
    check tokens("\"a\\\r\nb") ==
      @[(gtStringLit, 2), (gtEscapeSequence, 1), (gtWhitespace, 2), (gtIdentifier, 1)]

  test "a backslash at the end of the input":
    check tokens("\"a\\") == @[(gtStringLit, 2), (gtEscapeSequence, 1)]

  test "text between two escapes stays string":
    check tokens("\"a\\tb\\tc\"") ==
      @[
        (gtStringLit, 2),
        (gtEscapeSequence, 2),
        (gtStringLit, 1),
        (gtEscapeSequence, 2),
        (gtStringLit, 2),
      ]

suite "syntax_hyprland - section names":
  test "section followed by brace":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("general {")
    g.hyprlandNextToken()
    check g.kind == gtTable
    check g.length == 7

  test "identifier not followed by brace":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("gaps_in")
    g.hyprlandNextToken()
    check g.kind == gtIdentifier
    check g.length == 7

suite "syntax_hyprland - punctuation and operators":
  test "equals operator":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("=")
    g.hyprlandNextToken()
    check g.kind == gtOperator
    check g.length == 1

  test "open brace":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("{")
    g.hyprlandNextToken()
    check g.kind == gtPunctuation
    check g.length == 1

  test "close brace":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("}")
    g.hyprlandNextToken()
    check g.kind == gtPunctuation
    check g.length == 1

  test "comma":
    var g: GeneralTokenizer
    g.initGeneralTokenizer(",")
    g.hyprlandNextToken()
    check g.kind == gtPunctuation
    check g.length == 1

suite "syntax_hyprland - whitespace":
  test "spaces":
    var g: GeneralTokenizer
    g.initGeneralTokenizer("   ")
    g.hyprlandNextToken()
    check g.kind == gtWhitespace
    check g.length == 3

suite "syntax_hyprland - detectLanguage":
  test "hyprland.conf":
    check detectLanguage("hyprland.conf") == langHyprland

  test ".hl extension":
    check detectLanguage("colors.hl") == langHyprland

  test "path with hyprland.conf":
    check detectLanguage("/home/user/.config/hypr/hyprland.conf") == langHyprland

  test "hyprlang names the language":
    check getSourceLanguage("hyprlang") == langHyprland

  test "configs of the other Hyprlang tools":
    for name in [
      "hyprlock.conf", "hypridle.conf", "hyprpaper.conf", "hyprsunset.conf",
      "hyprlauncher.conf", "hyprtoolkit.conf", "hyprqt6engine.conf", "xdph.conf",
    ]:
      check detectLanguage(name) == langHyprland
      check detectLanguage("/home/user/.config/hypr/" & name) == langHyprland

  test "application-style.conf only under hypr/":
    check detectLanguage("/home/user/.config/hypr/application-style.conf") ==
      langHyprland
    check detectLanguage("/home/user/application-style.conf") != langHyprland

  test "application-style.conf by a relative path":
    let dir = getTempDir() / "moe_hyprlang_test" / "hypr"
    createDir(dir)
    defer:
      removeDir(dir.parentDir)
    let prev = getCurrentDir()
    setCurrentDir(dir)
    defer:
      setCurrentDir(prev)
    check detectLanguage("application-style.conf") == langHyprland
    check detectLanguage("./application-style.conf") == langHyprland
