# Expression grammar for revision `v1`

> This file defines the expression grammar and its evaluation semantics. Under `SCN-13` in `06_scenarios.md`,
> the productions, precedence, types, closed list of errors and checkpoints below are normative. The same rule
> prohibits duplicating the grammar elsewhere. See `README.md` for the status and contents of revision `v1`.
> Normative keywords follow [RFC 2119](https://www.rfc-editor.org/rfc/rfc2119).

The language reads and compares values. Its small scope keeps PHP and Dart behavior reproducible. Of the
candidate languages evaluated, the only one with a complete conformance suite had two partial Dart
implementations.

Document `06` permits expressions in step conditions (`when`) and argument mappings (`input_map` and
`compensate.input_map`).

---

## 1. Productions

The notation is ISO/IEC 14977 EBNF. Comments use `(* … *)`. The parser ignores whitespace between tokens.

```ebnf
Expression   = OrExpr ;
OrExpr       = AndExpr , { "||" , AndExpr } ;
AndExpr      = NotExpr , { "&&" , NotExpr } ;
NotExpr      = { "!" } , Comparison ;
Comparison   = Primary , [ ( "==" | "!=" ) , Primary ] ;
Primary      = "(" , Expression , ")"
             | Missing
             | Reference
             | Literal ;

Missing      = "missing" , "(" , Reference , ")" ;   (* the only function in the language *)

Reference    = ContextRef | StepsRef ;
ContextRef   = "$ctx" , "." , Path ;
StepsRef     = "$steps" , "." , Identifier , "." , Path ;
Path         = Identifier , { "." , Identifier } ;
Identifier   = ( Letter | "_" ) , { Letter | Digit | "_" } ;

Literal      = String | Number | Boolean | Null ;
String       = '"' , { StringChar | Escape } , '"' ;
Escape       = "\" , ( '"' | "\" | "/" | "n" | "t" | "r" ) ;
Number       = [ "-" ] , Digit , { Digit } , [ "." , Digit , { Digit } ] ;
Boolean      = "true" | "false" ;
Null         = "null" ;

Letter       = "A" | … | "Z" | "a" | … | "z" ;
Digit        = "0" | … | "9" ;
```

In ascending precedence, the operators are `||`, `&&`, `!`, then `==` and `!=`. Parentheses explicitly group
expressions.

The parser rejects functions other than `missing`, arithmetic, ordering comparisons, assignment, indexing,
method calls, concatenation and references outside the roots in section 2. Extending the language requires a
new dated revision.

## 2. Data references

There are two roots.

- `$ctx.<path>` reads the scenario run context, for example `$ctx.today` or `$ctx.tenant`.
- `$steps.<id>.<path>` reads a previous step's result by its `<id>`, for example `$steps.extract.text`.

A `<path>` selects object fields separated by dots. Dereferencing an absent path outside `missing(…)` is an
evaluation error. To test presence safely, pass a rooted reference to `missing(…)`.

A step whose failure took the `continue` route has no result (`06_scenarios.md`, `SCN-11`). References to
that step behave as if it never ran.

## 3. Types and operators

Equality between scalar values is strict and performs no type coercion.

- `==` is true exactly when the two scalar operands have the same type and equal values.
- Comparing scalars of different types returns `false`.
- `!=` negates `==`.
- Comparable values are strings, numbers, booleans and `null`. Numbers compare by value, so `0.9 == 0.90` is
true.

The logical operators `&&`, `||` and `!` require boolean operands. Any other evaluated operand raises a type
error. Both binary operators evaluate left to right and skip the right operand when the left determines the
result. This order determines the number of nodes visited and forms part of the contract.

For `==` and `!=`, evaluating a list or object as either operand is a type error. This includes mixed
scalar/collection comparisons and references to the same collection. Short-circuit evaluation can skip the
comparison.

## 4. Evaluation errors

The following list is closed.

1. Dereferencing an absent path outside `missing(…)`.
2. a type error in a logical operand, equality operand, or boolean `when` result;
3. A syntax error during parsing.
4. Exceeding an evaluator limit (`06_scenarios.md`, `SCN-16`…`SCN-19`).

All four are technical step failures routed through `on_technical_fail` (`06_scenarios.md`, `SCN-6`,
`SCN-21`).

Evaluation walks the parse tree (`06_scenarios.md`, `SCN-14`). The contract does not permit falling back to
dynamic execution in the host language.

## 5. Conformance checkpoints

Each row specifies a required outcome and has a corresponding corpus vector. All rows use the following
context.

```
$ctx = {
  "today":  "2026-09-03",
  "tenant": "acme",
  "flag":   true,
  "draft":  { "status": "ready", "items": 3, "parent": null }
}
$steps = {
  "extract": { "text": "…", "confidence": 0.9, "ok": true },
  "clarify": { "answered": false }
}
($ctx.optional and $steps.review are absent)
```

| # | Expression | Result | What it checks |
|:--|:--|:--|:--|
| E1 | `$ctx.today == "2026-09-03"` | `true` | The `$ctx` root, string literal and `==` |
| E2 | `$ctx.draft.status == "ready"` | `true` | Nested path |
| E3 | `$steps.extract.confidence == 0.9` | `true` | The `$steps` root and numeric literal |
| E4 | `$ctx.draft.status != "sent"` | `true` | `!=` |
| E5 | `$ctx.flag && $steps.extract.ok` | `true` | `&&` with boolean values from data |
| E6 | `!$steps.clarify.answered` | `true` | Negation of `false` with `!` |
| E7 | `$ctx.draft.items == 3 \|\| $ctx.flag` | `true` | Short-circuit `\|\|` |
| E8 | `missing($ctx.optional)` | `true` | `missing` on an absent path |
| E9 | `missing($ctx.today)` | `false` | `missing` on an existing path |
| E10 | `$ctx.draft.parent == null` | `true` | The `null` literal |
| E11 | `(missing($steps.review.done) \|\| $ctx.flag) && !$steps.clarify.answered` | `true` | Parenthesized combination |
| E12 | `$ctx.today == 2026` | `false` | Strict comparison across scalar types |
| E13 | `$ctx.optional == "x"` | Evaluation error (technical failure) | Absent path outside `missing` |
| E14 | `$ctx.draft.items && true` | Type error (technical failure) | Number used with `&&` |
| E15 | `$ctx.today == exec("id")` | Syntax error (technical failure) | The parser rejects calls outside the grammar |

E1–E11 cover every grammar construct. E12 checks the absence of type coercion. E13 and E14 check both data
error categories. E15 checks the prohibition on compilation (`06_scenarios.md`, `SCN-15`): an expression
outside the grammar never reaches evaluation.
