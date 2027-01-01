#=====================================================
#Nim -- a Compiler for Nim. https://nim-lang.org/
#
#Copyright (C) 2006-2020 Andreas Rumpf. All rights reserved.
#
#Permission is hereby granted, free of charge, to any person obtaining a copy
#of this software and associated documentation files (the "Software"), to deal
#in the Software without restriction, including without limitation the rights
#to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
#copies of the Software, and to permit persons to whom the Software is
#furnished to do so, subject to the following conditions:
#
#The above copyright notice and this permission notice shall be included in
#all copies or substantial portions of the Software.
#
#THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
#IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
#FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
#AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
#LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
#OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
#THE SOFTWARE.
#
#[ MIT license: http://www.opensource.org/licenses/mit-license.php ]#
#
#
#            Nim's Runtime Library
#        (c) Copyright 2012 Andreas Rumpf
#
#    See the file "copying.txt", included in this
#    distribution, for details about the copyright.
#

## Source highlighter for programming or markup languages.
## Currently only few languages are supported, other languages may be added.
## The interface supports one language nested in another.
##
## **Note:** ``getNextToken`` lives in ``dispatch``, which imports every lexer
##
## You can use this to build your own syntax highlighting, check this example:
##
## .. code::nim
##   let code = """for x in $int.high: echo x.ord mod 2 == 0"""
##   var toknizr: GeneralTokenizer
##   initGeneralTokenizer(toknizr, code)
##   while true:
##     getNextToken(toknizr, langNim)
##     case toknizr.kind
##     of gtEof: break  # End Of File (or string)
##     of gtWhitespace:
##       echo gtWhitespace # Maybe you want "visible" whitespaces?.
##       echo substr(code, toknizr.start, toknizr.length + toknizr.start - 1)
##     of gtOperator:
##       echo gtOperator # Maybe you want Operators to use a specific color?.
##       echo substr(code, toknizr.start, toknizr.length + toknizr.start - 1)
##     # of gtSomeSymbol: syntaxHighlight("Comic Sans", "bold", "99px", "pink")
##     else:
##       echo toknizr.kind # All the kinds of tokens can be processed here.
##       echo substr(code, toknizr.start, toknizr.length + toknizr.start - 1)
##
## The proc ``getSourceLanguage`` can get the language ``enum`` from a string:
##
## .. code::nim
##   for l in ["C", "c++", "jAvA", "Nim", "c#"]: echo getSourceLanguage(l)
##

import std/[strutils, algorithm]

type
  TokenClass* = enum
    gtEof
    gtNone
    gtWhitespace
    gtDecNumber
    gtBinNumber
    gtHexNumber
    gtOctNumber
    gtFloatNumber
    gtIdentifier
    gtKeyword
    gtStringLit
    gtLongStringLit
    gtCharLit
    gtEscapeSequence # escape sequence like \xff
    gtOperator
    gtPunctuation
    gtComment
    gtLongComment
    gtDocComment
    gtDocLongComment
    gtRegularExpression
    gtTagStart
    gtTagEnd
    gtKey
    gtValue
    gtRawData
    gtCData
    gtAssembler
    gtPreprocessor
    gtDirective
    gtCommand
    gtRule
    gtHyperlink
    gtLabel
    gtReference
    gtOther
    gtBoolean
    gtSpecialVar
    gtBuiltin
    gtFunctionName
    gtTypeName
    gtBuiltinType
    gtPragma
    gtTable
    gtDate
    gtLogError
    gtLogWarning
    gtLogInfo
    gtLogUuid
    # Markdown only, so their colors don't reach code block bodies.
    gtHeading
    gtInlineCode
    gtCodeFence
    gtListMarker
    gtFrontmatter

  JsNameRole* = enum ## What a `:` right after a name would make of it.
    nrOther ## A variable with a type, a key and the like, or no name at all.
    nrLabel
    nrUnsure ## Nothing shows it.

  JsPrev* = enum
    ## The last JS/TS token that is not blank or a comment. It tells what a
    ## name or a `{` that follows means, also across lines.
    jpStart ## Start of input
    jpValue ## Name, number, string, template literal or JSX element
    jpKeyword ## Keyword, kept in `prevWord`
    jpMember
      ## What starts a member of an object, a class or a type literal: its
      ## name, also a string or one in `[...]`, or a modifier such as `get`,
      ## kept in `prevWord`
    jpDot ## `.` or `?.`
    jpQuestion ## `?` of a ternary
    jpColon ## `:` of a ternary, an object literal's member or a type annotation
    jpLabelColon ## `:` ending a `case`, `default` or statement label
    jpUnsureColon ## The `:` after a name that nothing shows the role of
    jpComma
    jpSemicolon
    jpArrow
    jpOperator ## Any other operator, including `...` and `${`
    jpOpenParen
    jpCloseParen
    jpOpenBracket
    jpCloseBracket
    jpOpenBrace
    jpCloseBrace
    jpCloseAngle ## `>` or `>>`, closing generics, also Flow's, before a body
    jpTagStart ## `<` of a JSX opening tag, whose name comes next
    jpJsxBrace ## JSX right before the `{` of an expression container

  CssTagStep* = enum
    ## How far the tokens before a template are into a tag whose template is
    ## CSS: a root (`css`, `keyframes`, `styled`, ...) and then any chain of
    ## `.name`, `(...)` and TypeScript type arguments.
    ctNone
    ctStyled ## After `styled`, which needs something more to be a tag
    ctTag ## A tag, which may take more of the chain
    ctDot ## After a `.` in the chain
    ctTypeArgs ## Inside type arguments of the chain, waiting for their `>`

  JsLikeState* = object ## Shared JS/TS/JSX/TSX tokenizer state.
    braceDepthStack*: seq[int]
    cssOuter*: seq[CssState]
      ## `lang.css` of the CSS templates an open CSS template is nested in,
      ## innermost last; one per `c` in `templateKinds`.
    templateKinds*: string
      ## Open template literals, innermost last: `s` a plain one, `m` a plain
      ## one in an HTML comment, `c` one read as CSS, `p` one that would be
      ## read as CSS, lexed as plain text by a lookahead (`cssPrescan`).
    cssTagAt*: int ## `braces.len` where the tag's type arguments started
    cssTagParens*: seq[int]
      ## `braces.len` outside each `(` of a chain that waits for its `)`,
      ## innermost last. A chain goes on past its `)`.
    cssTagAngles*: int ## Open `<` of the tag's type arguments
    cssTag*: CssTagStep
    prevWord*: string
      ## The keyword when `prev` is `jpKeyword`, or a modifier such as `get`
      ## when it is `jpMember` or `jpValue`; empty otherwise.
    braces*: string
      ## Open brackets, innermost last. For `{`, what it holds: `b`
      ## statements, `o` object literal members, `y` type literal members,
      ## `c` class or interface members, `u` enum members, `s` a switch body, `e` an
      ## expression (a JSX container or a template `${`), `i` what nothing
      ## shows, read as statements. Then `(`, `[`,
      ## `N` for a `[` around the name of a member, `p` for a `(` known to
      ## hold the parameters of a function, `v` for one right after the `?` of
      ## a ternary, which may, `?` for a ternary waiting for its `:`, and `q`
      ## for one whose `:` may have been that of a return type after a `v`.
      ## JSX: `<` an opening tag, `>` the children of an element, `/` a closing
      ## tag, and `"` or `'` an attribute value going on to the next line.
      ## Types, of TypeScript and of Flow in JavaScript: `T` a type with no
      ## bracket around it (after the `:` of an annotation, the `=` of a type alias, `as` or `satisfies`), `H`
      ## the head of a type alias up to its `=`, `X` a type after `extends`,
      ## which a `?` makes a conditional type, `Q` a conditional type waiting
      ## for its `:`, and the brackets of a type: `A` `<` after a name, `a` `<`
      ## where a value or a type starts (a type assertion or the type parameters
      ## of an arrow function or a function type), `P` `(` that may be the
      ## parameters of a function type, `G` `(` that only groups a type, and `K`
      ## `[`. Heads, each ended by its `{`: `C` of a class or an interface, `E`
      ## of an enum, `S` of a switch, `F` of a function up to its parameters, `R`
      ## after them, where a return type or the body comes. `L` a `case` or
      ## `default` waiting for its `:`.
    prev*: JsPrev
    prevClosed*: char
      ## What the `)` or `>` closed when `prev` is `jpCloseParen` or
      ## `jpCloseAngle`; '\0' for a `>` that compares
    prevRole*: JsNameRole
    commentDepth*: int
    docBlockDepth*: int
      ## Nesting depth of a `{...}` preprocessor block inside a doc comment
      ## (e.g. JSDoc `@param {string} x`), persisted across chunk boundaries
      ## so a resume continues the block. 0 = not inside a block.

  HtmlState* = object
    inComment*: bool
    inScript*: bool
    inStyle*: bool

  AstroState* = object
    inFrontmatter*: bool
    firstLine*: bool

  YamlState* = object
    isKey*: bool
    blockScalarActive*: bool
      ## True while a block scalar is in flight: a chunk cut inside it resumes
      ## from the context below, without the header line above. Cleared when
      ## the scalar ends (`gtOther`), so the boundaries a finished scalar
      ## crossed read false: those lines can only be parsed from the header.
      ## Only read in `gtLongStringLit`.
    blockScalarParentIndent*: int
      ## Parent indentation of the key line the scalar belongs to (-1 = top
      ## level), derived at the header; the content loop compares against it.
      ## Meaningful only while `blockScalarActive` is set.
    blockScalarMinIndent*: int
      ## Minimum content indentation seen so far (`|2`-style indicators
      ## included); the end checks compare against it. Monotone
      ## non-increasing, so a mid-scalar capture carries the exact min a
      ## resume needs. Meaningful only while `blockScalarMinIndentSet` is set.
    blockScalarMinIndentSet*: bool
      ## True once `blockScalarMinIndent` holds a real minimum (a content
      ## line folded in, or an explicit indicator). A chunk cut right after
      ## the header must not persist the empty scan's 0 as the minimum: the
      ## end checks would then never fire.
    headerIndentAbove*: int
      ## Indentation + 1 of the nearest non-blank line above, which an alone
      ## header (`|`/`>` on its own line) takes as its parent; 0 with no such
      ## line or a `---` marker there (top level). Lets a chunk starting at or
      ## above the header resolve it without the lines above.

  MarkdownState* = object
    ## Per-line transient `inIndentedCode` lives on `GeneralTokenizer`, not here.
    inCodeBlock*: bool
    inMathMode*: bool
    inDisplayMath*: bool
    inFrontmatter*: bool
    firstLine*: bool
    codeBlockLang*: SourceLanguage
    fenceChar*: char ## '`' or '~' while `inCodeBlock`.
    fenceLen*: int ## Length of the opening fence run while `inCodeBlock`.
    fenceBaseCol*: int
      ## Column a closing fence's indent counts from while `inCodeBlock`: the
      ## list item's content column when the fence follows its marker, else
      ## the opening fence's own column.
    inParagraph*: bool
      ## The line before the current one is paragraph text, which indented
      ## code cannot interrupt.
    paragraphCol*: int
      ## While `inParagraph`, the content column of its list item, else 0.
      ## Blocks on its lines may be 3 columns deeper at most.

  LatexState* = object
    inMathMode*: bool
    inDisplayMath*: bool

  RustState* = object
    commentDepth*: int
    rawStringHashCount*: int
    inByteString*: bool
    inRawString*: bool
    attrBracketDepth*: int

  CommitState* = object
    subjectSeen*: bool

  LispState* = object
    commentDepth*: int

  HaskellState* = object
    commentDepth*: int

  PythonState* = object
    commentDepth*: int

  LuaCarry* = enum
    lcNone ## The line's break ends the string.
    lcLine ## A trailing `\` took the break: the next line goes on with it.
    lcBlanks ## A `\z` took the break: blank lines are skipped too.

  LuaState* = object
    longBracketLevel*: int
      ## `=` count of the long bracket currently open (`[[` is 0, `[==[` is 2).
      ## Only meaningful while `state` is `gtLongComment`/`gtLongStringLit`.
    stringQuote*: char
      ## Quote of the string open across a token boundary: parked on an escape,
      ## gone on to the next line by a trailing `\` or `\z`, or a Luau
      ## interpolated string (`` ` ``) left for its `{`. `\0` when none.
    interpolation*: string
      ## Luau interpolated strings open, innermost last: `` ` `` for the
      ## string, `i` for the code of its `{ }`, `b` for a brace in that code.
      ## Lines do not bound it: the code may span lines.
    carry*: LuaCarry ## How the open string goes on past its line's break.

  NimState* = object
    commentDepth*: int
      ## Nesting depth of an unclosed `#[` / `##[` block comment, persisted
      ## across chunk boundaries so a resume closes at the right level.

  VimLineFlag* = enum
    vlfMidCommand ## Past the command name, so `"` no longer opens a line comment.
    vlfAfterValue ## The last token ended an operand: a spaced `"` opens a comment.
    vlfQuoteString ## `"` always opens a string: `:echo`, `:lua`, an `<expr>` map.
    vlfKeys ## Map or `:normal` keys, where `"x` names a register.
    vlfMap ## A mapping: `<CR>` returns from a `:cmd` in its rhs to keys.
    vlfExprMap ## An `<expr>` map, whose rhs after the lhs is an expression.
    vlfMapLhs ## An `<expr>` map's lhs has started: the next word is the rhs.
    vlfFuncDef ## A `:function` line, where `abort` and friends are attributes.
    vlfFuncName ## The next identifier names the function being defined.
    vlfScriptCmd ## Right after `:lua`, `:python3`, ...: a `<<` here opens a heredoc.
    vlfAssignTarget ## Before a `:let`/`:var` assignment operator: `=<<` opens a heredoc.
    vlfPattern ## `:g`, `:v`, `:catch`: a delimited pattern may follow.
    vlfSubstitute ## `:s`: a delimited pattern and replacement may follow.
    vlfSortPattern ## Among `:sort`'s flags: a delimiter opens a pattern, `"` a comment.
    vlfHeredocHeader ## The rest of a `=<<` / `<<` line: options and marker.
    vlfAuGroup ## `:autocmd`'s next word is a group if it is not an event.
    vlfAuEvent ## `:autocmd`'s events come next.
    vlfAuPattern ## `:autocmd`'s pattern comes next.
    vlfAuOptions ## Past `:autocmd`'s pattern: `++once` and `++nested`, then a command.
    vlfComAttrs ## `:command`'s `-nargs=1` attributes and name, then a command.
    vlfExpr ## An expression: its Vim9 brackets span lines, a `"` after `=` is a string.
    vlfAfterOperator ## A Vim9 expression's binary operator: the next line continues it.
    vlfSyntax ## The next word is a `:syntax` subcommand.
    vlfSpacedPattern
      ## `:syntax match`, `:match`: a spaced delimiter, `"` too, opens a pattern.
    vlfSynRegion ## `:syntax region`, whose `start=`, `skip=` and `end=` take a pattern.
    vlfArgPattern
      ## Right after `start=` or `:vimgrep`: a delimiter, `"` too, opens a pattern.
    vlfAbstract ## After `abstract`: a `:def` here declares a method without a body.
    vlfLegacy ## After `legacy`: the rest of the line is legacy script.
    vlfFileCmd ## Right after `:write` or `:read`: a `!` opens a shell command.
    vlfForeign ## A shell command or another language's code: it takes `"`, `#` and `|`.
    vlfInterpolated ## The `"` string parked on an escape is a `$"` one.
    vlfTyped ## A command line typed in keys, past `:` or `<Cmd>`: it runs later.

  VimState* = object
    heredocMarker*: string
      ## End marker of a heredoc whose body is open or starts on the next line.
    cmdlineIndent*: string
      ## Indent of the line the command line starts on, which a `trim`
      ## heredoc's end marker may take. Kept as a parse may resume below it.
    brackets*: string
      ## Vim9's open `(`, `[`, `{` and `<`, with `B` for a `{` block. A line
      ## inside a bracket continues the expression; inside a block it is a command.
    bodies*: string
      ## Open `:def` (`d`) and `:function` (`f`) bodies. The innermost decides
      ## the syntax: Vim9 in a `:def`, legacy in a `:function`, whatever the file.
    inInterface*: bool ## Inside `:interface`, whose methods have no body.
    vim9*: bool
    line*: set[VimLineFlag]
      ## Where on the line the lexer is. Reset at each line's first non-blank token
      ## unless that is a `\` continuation.

  ShellState* = object
    heredocMarker*: string
      ## End marker of the open heredoc, or the one starting next line; empty
      ## when none. Prefixed with `=` for `<<` or `-` for `<<-` (leading tabs
      ## allowed), or `'`/`_` for quoted markers, whose bodies do not expand.
      ## While `markerText` is set, only the part read so far.
    markerText*: string
      ## While a `\` line continuation cuts the end marker short, its source
      ## text so far after `-` or `=`, continuations removed; the next line
      ## starts with the rest of it. Empty when none.
    contexts*: string
      ## Quoting the lexer is in, innermost last: `"`, `'` and `$` (for `$'`)
      ## strings, `(` and `` ` `` command substitutions, `e` for a `${`
      ## expansion, `p` for a parenthesis inside one, `c` for a `case` inside one, whose
      ## patterns end with an unmatched `)`, and `a` and `[` for a parenthesis
      ## and a bracket of `((`, `$((`, `$[` or `name[` arithmetic, where `<<`
      ## is a shift. Where words take roles, also `r` for an array's or a Zsh
      ## loop's `(` list, `t` for `[[ ]]`, `u` for a parenthesis around its
      ## terms and `g` for one within a word, as of a glob or a regex.
    scopes*: string
      ## Three bytes per context: the role to go on with once it closes, with
      ## `inBracket` in its top bit, and the role and the `braces` plus one of
      ## the word it opened in.
    next*: SlotRole ## What the next word is.
    word*: WordRole ## What the word at hand is, while `inWord`.
    inWord*: bool ## A word goes on: the next token is part of it.
    braces*: int
      ## Open `{` in the word at hand, which its `}` close, or -1 where any is
      ## text. Only Zsh's, where one more `}` ends the word.
    redirect*: bool ## The next word is a redirection's target.
    inBracket*: bool ## Among the words of a `[` command, up to its `]`.
    continued*: bool
      ## The last token, past blanks on its line, was a `\` line continuation.

  WordRole* = enum
    wrCommand ## Where a command starts; as a word's role, a command's name.
    wrPrefixed
      ## After an assignment before a command, or in Bash a redirection: another
      ## one, or the command, but few words are reserved.
    wrArgument
    wrDeclaration ## After `declare` or the like: an argument or an assignment.
    wrLoopName ## After `for`, `select` or `foreach`.
    wrLoopIn ## After a loop's name: `in`, `do` or a Zsh list.
    wrLoopBody ## On a line after a loop's name: `in`, or its body's command.
    wrCaseWord ## After `case`.
    wrCaseIn ## After the word of a `case`: its `in`.
    wrPattern ## A `case` pattern.
    wrAlternative ## A `case` pattern after `|` or `(`, never `esac`.
    wrFunctionName ## After `function`.
    wrCoproc ## After Bash's `coproc`: a name or a command.
    wrTime ## After `time`: its options, then a command.
    wrEnded ## After `fi`, `done`, `esac` or `}`: a reserved word, else an argument.
    wrRepeatCount ## After Zsh's `repeat`: its count, then a command.
    wrTestTerm ## In a `[[ ]]`, where a term starts: after `[[`, `&&`, `||`, `!` or `(`.
    wrKeyword ## A word's role only: a reserved word.
    wrBuiltin ## A word's role only: a builtin command.
    wrAssignment ## A word's role only: `NAME=value`, up to its `=`.
    wrValue ## A word's role only: right after the `=` of `NAME=`.

  SlotRole* = range[wrCommand .. wrTestTerm] ## A role the next word can have.

  TomlState* = object
    arrayDepth*: int ## Open `[` of array values, which can span lines.
    longQuote*: char
      ## `"` or `'`, three of which close the multi-line string open. Only
      ## meaningful while `state` is `gtLongStringLit`.

  CLikeState* = object
    rawDelimiter*: string
      ## Delimiter of the C++ raw string open, `x` for `R"x(`. Only meaningful
      ## while `state` is `gtLongStringLit`.
    quotes*: int
      ## How many `"` close the Java text block or C# string open: 1 for a
      ## verbatim one, 0 for a C++ raw string. Only meaningful while `state` is
      ## `gtLongStringLit`.
    dollars*: int
      ## How many `$` the C# string open starts with, 0 for one without `{}`
      ## holes. Only meaningful while `state` is `gtStringLit` or
      ## `gtLongStringLit`.

  CssPart* = enum
    ## Where in a CSS/SCSS statement the lexer is, which decides what a name is.
    cpStatement ## Before a statement: its first token decides which it is
    cpSelector ## A rule's selector, up to its `{`
    cpProperty ## A declaration's property, up to its `:`
    cpValue ## A declaration's value, up to its `;` or `}`
    cpAtRule ## An at-rule's prelude, up to its `{` or `;`

  CssHead* = enum
    ## How a statement began, which with the first `{`, `;` or `}` on a line
    ## decides how that line reads.
    chNone ## Not in a statement, or one whose kind no terminator changes
    chSpacedDeclaration ## `name:` and a blank or the line end, or `-name:`
    chDeclaration ## `name:value`
    chRuleWithColon ## `name:pseudo`, as `a:hover`
    chRule ## No `name:`, as `a`, `.a` or `:is(`
    chName
      ## A name and its line end, comments aside: the next line goes on with
      ## the head
    chDashName ## Likewise for a name starting with `-`

  CssState* = object
    blockDepth*: int ## Open `{`
    parenDepth*: int ## Open `(` in the current statement
    part*: CssPart
    head*: CssHead
    nameKind*: TokenClass
      ## The class of the selector name an interpolation cuts, for the rest of
      ## the name after it; `gtEof`, the default, otherwise.
    inAttribute*: bool ## Inside a selector's `[...]`
    inInterpolation*: bool
      ## Inside an SCSS `#{...}`, or a JS template's `${...}`, whose body the
      ## JS lexer lexes between the `${` and `}` the CSS lexer lexes
    inUrl*: bool
      ## Inside an unquoted `url(...)` an interpolation cut, for the rest of
      ## its argument after the interpolation.
    stringQuote*: char
      ## Quote of the string a `\` at a line end or a JS template's `${...}`
      ## cut; only meaningful while `state` is `gtStringLit`.
    codeOnLine*: bool
      ## A token has begun on the current line, past blanks and the comment
      ## or string going on from a line before: the next code is not the
      ## first on its line. Never kept over a line break.
    carried*: TokenClass
      ## In a JS template read as CSS, the CSS lexer's own `state`, which the
      ## template's `gtLongStringLit` holds the place of between its tokens.
    bodyOnly*: bool
      ## Read the text as the inside of a block, where declarations and rules
      ## mix even at the top level: a JS template.
    jsTemplate*: bool
      ## The text is a JS template: `//` starts a comment, and every `${...}`
      ## is an interpolation, even in a string or a comment.

  LangState* = object
    ## Per-language tokenizer state, captured/restored as a whole record.
    ## 8-aligned members first, then bool-only, to minimise padding.
    jslike*: JsLikeState
    rust*: RustState
    lisp*: LispState
    haskell*: HaskellState
    python*: PythonState
    lua*: LuaState
    nim*: NimState
    toml*: TomlState
    vim*: VimState
    shell*: ShellState
    clike*: CLikeState
    css*: CssState
    html*: HtmlState
    astro*: AstroState
    yaml*: YamlState
    markdown*: MarkdownState
    latex*: LatexState
    commit*: CommitState

  CssTemplateText* = object
    ## The text of a JS template read as CSS on one line, as the CSS lexer is
    ## given it: from the line start or the template's backquote up to its
    ## closing backquote or past the line end. The bodies of its `${...}`
    ## are blanked, and so is the JS of one that ends on the line, so the
    ## CSS lexer reads no JS when it looks along the line.
    textStart*: int ## Past the backquote; 0 when it is not known
    base*, stop*: int ## The span of the buffer the copy is of
    text*: ref string ## Nil when none is held

  GeneralTokenizer* = object of RootObj
    kind*: TokenClass
    start*, length*: int
    buf*: cstring
    pos*: int
    state*: TokenClass
    lang*: LangState
    mdInIndentedCode*: bool
      ## Per-line transient: set while consuming a markdown line's leading
      ## indent, cleared at content start. Kept off `lang` so it is not
      ## persisted at line boundaries (would emit an empty token on resume).
    mdMarkerEnd*: int
      ## Transient: the index of the blank after the last list marker, 0 for
      ## none.
    mdBlockBase*, mdBlockEnd*: int
      ## Transient: the span of the fenced block being lexed by its own
      ## language, from a line start to the start of its closing fence line
      ## (or the end of the buffer).
    mdBlockText*: ref string
      ## Transient: a copy of that span when a closing fence ends it, so the
      ## block's lexer sees the end of input there. Nil when the span already
      ## ends the buffer.
    cssTexts*: seq[CssTemplateText]
      ## Transient: one per open JS template read as CSS, innermost last.
      ## Those opened before a parse resumed start out empty.
    cssPrescan*: bool
      ## Transient: the JS lexer only looks ahead for where a template read
      ## as CSS ends and where its `${...}` are, so it lexes such templates
      ## as plain text.
    genericDepth*: int
      ## Transient: open `<` of the type arguments being lexed. They never span
      ## lines, so this is 0 at line boundaries.
    hyprPart*: HyprlangPart
      ## Transient: the part of the Hyprlang line being lexed. Reset to `hpKey`
      ## at each line start.
    hyprCommasToDispatcher*: int
      ## Transient: in a bind's value, the commas left before its dispatcher
      ## field. 0 in that field, negative after it.

  HyprlangPart* = enum
    hpKey ## Before the first `=` of the line.
    hpValue
    hpFreeText ## The value of a key that holds a command, label or path.
    hpBindValue ## A bind's value: free text, but its fields name dispatchers.

  SourceLanguage* = enum
    langNone
    langAstro
    langBash
    langC
    langCommitEditMsg
    langCpp
    langCsharp
    langCss
    langDiff
    langDockerfile
    langFish
    langGitRebaseTodo
    langGitignore
    langGo
    langHaskell
    langHtml
    langHyprland
    langJava
    langJavaScript
    langJsx
    langLatex
    langLisp
    langLog
    langLua
    langMarkdown
    langNim
    langPython
    langRust
    langScss
    langTcl
    langToml
    langYaml
    langJson
    langJsonc
    langTypeScript
    langTsx
    langVim
    langXml
    langZsh

const
  ## Characters ending a line.
  eolChars*: set[char] = {'\0', '\n', '\r'}

  ## Line whitespace characters.
  lwsChars*: set[char] = {'\t', ' '}

  ## Common operators.
  opChars*: set[char] = {
    '+', '-', '*', '/', '\\', '<', '>', '!', '?', '^', '.', '|', '=', '%', '&', '$',
    '@', '~', ':',
  }

  ## Characters denoting a symbol.
  symChars*: set[char] = {'A' .. 'Z', 'a' .. 'z', '0' .. '9', '_', '\x80' .. '\xFF'}

  ## All whitespace characters.
  wsChars*: set[char] = {'\t' .. '\r', ' '}

  ## Display name per language. Keyed by enum member on purpose: a positional
  ## literal only compile-checks the length, so inserting a language mid-enum
  ## would silently shift every later name and misroute `getSourceLanguage`.
  sourceLanguageToStr*: array[SourceLanguage, string] = [
    langNone: "none",
    langAstro: "Astro",
    langBash: "Bash",
    langC: "C",
    langCommitEditMsg: "COMMIT_EDITMSG",
    langCpp: "C++",
    langCsharp: "C#",
    langCss: "CSS",
    langDiff: "Diff",
    langDockerfile: "Dockerfile",
    langFish: "Fish",
    langGitRebaseTodo: "git-rebase-todo",
    langGitignore: "gitignore",
    langGo: "Go",
    langHaskell: "Haskell",
    langHtml: "HTML",
    langHyprland: "Hyprland",
    langJava: "Java",
    langJavaScript: "JavaScript",
    langJsx: "JavaScriptReact",
    langLatex: "LaTeX",
    langLisp: "Lisp",
    langLog: "Log",
    langLua: "Lua",
    langMarkdown: "Markdown",
    langNim: "Nim",
    langPython: "Python",
    langRust: "Rust",
    langScss: "SCSS",
    langTcl: "Tcl",
    langToml: "Toml",
    langYaml: "Yaml",
    langJson: "Json",
    langJsonc: "Jsonc",
    langTypeScript: "TypeScript",
    langTsx: "TypeScriptReact",
    langVim: "Vimscript",
    langXml: "XML",
    langZsh: "Zsh",
  ]

const sourceLanguageToFiletype*: array[SourceLanguage, string] = block:
  ## The `${filetype}` spelling of each language: the enum name without its
  ## `lang` prefix, lowercased (langJavaScript -> "javascript"). Unlike the
  ## display name above (`C++`, `C#`) it is a stable, shell-safe token, which is
  ## what a command line and a config value want.
  var names: array[SourceLanguage, string]
  for language in SourceLanguage:
    names[language] = ($language)[4 ..^ 1].toLowerAscii
  names

const filetypeNames*: seq[string] = block:
  ## Every filetype token a user can name, for the surfaces that offer them.
  ## `langNone` is left out: "no language" is what an unmatched file has, not
  ## something to write in a config.
  var names: seq[string]
  for language in SourceLanguage:
    if language != langNone:
      names.add sourceLanguageToFiletype[language]
  names

const sourceLanguageAliases* = [
  ## Abbreviations `getSourceLanguage` accepts besides names and display names.
  ("js", langJavaScript),
  ("ts", langTypeScript),
  ("py", langPython),
  ("rs", langRust),
  ("sh", langBash),
  ("yml", langYaml),
  ("docker", langDockerfile),
  ("md", langMarkdown),
  ("cxx", langCpp),
  ("cs", langCsharp),
  ("golang", langGo),
  ("hs", langHaskell),
  ("hyprlang", langHyprland),
  ("luau", langLua),
  ("tex", langLatex),
  ("viml", langVim),
  ("vim9", langVim),
]

static:
  for a in succ(langNone) ..< high(SourceLanguage):
    for b in succ(a) .. high(SourceLanguage):
      for x in [sourceLanguageToStr[a], sourceLanguageToFiletype[a]]:
        for y in [sourceLanguageToStr[b], sourceLanguageToFiletype[b]]:
          doAssert cmpIgnoreStyle(x, y) != 0, "two languages share a name: " & x
  for i, (alias, _) in sourceLanguageAliases:
    for (other, _) in sourceLanguageAliases[i + 1 ..^ 1]:
      doAssert cmpIgnoreStyle(alias, other) != 0, "duplicate alias: " & alias
    for named in succ(langNone) .. high(SourceLanguage):
      doAssert cmpIgnoreStyle(alias, sourceLanguageToStr[named]) != 0 and
        cmpIgnoreStyle(alias, sourceLanguageToFiletype[named]) != 0,
        "alias repeats a name: " & alias

const NoFiletype* = "none" ## The filetype name for plain text in `[Filetype.Extension]`.

proc getSourceLanguage*(name: string): SourceLanguage =
  for i in countup(succ(low(SourceLanguage)), high(SourceLanguage)):
    if cmpIgnoreStyle(name, sourceLanguageToStr[i]) == 0 or
        cmpIgnoreStyle(name, sourceLanguageToFiletype[i]) == 0:
      return i
  for (alias, language) in sourceLanguageAliases:
    if cmpIgnoreStyle(name, alias) == 0:
      return language
  langNone

proc defaultLangState*(): LangState =
  ## Initial `LangState` for a fresh tokenizer. Callers seeding a tokenizer at
  ## file line 0 must use this rather than `LangState()`; otherwise
  ## astro/markdown `firstLine` is false and the frontmatter fence is missed.
  LangState(
    astro: AstroState(firstLine: true), markdown: MarkdownState(firstLine: true)
  )

proc resetCssTemplateText*(g: var GeneralTokenizer) =
  ## Drop what is held of the JS templates read as CSS, as when the buffer
  ## being lexed changes.
  g.cssTexts.setLen 0
  g.cssPrescan = false

proc initGeneralTokenizer*(g: var GeneralTokenizer, buf: string) =
  g.buf = buf
  g.kind = low(TokenClass)
  g.start = 0
  g.length = 0
  g.state = low(TokenClass)
  g.pos = 0
  g.lang = defaultLangState()
  g.mdInIndentedCode = false
  g.mdMarkerEnd = 0
  g.mdBlockBase = 0
  g.mdBlockEnd = 0
  g.mdBlockText = nil
  g.resetCssTemplateText
  g.genericDepth = 0
  g.hyprPart = hpKey
  g.hyprCommasToDispatcher = 0

type Lookahead* = object ## What lexers read past their tokens on this thread.
  scanned*: int ## Bytes.
  cutShort*: bool ## The end of the text came before an answer.

var lookahead* {.threadvar.}: Lookahead

func noteLookahead*(buf: cstring, first, stop: int) =
  ## A lexer looked from `first` to `stop` for what a token is. Only for scans
  ## that may go on to the end of the line.
  {.cast(noSideEffect), cast(gcsafe).}:
    lookahead.scanned += stop - first
    if buf[stop] == '\0':
      lookahead.cutShort = true

proc moveWindow*(g: var GeneralTokenizer, buf: string, by: int) =
  ## Go on in `buf`, a window of the same text that starts `by` bytes past the
  ## one lexed so far.
  g.buf = buf
  g.pos -= by
  if g.mdMarkerEnd > 0: # Else none.
    g.mdMarkerEnd = max(0, g.mdMarkerEnd - by)
  g.mdBlockBase = 0
  g.mdBlockEnd = 0
  g.mdBlockText = nil
  for css in g.cssTexts.mitems:
    let start =
      if css.textStart > 0:
        max(0, css.textStart - by)
      else:
        0
    css = CssTemplateText(textStart: start)

proc scanToTerminator*(buf: cstring, pos: var int, t0, t1, t2: char): bool =
  ## Advance `pos` until the 3-byte terminator `t0 t1 t2` (consumed) or the
  ## end of the buffer. Returns true if the terminator was found. Used for
  ## the `-->` / `]]>` scans of HTML/XML comments and CDATA sections.
  ##
  ## NUL-safe without a length check: `buf[pos + 1]` is only read after
  ## `buf[pos]` matched a non-NUL char (so `pos + 1` is at most the NUL
  ## terminator), and `buf[pos + 2]` likewise only after `buf[pos + 1]`
  ## matched. Guarding with `buf.len` instead would be a `strlen` over the
  ## whole buffer — O(n) per call — and turn tokenization quadratic on
  ## terminator-char runs.
  while buf[pos] != '\0':
    if buf[pos] == t0 and buf[pos + 1] == t1 and buf[pos + 2] == t2:
      inc(pos, 3)
      return true
    inc(pos)
  false

template skipEscapedChar*(g: GeneralTokenizer, pos: var int) =
  ## Step over the char that follows an escape backslash, but never past the
  ## NUL terminator or across a newline: a trailing `\` at the end of the
  ## buffer must not push `pos` out of the buffer (out-of-bounds reads and
  ## negative-length tokens downstream), and an escaped newline must stay
  ## line-bounded so the per-line incremental state capture still sees the
  ## boundary.
  if g.buf[pos] notin eolChars:
    inc(pos)

proc generalNumber*(g: var GeneralTokenizer, position: int): int =
  const decChars = {'0' .. '9'}
  var pos = position
  g.kind = gtDecNumber
  while g.buf[pos] in decChars:
    inc(pos)
  if g.buf[pos] == '.':
    g.kind = gtFloatNumber
    inc(pos)
    while g.buf[pos] in decChars:
      inc(pos)
  if g.buf[pos] in {'e', 'E'}:
    g.kind = gtFloatNumber
    inc(pos)
    if g.buf[pos] in {'+', '-'}:
      inc(pos)
    while g.buf[pos] in decChars:
      inc(pos)
  result = pos

proc generalStrLit*(g: var GeneralTokenizer, position: int): int =
  const
    decChars = {'0' .. '9'}
    hexChars = {'0' .. '9', 'A' .. 'F', 'a' .. 'f'}
  var pos = position
  g.kind = gtStringLit
  var c = g.buf[pos]
  inc(pos) # skip " or '
  while true:
    case g.buf[pos]
    of '\0':
      break
    of '\\':
      inc(pos)
      case g.buf[pos]
      of '\0':
        break
      of '0' .. '9':
        while g.buf[pos] in decChars:
          inc(pos)
      of 'x', 'X':
        inc(pos)
        if g.buf[pos] in hexChars:
          inc(pos)
        if g.buf[pos] in hexChars:
          inc(pos)
      else:
        inc(pos, 2)
    else:
      if g.buf[pos] == c:
        inc(pos)
        break
      else:
        inc(pos)
  result = pos

template peek*(g: GeneralTokenizer, pos: int, offset: int = 1): char =
  ## Look ahead `offset` bytes from `pos` without advancing. A replacement for
  ## the raw `g.buf[pos + N]` lookahead scattered across the tokenizers.
  ##
  ## NUL-safe like every other read here: the buffer is NUL-terminated, so an
  ## offset that reaches past the end just yields another `'\0'`. It is the
  ## caller's job not to peek so far ahead that it skips an intervening `'\0'`
  ## — the same contract the inline lookahead already relied on.
  g.buf[pos + offset]

proc scanStringBody*(g: var GeneralTokenizer, position: int, quote: char): int =
  ## Scan the body of a single-line string literal, starting at `position`
  ## (just past the opening `quote`) with `g.kind` already set to the token
  ## class to emit (`gtStringLit`, `gtKey`, ...). Returns the position after the
  ## token. This is the line-bounded, escape-parks variant shared by the C-like,
  ## shell, and JSON tokenizers:
  ##
  ## - the matching `quote` ends and is consumed by the token;
  ## - a line boundary or EOF (`'\0' '\r' '\n'`) ends the token *without*
  ##   consuming the terminator — the string is line-bounded so a multi-line
  ##   string never becomes one token whose interior boundary state breaks the
  ##   incremental tokenizer's per-line resume;
  ## - a backslash parks `g.state = g.kind` and breaks so the next call resumes
  ##   into the language's own escape handling.
  result = position
  while true:
    let c = g.buf[result]
    if c in {'\0', '\r', '\n'}:
      break
    elif c == '\\':
      g.state = g.kind
      break
    elif c == quote:
      inc(result)
      break
    else:
      inc(result)

proc scanRadixNumber*(g: var GeneralTokenizer, position: int): int =
  ## Scan a numeric literal beginning at a digit and set `g.kind`. A leading
  ## `0` followed by `b`/`B`, `x`/`X`, or an octal digit selects
  ## bin/hex/oct and consumes exactly those radix digits; everything else falls
  ## through to `generalNumber` (decimal / float / exponent). Trailing
  ## type-suffix letters are deliberately left in place — callers differ on
  ## whether a suffix is a single letter or a run — so the caller applies its
  ## own suffix policy afterwards. Byte-equivalent to the inline radix dispatch
  ## previously duplicated across the C-like and shell tokenizers.
  const
    hexChars = {'0' .. '9', 'A' .. 'F', 'a' .. 'f'}
    octChars = {'0' .. '7'}
    binChars = {'0' .. '1'}
  result = position
  if g.buf[result] == '0':
    case g.peek(result)
    of 'b', 'B':
      g.kind = gtBinNumber
      inc(result, 2)
      while g.buf[result] in binChars:
        inc(result)
      return
    of 'x', 'X':
      g.kind = gtHexNumber
      inc(result, 2)
      while g.buf[result] in hexChars:
        inc(result)
      return
    of '0' .. '7':
      g.kind = gtOctNumber
      inc(result, 2)
      while g.buf[result] in octChars:
        inc(result)
      return
    else:
      discard
  result = generalNumber(g, result)

proc isKeyword*(x: openArray[string], y: string): int =
  binarySearch(x, y)
