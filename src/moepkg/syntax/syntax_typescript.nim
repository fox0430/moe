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

## TypeScript tokenizer. Lexing is shared with JavaScript in `syntax_jslike`;
## this module is the TypeScript-mode entry point.

import tokenizer, syntax_jslike

const
  typescriptBooleans* = jsBooleans
  typescriptBuiltins* = jsBuiltins
  typescriptBuiltinTypes* = jsBuiltinTypes
  typescriptSpecialVars* = jsSpecialVars
  typescriptKeywords* = tsKeywords

proc tsGetKeyword*(id: string): TokenClass =
  jsLikeGetKeyword(id, tsMode = true)

proc typescriptNextToken*(g: var GeneralTokenizer) =
  jsLikeNextToken(g, tsMode = true, jsx = false)

proc tsxNextToken*(g: var GeneralTokenizer) =
  jsLikeNextToken(g, tsMode = true, jsx = true)
