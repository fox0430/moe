#[###################### GNU General Public License 3.0 ######################]#

## Forms whose word after `^` is reserved, one per slot, separator and word:
## Bash 5.3 and Zsh 5.9 accept each with `-n`, and reject it with that word
## replaced by a plain one. `⏎` is a line break.

import std/strutils

type ReservedForm* = tuple[text: string, position: int]

func parseForms(forms: string): seq[ReservedForm] =
  for line in forms.splitLines:
    if line.len > 0:
      let
        marked = line.replace("⏎", "\n")
        position = marked.find('^')
      result.add (marked[0 ..< position] & marked[position + 1 .. ^1], position)

const BothForms = """
^if x; then x; fi
^while x; do x; done
^case x in a) x;; esac
^for i in a; do x; done
⏎^if x; then x; fi
⏎^while x; do x; done
⏎^case x in a) x;; esac
⏎^for i in a; do x; done
{ (y)^}
{ (y) ^}
\⏎^if x; then x; fi
\⏎^while x; do x; done
\⏎^case x in a) x;; esac
\⏎^for i in a; do x; done
x || ^if x; then x; fi
x || ^while x; do x; done
x || ^case x in a) x;; esac
x || ^for i in a; do x; done
x || ⏎^if x; then x; fi
x || ⏎^while x; do x; done
x || ⏎^case x in a) x;; esac
x || ⏎^for i in a; do x; done
{ x || (y)^}
{ x || (y) ^}
x || \⏎^if x; then x; fi
x || \⏎^while x; do x; done
x || \⏎^case x in a) x;; esac
x || \⏎^for i in a; do x; done
{ ! ;^}
{ ! ⏎^}
{ ! (y)^}
{ ! (y) ^}
time ^if x; then x; fi
time ^while x; do x; done
time ^case x in a) x;; esac
time ^for i in a; do x; done
time ;^if x; then x; fi
time ;^while x; do x; done
time ;^case x in a) x;; esac
time ;^for i in a; do x; done
{ time ;^}
time ⏎^if x; then x; fi
time ⏎^while x; do x; done
time ⏎^case x in a) x;; esac
time ⏎^for i in a; do x; done
{ time ⏎^}
{ time (y)^}
{ time (y) ^}
time \⏎^if x; then x; fi
time \⏎^while x; do x; done
time \⏎^case x in a) x;; esac
time \⏎^for i in a; do x; done
coproc ^if x; then x; fi
coproc ^while x; do x; done
coproc ^case x in a) x;; esac
coproc ^for i in a; do x; done
{ coproc (y)^}
{ coproc (y) ^}
coproc \⏎^if x; then x; fi
coproc \⏎^while x; do x; done
coproc \⏎^case x in a) x;; esac
coproc \⏎^for i in a; do x; done
case x ^in a) x;; esac
case x ⏎^in a) x;; esac
case x \⏎^in a) x;; esac
case x in ^esac
case x in ⏎^esac
case x in (y) ^if x; then x; fi;; esac
case x in (y) ^while x; do x; done;; esac
case x in (y) ^case x in a) x;; esac;; esac
case x in (y) ^for i in a; do x; done;; esac
case x in (y) ^esac
case x in \⏎^esac
for i ^do x; done
for i ;^do x; done
for i ⏎^in a b; do x; done
for i ⏎^do x; done
for i \⏎^do x; done
select i ^in a b; do x; done
select i ^do x; done
select i ;^do x; done
select i ⏎^in a b; do x; done
select i ⏎^do x; done
select i \⏎^in a b; do x; done
select i \⏎^do x; done
for i in a ;^do x; done
for i in a ⏎^do x; done
function f ⏎^if x; then x; fi
function f ⏎^while x; do x; done
function f ⏎^case x in a) x;; esac
function f ⏎^for i in a; do x; done
{ function f (y)^}
{ function f (y) ^}
f() ^if x; then x; fi
f() ^while x; do x; done
f() ^case x in a) x;; esac
f() ^for i in a; do x; done
f() ⏎^if x; then x; fi
f() ⏎^while x; do x; done
f() ⏎^case x in a) x;; esac
f() ⏎^for i in a; do x; done
{ f() (y)^}
{ f() (y) ^}
f() \⏎^if x; then x; fi
f() \⏎^while x; do x; done
f() \⏎^case x in a) x;; esac
f() \⏎^for i in a; do x; done
x a ;^if x; then x; fi
x a ;^while x; do x; done
x a ;^case x in a) x;; esac
x a ;^for i in a; do x; done
{ x a ;^}
x a ⏎^if x; then x; fi
x a ⏎^while x; do x; done
x a ⏎^case x in a) x;; esac
x a ⏎^for i in a; do x; done
{ x a ⏎^}
x a & ^if x; then x; fi
x a & ^while x; do x; done
x a & ^case x in a) x;; esac
x a & ^for i in a; do x; done
{ x a & ^}
x a |^if x; then x; fi
x a |^while x; do x; done
x a |^case x in a) x;; esac
x a |^for i in a; do x; done
{ if x; then x; fi ^}
if x; then x; fi ;^if x; then x; fi
if x; then x; fi ;^while x; do x; done
if x; then x; fi ;^case x in a) x;; esac
if x; then x; fi ;^for i in a; do x; done
{ if x; then x; fi ;^}
if x; then x; fi ⏎^if x; then x; fi
if x; then x; fi ⏎^while x; do x; done
if x; then x; fi ⏎^case x in a) x;; esac
if x; then x; fi ⏎^for i in a; do x; done
{ if x; then x; fi ⏎^}
if x; then x; fi & ^if x; then x; fi
if x; then x; fi & ^while x; do x; done
if x; then x; fi & ^case x in a) x;; esac
if x; then x; fi & ^for i in a; do x; done
{ if x; then x; fi & ^}
if x; then x; fi |^if x; then x; fi
if x; then x; fi |^while x; do x; done
if x; then x; fi |^case x in a) x;; esac
if x; then x; fi |^for i in a; do x; done
{ if x; then x; fi \⏎^}
{ { x; } ^}
{ x; } ;^if x; then x; fi
{ x; } ;^while x; do x; done
{ x; } ;^case x in a) x;; esac
{ x; } ;^for i in a; do x; done
{ { x; } ;^}
{ x; } ⏎^if x; then x; fi
{ x; } ⏎^while x; do x; done
{ x; } ⏎^case x in a) x;; esac
{ x; } ⏎^for i in a; do x; done
{ { x; } ⏎^}
{ x; } & ^if x; then x; fi
{ x; } & ^while x; do x; done
{ x; } & ^case x in a) x;; esac
{ x; } & ^for i in a; do x; done
{ { x; } & ^}
{ x; } |^if x; then x; fi
{ x; } |^while x; do x; done
{ x; } |^case x in a) x;; esac
{ x; } |^for i in a; do x; done
{ { x; } \⏎^}
{ (x) ^}
(x) ;^if x; then x; fi
(x) ;^while x; do x; done
(x) ;^case x in a) x;; esac
(x) ;^for i in a; do x; done
{ (x) ;^}
(x) ⏎^if x; then x; fi
(x) ⏎^while x; do x; done
(x) ⏎^case x in a) x;; esac
(x) ⏎^for i in a; do x; done
{ (x) ⏎^}
(x) & ^if x; then x; fi
(x) & ^while x; do x; done
(x) & ^case x in a) x;; esac
(x) & ^for i in a; do x; done
{ (x) & ^}
(x) |^if x; then x; fi
(x) |^while x; do x; done
(x) |^case x in a) x;; esac
(x) |^for i in a; do x; done
{ (x) \⏎^}
{ ((1)) ^}
((1)) ;^if x; then x; fi
((1)) ;^while x; do x; done
((1)) ;^case x in a) x;; esac
((1)) ;^for i in a; do x; done
{ ((1)) ;^}
((1)) ⏎^if x; then x; fi
((1)) ⏎^while x; do x; done
((1)) ⏎^case x in a) x;; esac
((1)) ⏎^for i in a; do x; done
{ ((1)) ⏎^}
((1)) & ^if x; then x; fi
((1)) & ^while x; do x; done
((1)) & ^case x in a) x;; esac
((1)) & ^for i in a; do x; done
{ ((1)) & ^}
((1)) |^if x; then x; fi
((1)) |^while x; do x; done
((1)) |^case x in a) x;; esac
((1)) |^for i in a; do x; done
{ ((1)) \⏎^}
{ [[ a ]] ^}
[[ a ]] ;^if x; then x; fi
[[ a ]] ;^while x; do x; done
[[ a ]] ;^case x in a) x;; esac
[[ a ]] ;^for i in a; do x; done
{ [[ a ]] ;^}
[[ a ]] ⏎^if x; then x; fi
[[ a ]] ⏎^while x; do x; done
[[ a ]] ⏎^case x in a) x;; esac
[[ a ]] ⏎^for i in a; do x; done
{ [[ a ]] ⏎^}
[[ a ]] & ^if x; then x; fi
[[ a ]] & ^while x; do x; done
[[ a ]] & ^case x in a) x;; esac
[[ a ]] & ^for i in a; do x; done
{ [[ a ]] & ^}
[[ a ]] |^if x; then x; fi
[[ a ]] |^while x; do x; done
[[ a ]] |^case x in a) x;; esac
[[ a ]] |^for i in a; do x; done
{ [[ a ]] \⏎^}
if [[ a ]] ^then x; fi
if [[ a ]] ;^then x; fi
if [[ a ]] ⏎^then x; fi
if [[ a ]] & ^then x; fi
if [[ a ]] \⏎^then x; fi
if (x) ^then x; fi
if (x) ;^then x; fi
if (x) ⏎^then x; fi
if (x) & ^then x; fi
if (x) \⏎^then x; fi
while ((1)) ^do x; done
while ((1)) ;^do x; done
while ((1)) ⏎^do x; done
while ((1)) & ^do x; done
while ((1)) \⏎^do x; done
for ((;;)) ^do x; done
for ((;;)) ;^do x; done
for ((;;)) ⏎^do x; done
for ((;;)) \⏎^do x; done
repeat 2 ;^if x; then x; fi
repeat 2 ;^while x; do x; done
repeat 2 ;^case x in a) x;; esac
repeat 2 ;^for i in a; do x; done
{ repeat 2 ;^}
repeat 2 ⏎^if x; then x; fi
repeat 2 ⏎^while x; do x; done
repeat 2 ⏎^case x in a) x;; esac
repeat 2 ⏎^for i in a; do x; done
{ repeat 2 ⏎^}
repeat 2 |^if x; then x; fi
repeat 2 |^while x; do x; done
repeat 2 |^case x in a) x;; esac
repeat 2 |^for i in a; do x; done
local a ;^if x; then x; fi
local a ;^while x; do x; done
local a ;^case x in a) x;; esac
local a ;^for i in a; do x; done
{ local a ;^}
local a ⏎^if x; then x; fi
local a ⏎^while x; do x; done
local a ⏎^case x in a) x;; esac
local a ⏎^for i in a; do x; done
{ local a ⏎^}
local a & ^if x; then x; fi
local a & ^while x; do x; done
local a & ^case x in a) x;; esac
local a & ^for i in a; do x; done
{ local a & ^}
local a |^if x; then x; fi
local a |^while x; do x; done
local a |^case x in a) x;; esac
local a |^for i in a; do x; done
a=(b) ;^if x; then x; fi
a=(b) ;^while x; do x; done
a=(b) ;^case x in a) x;; esac
a=(b) ;^for i in a; do x; done
{ a=(b) ;^}
a=(b) ⏎^if x; then x; fi
a=(b) ⏎^while x; do x; done
a=(b) ⏎^case x in a) x;; esac
a=(b) ⏎^for i in a; do x; done
{ a=(b) ⏎^}
a=(b) |^if x; then x; fi
a=(b) |^while x; do x; done
a=(b) |^case x in a) x;; esac
a=(b) |^for i in a; do x; done
>f ;^if x; then x; fi
>f ;^while x; do x; done
>f ;^case x in a) x;; esac
>f ;^for i in a; do x; done
{ >f ;^}
>f ⏎^if x; then x; fi
>f ⏎^while x; do x; done
>f ⏎^case x in a) x;; esac
>f ⏎^for i in a; do x; done
{ >f ⏎^}
>f |^if x; then x; fi
>f |^while x; do x; done
>f |^case x in a) x;; esac
>f |^for i in a; do x; done
x >f ;^if x; then x; fi
x >f ;^while x; do x; done
x >f ;^case x in a) x;; esac
x >f ;^for i in a; do x; done
{ x >f ;^}
x >f ⏎^if x; then x; fi
x >f ⏎^while x; do x; done
x >f ⏎^case x in a) x;; esac
x >f ⏎^for i in a; do x; done
{ x >f ⏎^}
x >f & ^if x; then x; fi
x >f & ^while x; do x; done
x >f & ^case x in a) x;; esac
x >f & ^for i in a; do x; done
{ x >f & ^}
x >f |^if x; then x; fi
x >f |^while x; do x; done
x >f |^case x in a) x;; esac
x >f |^for i in a; do x; done
"""

const BashForms = """
^{ x; }
⏎^{ x; }
\⏎^{ x; }
x || ^{ x; }
x || ⏎^{ x; }
x || \⏎^{ x; }
! ^{ x; }
! ^if x; then x; fi
! ^while x; do x; done
! ^case x in a) x;; esac
! ^for i in a; do x; done
! ;^{ x; }
! ;^if x; then x; fi
! ;^while x; do x; done
! ;^case x in a) x;; esac
! ;^for i in a; do x; done
! ⏎^{ x; }
! ⏎^if x; then x; fi
! ⏎^while x; do x; done
! ⏎^case x in a) x;; esac
! ⏎^for i in a; do x; done
! & ^{ x; }
! & ^if x; then x; fi
! & ^while x; do x; done
! & ^case x in a) x;; esac
! & ^for i in a; do x; done
{ ! & ^}
! \⏎^{ x; }
! \⏎^if x; then x; fi
! \⏎^while x; do x; done
! \⏎^case x in a) x;; esac
! \⏎^for i in a; do x; done
time ^{ x; }
time ;^{ x; }
time ⏎^{ x; }
time & ^{ x; }
time & ^if x; then x; fi
time & ^while x; do x; done
time & ^case x in a) x;; esac
time & ^for i in a; do x; done
{ time & ^}
time \⏎^{ x; }
coproc ^{ x; }
coproc \⏎^{ x; }
case x in (y)^{ x; };; esac
case x in (y)^if x; then x; fi;; esac
case x in (y)^while x; do x; done;; esac
case x in (y)^case x in a) x;; esac;; esac
case x in (y)^for i in a; do x; done;; esac
case x in (y)^esac
case x in (y) ^{ x; };; esac
for i ^in a b; do x; done
for i ;^{ x; }
for i ⏎^{ x; }
for i \⏎^in a b; do x; done
select i ;^{ x; }
select i ⏎^{ x; }
for i in a ;^{ x; }
for i in a ⏎^{ x; }
function f ^{ x; }
function f ^if x; then x; fi
function f ^while x; do x; done
function f ^case x in a) x;; esac
function f ^for i in a; do x; done
function f ⏎^{ x; }
function f \⏎^{ x; }
function f \⏎^if x; then x; fi
function f \⏎^while x; do x; done
function f \⏎^case x in a) x;; esac
function f \⏎^for i in a; do x; done
f() ^{ x; }
f() ⏎^{ x; }
f() \⏎^{ x; }
x a ;^{ x; }
x a ⏎^{ x; }
x a & ^{ x; }
x a |^{ x; }
if x; then x; fi ;^{ x; }
if x; then x; fi ⏎^{ x; }
if x; then x; fi & ^{ x; }
if x; then x; fi |^{ x; }
{ x; } ;^{ x; }
{ x; } ⏎^{ x; }
{ x; } & ^{ x; }
{ x; } |^{ x; }
(x) ;^{ x; }
(x) ⏎^{ x; }
(x) & ^{ x; }
(x) |^{ x; }
((1)) ;^{ x; }
((1)) ⏎^{ x; }
((1)) & ^{ x; }
((1)) |^{ x; }
[[ a ]] ;^{ x; }
[[ a ]] ⏎^{ x; }
[[ a ]] & ^{ x; }
[[ a ]] |^{ x; }
for ((;;)) ^{ x; }
for ((;;)) ;^{ x; }
for ((;;)) ⏎^{ x; }
for ((;;)) \⏎^{ x; }
repeat 2 ;^{ x; }
repeat 2 ⏎^{ x; }
repeat 2 & ^{ x; }
repeat 2 & ^if x; then x; fi
repeat 2 & ^while x; do x; done
repeat 2 & ^case x in a) x;; esac
repeat 2 & ^for i in a; do x; done
{ repeat 2 & ^}
repeat 2 |^{ x; }
local a ;^{ x; }
local a ⏎^{ x; }
local a & ^{ x; }
local a |^{ x; }
a=(b) ;^{ x; }
a=(b) ⏎^{ x; }
a=(b) & ^{ x; }
a=(b) & ^if x; then x; fi
a=(b) & ^while x; do x; done
a=(b) & ^case x in a) x;; esac
a=(b) & ^for i in a; do x; done
{ a=(b) & ^}
a=(b) |^{ x; }
>f ;^{ x; }
>f ⏎^{ x; }
>f & ^{ x; }
>f & ^if x; then x; fi
>f & ^while x; do x; done
>f & ^case x in a) x;; esac
>f & ^for i in a; do x; done
{ >f & ^}
>f |^{ x; }
x >f ;^{ x; }
x >f ⏎^{ x; }
x >f & ^{ x; }
x >f |^{ x; }
"""

const ZshForms = """
^{ x }
{ ^}
;^{ x }
;^if x; then x; fi
;^while x; do x; done
;^case x in a) x;; esac
;^for i in a; do x; done
{ ;^}
⏎^{ x }
{ ⏎^}
\⏎^{ x }
{ \⏎^}
x || ^{ x }
{ x || ^}
x || ;^{ x }
x || ;^if x; then x; fi
x || ;^while x; do x; done
x || ;^case x in a) x;; esac
x || ;^for i in a; do x; done
{ x || ;^}
x || ⏎^{ x }
{ x || ⏎^}
x || \⏎^{ x }
{ x || \⏎^}
{ ! ^}
{ ! \⏎^}
time ^{ x }
{ time ^}
time ;^{ x }
time ⏎^{ x }
time |^{ x }
time |^if x; then x; fi
time |^while x; do x; done
time |^case x in a) x;; esac
time |^for i in a; do x; done
time \⏎^{ x }
{ time \⏎^}
coproc ^{ x }
{ coproc ^}
coproc ;^{ x }
coproc ;^if x; then x; fi
coproc ;^while x; do x; done
coproc ;^case x in a) x;; esac
coproc ;^for i in a; do x; done
{ coproc ;^}
coproc ⏎^{ x }
coproc ⏎^if x; then x; fi
coproc ⏎^while x; do x; done
coproc ⏎^case x in a) x;; esac
coproc ⏎^for i in a; do x; done
{ coproc ⏎^}
coproc \⏎^{ x }
{ coproc \⏎^}
case (y) ^in a) x;; esac
case (y) ^{ a) x;; }
case x ^{ a) x;; }
case x ;^in a) x;; esac
case x ;^{ a) x;; }
case x ⏎^{ a) x;; }
case x \⏎^{ a) x;; }
{ case x in ^} }
case x in ;^esac
{ case x in ;^} }
{ case x in ⏎^} }
case x in (y) ^{ x };; esac
{ case x in \⏎^} }
for i ^{ x }
for i ^if x; then x; fi
for i ^case x in a) x;; esac
{ for i ^}
for i ;^{ x }
for i ;^if x; then x; fi
for i ;^while x; do x; done
for i ;^case x in a) x;; esac
for i ;^for i in a; do x; done
{ for i ;^}
for i ⏎^{ x }
for i ⏎^if x; then x; fi
for i ⏎^while x; do x; done
for i ⏎^case x in a) x;; esac
for i ⏎^for i in a; do x; done
{ for i ⏎^}
for i (y)^{ x }
for i (y)^do x; done
for i (y)^if x; then x; fi
for i (y)^while x; do x; done
for i (y)^case x in a) x;; esac
for i (y)^for i in a; do x; done
{ for i (y)^}
for i (y) ^{ x }
for i (y) ^do x; done
for i (y) ^if x; then x; fi
for i (y) ^while x; do x; done
for i (y) ^case x in a) x;; esac
for i (y) ^for i in a; do x; done
{ for i (y) ^}
for i |^{ x }
for i |^if x; then x; fi
for i |^while x; do x; done
for i |^case x in a) x;; esac
for i |^for i in a; do x; done
for i \⏎^{ x }
for i \⏎^if x; then x; fi
for i \⏎^case x in a) x;; esac
{ for i \⏎^}
for i j ^{ x }
for i j ^do x; done
for i j ^if x; then x; fi
for i j ^case x in a) x;; esac
{ for i j ^}
for i j ;^{ x }
for i j ;^do x; done
for i j ;^if x; then x; fi
for i j ;^while x; do x; done
for i j ;^case x in a) x;; esac
for i j ;^for i in a; do x; done
{ for i j ;^}
for i j ⏎^in a b; do x; done
for i j ⏎^{ x }
for i j ⏎^do x; done
for i j ⏎^if x; then x; fi
for i j ⏎^while x; do x; done
for i j ⏎^case x in a) x;; esac
for i j ⏎^for i in a; do x; done
{ for i j ⏎^}
for i j (y)^{ x }
for i j (y)^do x; done
for i j (y)^if x; then x; fi
for i j (y)^while x; do x; done
for i j (y)^case x in a) x;; esac
for i j (y)^for i in a; do x; done
{ for i j (y)^}
for i j (y) ^{ x }
for i j (y) ^do x; done
for i j (y) ^if x; then x; fi
for i j (y) ^while x; do x; done
for i j (y) ^case x in a) x;; esac
for i j (y) ^for i in a; do x; done
{ for i j (y) ^}
for i j |^{ x }
for i j |^if x; then x; fi
for i j |^while x; do x; done
for i j |^case x in a) x;; esac
for i j |^for i in a; do x; done
for i j \⏎^{ x }
for i j \⏎^do x; done
for i j \⏎^if x; then x; fi
for i j \⏎^case x in a) x;; esac
{ for i j \⏎^}
select i ^{ x }
select i ^if x; then x; fi
select i ^while x; do x; done
select i ^case x in a) x;; esac
select i ^for i in a; do x; done
{ select i ^}
select i ;^{ x }
select i ;^if x; then x; fi
select i ;^while x; do x; done
select i ;^case x in a) x;; esac
select i ;^for i in a; do x; done
{ select i ;^}
select i ⏎^{ x }
select i ⏎^if x; then x; fi
select i ⏎^while x; do x; done
select i ⏎^case x in a) x;; esac
select i ⏎^for i in a; do x; done
{ select i ⏎^}
select i (y)^{ x }
select i (y)^do x; done
select i (y)^if x; then x; fi
select i (y)^while x; do x; done
select i (y)^case x in a) x;; esac
select i (y)^for i in a; do x; done
{ select i (y)^}
select i (y) ^{ x }
select i (y) ^do x; done
select i (y) ^if x; then x; fi
select i (y) ^while x; do x; done
select i (y) ^case x in a) x;; esac
select i (y) ^for i in a; do x; done
{ select i (y) ^}
select i |^{ x }
select i |^if x; then x; fi
select i |^while x; do x; done
select i |^case x in a) x;; esac
select i |^for i in a; do x; done
select i \⏎^{ x }
select i \⏎^if x; then x; fi
select i \⏎^while x; do x; done
select i \⏎^case x in a) x;; esac
select i \⏎^for i in a; do x; done
{ select i \⏎^}
for i in a ;^{ x }
for i in a ;^if x; then x; fi
for i in a ;^while x; do x; done
for i in a ;^case x in a) x;; esac
for i in a ;^for i in a; do x; done
{ for i in a ;^}
for i in a ⏎^{ x }
for i in a ⏎^if x; then x; fi
for i in a ⏎^while x; do x; done
for i in a ⏎^case x in a) x;; esac
for i in a ⏎^for i in a; do x; done
{ for i in a ⏎^}
for i (a) ^{ x }
for i (a) ^do x; done
for i (a) ^if x; then x; fi
for i (a) ^while x; do x; done
for i (a) ^case x in a) x;; esac
for i (a) ^for i in a; do x; done
{ for i (a) ^}
for i (a) ;^{ x }
for i (a) ;^do x; done
for i (a) ;^if x; then x; fi
for i (a) ;^while x; do x; done
for i (a) ;^case x in a) x;; esac
for i (a) ;^for i in a; do x; done
{ for i (a) ;^}
for i (a) ⏎^{ x }
for i (a) ⏎^do x; done
for i (a) ⏎^if x; then x; fi
for i (a) ⏎^while x; do x; done
for i (a) ⏎^case x in a) x;; esac
for i (a) ⏎^for i in a; do x; done
{ for i (a) ⏎^}
{ for i (a) (y)^}
{ for i (a) (y) ^}
for i (a) |^{ x }
for i (a) |^if x; then x; fi
for i (a) |^while x; do x; done
for i (a) |^case x in a) x;; esac
for i (a) |^for i in a; do x; done
for i (a) \⏎^{ x }
for i (a) \⏎^do x; done
for i (a) \⏎^if x; then x; fi
for i (a) \⏎^while x; do x; done
for i (a) \⏎^case x in a) x;; esac
for i (a) \⏎^for i in a; do x; done
{ for i (a) \⏎^}
function ^{ x }
{ function ^}
function ;^{ x }
function ;^if x; then x; fi
function ;^while x; do x; done
function ;^case x in a) x;; esac
function ;^for i in a; do x; done
{ function ;^}
function ⏎^{ x }
function ⏎^if x; then x; fi
function ⏎^while x; do x; done
function ⏎^case x in a) x;; esac
function ⏎^for i in a; do x; done
{ function ⏎^}
{ function (y)^}
function (y) ^{ x }
{ function (y) ^}
function |^{ x }
function |^if x; then x; fi
function |^while x; do x; done
function |^case x in a) x;; esac
function |^for i in a; do x; done
function \⏎^{ x }
{ function \⏎^}
function f ^{ x }
{ function f ^}
function f ;^{ x }
function f ;^if x; then x; fi
function f ;^while x; do x; done
function f ;^case x in a) x;; esac
function f ;^for i in a; do x; done
{ function f ;^}
function f ⏎^{ x }
{ function f ⏎^}
function f (y) ^{ x }
function f |^{ x }
function f |^if x; then x; fi
function f |^while x; do x; done
function f |^case x in a) x;; esac
function f |^for i in a; do x; done
function f \⏎^{ x }
{ function f \⏎^}
function f g ^{ x }
{ function f g ^}
function f g ;^{ x }
function f g ;^if x; then x; fi
function f g ;^while x; do x; done
function f g ;^case x in a) x;; esac
function f g ;^for i in a; do x; done
{ function f g ;^}
function f g ⏎^{ x }
function f g ⏎^if x; then x; fi
function f g ⏎^while x; do x; done
function f g ⏎^case x in a) x;; esac
function f g ⏎^for i in a; do x; done
{ function f g ⏎^}
{ function f g (y)^}
function f g (y) ^{ x }
{ function f g (y) ^}
function f g |^{ x }
function f g |^if x; then x; fi
function f g |^while x; do x; done
function f g |^case x in a) x;; esac
function f g |^for i in a; do x; done
function f g \⏎^{ x }
{ function f g \⏎^}
f() ^{ x }
f() ;^{ x }
f() ;^if x; then x; fi
f() ;^while x; do x; done
f() ;^case x in a) x;; esac
f() ;^for i in a; do x; done
f() ⏎^{ x }
f() \⏎^{ x }
f g() ^{ x }
f g() ^if x; then x; fi
f g() ^while x; do x; done
f g() ^case x in a) x;; esac
f g() ^for i in a; do x; done
f g() ;^{ x }
f g() ;^if x; then x; fi
f g() ;^while x; do x; done
f g() ;^case x in a) x;; esac
f g() ;^for i in a; do x; done
f g() ⏎^{ x }
f g() ⏎^if x; then x; fi
f g() ⏎^while x; do x; done
f g() ⏎^case x in a) x;; esac
f g() ⏎^for i in a; do x; done
{ f g() (y)^}
{ f g() (y) ^}
f g() \⏎^{ x }
f g() \⏎^if x; then x; fi
f g() \⏎^while x; do x; done
f g() \⏎^case x in a) x;; esac
f g() \⏎^for i in a; do x; done
f g () ^{ x }
f g () ^if x; then x; fi
f g () ^while x; do x; done
f g () ^case x in a) x;; esac
f g () ^for i in a; do x; done
f g () ;^{ x }
f g () ;^if x; then x; fi
f g () ;^while x; do x; done
f g () ;^case x in a) x;; esac
f g () ;^for i in a; do x; done
f g () ⏎^{ x }
f g () ⏎^if x; then x; fi
f g () ⏎^while x; do x; done
f g () ⏎^case x in a) x;; esac
f g () ⏎^for i in a; do x; done
{ f g () (y)^}
{ f g () (y) ^}
f g () \⏎^{ x }
f g () \⏎^if x; then x; fi
f g () \⏎^while x; do x; done
f g () \⏎^case x in a) x;; esac
f g () \⏎^for i in a; do x; done
{ x a ^}
x a ;^{ x }
x a ⏎^{ x }
{ x a (y)^}
{ x a (y) ^}
x a & ^{ x }
x a |^{ x }
{ x a \⏎^}
if x; then x; fi ;^{ x }
if x; then x; fi ⏎^{ x }
if x; then x; fi & ^{ x }
if x; then x; fi |^{ x }
{ x; } ;^{ x }
{ x; } ⏎^{ x }
{ x; } & ^{ x }
{ x; } |^{ x }
(x) ;^{ x }
(x) ⏎^{ x }
(x) & ^{ x }
(x) |^{ x }
((1)) ;^{ x }
((1)) ⏎^{ x }
((1)) & ^{ x }
((1)) |^{ x }
[[ a ]] ;^{ x }
[[ a ]] ⏎^{ x }
[[ a ]] & ^{ x }
[[ a ]] |^{ x }
if [[ a ]] ^{ x }
if [[ a ]] ^if x; then x; fi
if [[ a ]] ^while x; do x; done
if [[ a ]] ^case x in a) x;; esac
if [[ a ]] ^for i in a; do x; done
{ if [[ a ]] ^}
{ if [[ a ]] ;^}
{ if [[ a ]] ⏎^}
{ if [[ a ]] (y)^}
{ if [[ a ]] (y) ^}
{ if [[ a ]] & ^}
if [[ a ]] \⏎^{ x }
if [[ a ]] \⏎^if x; then x; fi
if [[ a ]] \⏎^while x; do x; done
if [[ a ]] \⏎^case x in a) x;; esac
if [[ a ]] \⏎^for i in a; do x; done
{ if [[ a ]] \⏎^}
if (x) ^{ x }
if (x) ^if x; then x; fi
if (x) ^while x; do x; done
if (x) ^case x in a) x;; esac
if (x) ^for i in a; do x; done
{ if (x) ^}
{ if (x) ;^}
{ if (x) ⏎^}
{ if (x) (y)^}
{ if (x) (y) ^}
{ if (x) & ^}
if (x) \⏎^{ x }
if (x) \⏎^if x; then x; fi
if (x) \⏎^while x; do x; done
if (x) \⏎^case x in a) x;; esac
if (x) \⏎^for i in a; do x; done
{ if (x) \⏎^}
while ((1)) ^{ x }
while ((1)) ^if x; then x; fi
while ((1)) ^while x; do x; done
while ((1)) ^case x in a) x;; esac
while ((1)) ^for i in a; do x; done
{ while ((1)) ^}
while ((1)) ;^{ x }
while ((1)) ;^if x; then x; fi
while ((1)) ;^case x in a) x;; esac
{ while ((1)) ;^}
while ((1)) ⏎^{ x }
while ((1)) ⏎^if x; then x; fi
while ((1)) ⏎^case x in a) x;; esac
{ while ((1)) ⏎^}
{ while ((1)) (y)^}
{ while ((1)) (y) ^}
while ((1)) & ^{ x }
while ((1)) & ^if x; then x; fi
while ((1)) & ^case x in a) x;; esac
{ while ((1)) & ^}
while ((1)) |^{ x }
while ((1)) |^if x; then x; fi
while ((1)) |^case x in a) x;; esac
while ((1)) \⏎^{ x }
while ((1)) \⏎^if x; then x; fi
while ((1)) \⏎^while x; do x; done
while ((1)) \⏎^case x in a) x;; esac
while ((1)) \⏎^for i in a; do x; done
{ while ((1)) \⏎^}
for ((;;)) ^{ x }
for ((;;)) ^if x; then x; fi
for ((;;)) ^while x; do x; done
for ((;;)) ^case x in a) x;; esac
for ((;;)) ^for i in a; do x; done
{ for ((;;)) ^}
for ((;;)) ;^{ x }
for ((;;)) ;^if x; then x; fi
for ((;;)) ;^while x; do x; done
for ((;;)) ;^case x in a) x;; esac
for ((;;)) ;^for i in a; do x; done
{ for ((;;)) ;^}
for ((;;)) ⏎^{ x }
for ((;;)) ⏎^if x; then x; fi
for ((;;)) ⏎^while x; do x; done
for ((;;)) ⏎^case x in a) x;; esac
for ((;;)) ⏎^for i in a; do x; done
{ for ((;;)) ⏎^}
{ for ((;;)) (y)^}
{ for ((;;)) (y) ^}
for ((;;)) |^{ x }
for ((;;)) |^if x; then x; fi
for ((;;)) |^while x; do x; done
for ((;;)) |^case x in a) x;; esac
for ((;;)) |^for i in a; do x; done
for ((;;)) \⏎^{ x }
for ((;;)) \⏎^if x; then x; fi
for ((;;)) \⏎^while x; do x; done
for ((;;)) \⏎^case x in a) x;; esac
for ((;;)) \⏎^for i in a; do x; done
{ for ((;;)) \⏎^}
repeat 2 ^{ x }
repeat 2 ^do x; done
repeat 2 ^if x; then x; fi
repeat 2 ^while x; do x; done
repeat 2 ^case x in a) x;; esac
repeat 2 ^for i in a; do x; done
{ repeat 2 ^}
repeat 2 ;^{ x }
repeat 2 ;^do x; done
repeat 2 ⏎^{ x }
repeat 2 ⏎^do x; done
{ repeat 2 (y)^}
{ repeat 2 (y) ^}
repeat 2 |^{ x }
repeat 2 \⏎^{ x }
repeat 2 \⏎^do x; done
repeat 2 \⏎^if x; then x; fi
repeat 2 \⏎^while x; do x; done
repeat 2 \⏎^case x in a) x;; esac
repeat 2 \⏎^for i in a; do x; done
{ repeat 2 \⏎^}
{ local a ^}
local a ;^{ x }
local a ⏎^{ x }
{ local a (y)^}
{ local a (y) ^}
local a & ^{ x }
local a |^{ x }
{ local a \⏎^}
{ a=(b) ^}
a=(b) ;^{ x }
a=(b) ⏎^{ x }
a=(b) |^{ x }
{ a=(b) \⏎^}
>f ^{ x }
>f ^if x; then x; fi
>f ^while x; do x; done
>f ^case x in a) x;; esac
>f ^for i in a; do x; done
{ >f ^}
>f ;^{ x }
>f ⏎^{ x }
{ >f (y)^}
{ >f (y) ^}
>f |^{ x }
>f \⏎^{ x }
>f \⏎^if x; then x; fi
>f \⏎^while x; do x; done
>f \⏎^case x in a) x;; esac
>f \⏎^for i in a; do x; done
{ >f \⏎^}
{ x >f ^}
x >f ;^{ x }
x >f ⏎^{ x }
{ x >f (y)^}
{ x >f (y) ^}
x >f & ^{ x }
x >f |^{ x }
{ x >f \⏎^}
"""

const
  BashReservedForms* = parseForms(BothForms & BashForms)
  ZshReservedForms* = parseForms(BothForms & ZshForms)
