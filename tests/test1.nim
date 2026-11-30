import std/[unittest, os, xmltree, strtabs,
        sequtils, json, options, strutils]
import pkg/openparser/html

include ../src/tim/engine/transformers
import pkg/vancode/interpreter/[ast, codegen, chunk, sym, vm, value, resolver]

import ../src/tim/engine/[errors, parser]
import ../src/tim/engine/stdlib/[libsystem]
import ../src/tim/meta/cliutils

from ../src/tim/meta/initializer import declareGlobals

proc parserCallback(astProgram: var Ast, path: string, resolver: FileResolver) =
  parser.parseScript(astProgram, readFile(path), path)

proc toHtml(id, code: string, localData, globalData = newJObject()): string =

  var astTree: Ast
  parser.parseScript(astTree, code, id)

  var mainChunk = newChunk(id)
  var script = newScript(mainChunk)
  var module = newModule(id, some(id))

  # load standard library modules
  let systemModule = libsystem.loadLibrary(script)
  module.load(systemModule)

  script.stdpos = script.procs.high # start after stdlib procs
  
  var compiler = codegen.initCompiler(script, module, mainChunk, nil, nil, parserCallback)
  compiler.declareGlobals()
  compiler.genScript(program = astTree, includePath = some(getCurrentDir()))

  let vmm = newVM()
  return $(vmm.interpret(script, mainChunk, localData = localData, globalData = globalData))

suite "Basics":
  test "simple template":
    let samplecode= """
div.container > div.row > div.col-12
  "Tim Engine is Awesome!"
"""
    assert toHtml("test1", samplecode) ==
      """<div class="container"><div class="row"><div class="col-12">Tim Engine is Awesome!</div></div></div>"""
  
  test "text elements":
    let samplecode = """
h1: "Hello World!"
  span: "This span is inside the h1 element"
"""
    assert toHtml("test2", samplecode) ==
      """<h1>Hello World!<span>This span is inside the h1 element</span></h1>"""
  
  test "attributes and nesting":
    let samplecode = """
a#my-link.btn.btn-primary href="https://example.com"
  target="_blank" title="Example Link": "Click me!"
"""
    assert toHtml("test3", samplecode) ==
      """<a id="my-link" href="https://example.com" target="_blank" title="Example Link" class="btn btn-primary">Click me!</a>"""
  
  test "dynamic data":
    let samplecode = """
p: "Hello, " & $this["name"] & "!"
"""
    let localData = newJObject()
    localData["name"] = newJString("Tim")
    assert toHtml("test4", samplecode, localData) ==
      """<p>Hello, Tim!</p>"""
  test "conditionals":
    let samplecode = """
if $this["isLoggedIn"] == true:
  p: "Welcome back, " & $this["username"] & "!"
else:
  p: "Please log in to continue."
"""
    let localData = newJObject()
    localData["isLoggedIn"] = newJBool(true)
    localData["username"] = newJString("Tim")
    
    assert toHtml("test5", samplecode, localData) ==
      """<p>Welcome back, Tim!</p>"""
    
    # Test the else branch
    localData["isLoggedIn"] = newJBool(false)
    assert toHtml("test5", samplecode, localData) ==
      """<p>Please log in to continue.</p>"""

    test "loops":
      let samplecode = """
ul
  for $item in $this["items"]:
    li: $item
"""
      var localData = newJObject()
      localData["items"] = newJArray()
      for x in [newJString("Item 1"), newJString("Item 2"), newJString("Item 3")]:
        localData["items"].add(x)
      assert toHtml("test6", samplecode, localData) ==
        """<ul><li>Item 1</li><li>Item 2</li><li>Item 3</li></ul>"""

    test "error handling":
      let samplecode = """
p: "This will cause an error: " & $this["undefinedKey"]
"""
      try:
        discard toHtml("test7", samplecode)
        doAssert false, "Expected an error due to undefined key, but no error was raised."
      except KeyError as e:
        # this is not a code generation error, but a runtime error due  to
        # accessing an undefined key in the JSON storage, so a KeyError is expected
        assert e.msg == "key not found: undefinedKey"

    test "unclosed brace block is a parse error":
      let samplecode = """
ul
  for $item in ["views", "layouts", "partials"] {
    li: $item
"""
      try:
        discard toHtml("test7b", samplecode)
        doAssert false, "Expected a parse error for unclosed `{`, but none was raised."
      except TimParserError as e:
        assert "unclosed" in e.msg

    test "unclosed double quote is a parse error":
      let samplecode = """
head
  title: "Tim Engine is Awesome!
body
  p: "hi"
"""
      try:
        discard toHtml("test7c", samplecode)
        doAssert false, "Expected a parse error for unclosed `\"`, but none was raised."
      except TimParserError as e:
        assert "unterminated string literal" in e.msg

    test "unclosed quote at EOF is a parse error":
      try:
        discard toHtml("test7d", "p: \"oops")
        doAssert false, "Expected a parse error for unclosed `\"` at EOF, but none was raised."
      except TimParserError as e:
        assert "unterminated string literal" in e.msg

    test "backslash-newline is kept as newline in strings":
      let samplecode = "p: \"a\\\nbc\"\n"
      assert toHtml("test7e", samplecode) == "<p>a\nbc</p>"

    test "template echo is capturable via stdoutHook":
      var captured: seq[string] = @[]
      stdoutHook = proc(msg: string) = captured.add(msg)
      try:
        let samplecode = """
echo "Hello, World!"
echo 42
p: "hi"
"""
        assert toHtml("test7f", samplecode) == "<p>hi</p>"
        assert captured == @["Hello, World!", "42"]
      finally:
        stdoutHook = nil

    test "html comments":
      let samplecode = """
div.container
  <!-- This is an HTML comment -->
  p: "Hello"
"""
      let html = toHtml("test8", samplecode)
      doAssert "<!-- This is an HTML comment -->" in html

suite "Named arguments":
  test "fn call with named args":
    let samplecode = """
fn greet(name: string = "Tim", age: int = 30): string =
  return "hi " & $name & " age " & $age
p: greet(name="Bob", age=40)
p: greet(age=50)
p: greet("Ann")
"""
    assert toHtml("named1", samplecode) ==
      """<p>hi Bob age 40</p><p>hi Tim age 50</p><p>hi Ann age 30</p>"""

  test "macro call with named args":
    let samplecode = """
macro card(title: string = "T", color: string = "#fff") =
  div style="color:" & $color
    p: $title
@card($title="Hi", $color="#111")
@card("Hey")
"""
    assert toHtml("named2", samplecode) ==
      """<div style="color:#111"><p>Hi</p></div><div style="color:#fff"><p>Hey</p></div>"""

  test "macro call with kebab-case named args":
    let samplecode = """
macro box(background-color: string = "#fff") =
  div style="background-color:" & $background-color
    @statement
@box($background-color="#123"):
  p: "in box"
"""
    assert toHtml("named3", samplecode) ==
      """<div style="background-color:#123"><p>in box</p></div>"""

  test "single trailing element stays a statement":
    let samplecode = """
macro wrap2*() =
  div class="wrap"
    @statement
@wrap2():
  p: "only child"
"""
    assert toHtml("named4", samplecode) ==
      """<div class="wrap"><p>only child</p></div>"""

suite "Inline nesting with >":
  test "macro chain claims trailing block like nested form":
    let defs = """
macro wrap() =
  div class="w"
    @statement
macro inner() =
  div class="i"
    @statement
"""
    let nested = defs & """
@wrap():
  @inner():
    p: "hi"
"""
    let chained = defs & """
@wrap > @inner
  p: "hi"
"""
    assert toHtml("gt-nested", nested) ==
      """<div class="w"><div class="i"><p>hi</p></div></div>"""
    assert toHtml("gt-chained", chained) == toHtml("gt-nested", nested)

  test "chained macros with args and named args":
    let samplecode = """
macro wrap(cls: string = "w") =
  div class=$cls
    @statement
macro inner() =
  div class="i"
    @statement
@wrap($cls="w") > @inner()
  p: "one"
  p: "two"
"""
    assert toHtml("gt-args", samplecode) ==
      """<div class="w"><div class="i"><p>one</p><p>two</p></div></div>"""

  test "triple chain nests to the deepest node":
    let samplecode = """
macro a() =
  div class="a"
    @statement
macro b() =
  div class="b"
    @statement
macro c() =
  div class="c"
    @statement
@a > @b > @c
  p: "deep"
"""
    assert toHtml("gt-triple", samplecode) ==
      """<div class="a"><div class="b"><div class="c"><p>deep</p></div></div></div>"""

  test "sibling after a chain stays a sibling":
    let samplecode = """
macro wrap() =
  div class="w"
    @statement
macro inner() =
  div class="i"
    @statement
@wrap > @inner
  p: "kid"
p: "sibling"
"""
    assert toHtml("gt-sibling", samplecode) ==
      """<div class="w"><div class="i"><p>kid</p></div></div><p>sibling</p>"""

  test "mixed macro and element chains":
    let samplecode = """
macro wrap() =
  div class="w"
    @statement
macro leaf(content: string = "") =
  span: $content
  @statement
@wrap > div.mid
  p: "in-mid"
div.out > @leaf("mixed")
  p: "after-mixed"
"""
    assert toHtml("gt-mixed", samplecode) ==
      """<div class="w"><div class="mid"><p>in-mid</p></div></div>""" &
      """<div class="out"><span>mixed</span><p>after-mixed</p></div>"""

  test "leaf children of a chain stay siblings":
    let samplecode = """
macro wrap() =
  div class="w"
    @statement
macro inner() =
  div class="i"
    @statement
macro leaf(content: string = "") =
  span: $content
@wrap > @inner
  @leaf("one")
  @leaf("two")
"""
    assert toHtml("gt-leaves", samplecode) ==
      """<div class="w"><div class="i"><span>one</span><span>two</span></div></div>"""

  test "> stays a comparison in expressions":
    # `>` is only nesting after `@macro` / element tags; in expression
    # position (`echo`, `var`, element content) it remains greater-than.
    let samplecode = """
fn getNumber(n: int): int =
  return $n
var x = getNumber(2) > getNumber(4)
var y = getNumber(4) > getNumber(2)
p: $x
p: $y
p: getNumber(2) > getNumber(1)
"""
    assert toHtml("gt-cmp", samplecode) ==
      """<p>false</p><p>true</p><p>true</p>"""

suite "Macro call-site attributes":
  test "caller class, id and custom attrs merge into first element":
    let samplecode = """
macro container() =
  div.container
    @statement
@container#someId.d-none attr="ok":
  p: "hi"
"""
    assert toHtml("csa-basic", samplecode) ==
      """<div id="someId" attr="ok" class="container d-none"><p>hi</p></div>"""

  test "caller id wins over macro id":
    let samplecode = """
macro container() =
  div.container#macroId
    @statement
@container#callerId:
  p: "hi"
"""
    assert toHtml("csa-id", samplecode) ==
      """<div id="callerId" class="container"><p>hi</p></div>"""

  test "caller custom attr overrides, new keys append":
    let samplecode = """
macro container() =
  div.container role="main" data-x="1"
    @statement
@container role="dialog" title="t":
  p: "hi"
"""
    assert toHtml("csa-custom", samplecode) ==
      """<div role="dialog" data-x="1" title="t" class="container"><p>hi</p></div>"""

  test "attrs combine with macro args":
    let samplecode = """
macro box(title: string = "T") =
  div.box#mid
    h1: $title
@box#extra.hi($title="Hey"):
  p: "x"
"""
    assert toHtml("csa-args", samplecode) ==
      """<div id="extra" class="box hi"><h1>Hey</h1></div>"""

  test "bare call with only attrs":
    let samplecode = """
macro container() =
  div.container
    @statement
@container#someId.d-none
"""
    assert toHtml("csa-bare", samplecode) ==
      """<div id="someId" class="container d-none"></div>"""

  test "dynamic caller class value":
    # Static and dynamic class parts merge into a single attribute in
    # source order, exactly as if written directly on the element.
    let viaCaller = """
macro container() =
  div.container
    @statement
var extra = "d-none"
@container class=$extra:
  p: "hi"
"""
    let direct = """
var extra = "d-none"
div.container class=$extra:
  p: "hi"
"""
    assert toHtml("csa-dyn", viaCaller) ==
      """<div class="container d-none"><p>hi</p></div>"""
    assert toHtml("csa-dyn", viaCaller) == toHtml("csa-dyn-direct", direct)

  test "no root element silently ignores attrs":
    let samplecode = """
macro passthrough() =
  @statement
@passthrough#ghost.gone:
  p: "hi"
"""
    assert toHtml("csa-noelem", samplecode) == """<p>hi</p>"""

  test "chained macros each merge onto their own root":
    let samplecode = """
macro wrap() =
  div class="w"
    @statement
macro inner() =
  div class="i"
    @statement
@wrap#wa.wb > @inner#ia.ib
  p: "deep"
"""
    assert toHtml("csa-chain", samplecode) ==
      """<div id="wa" class="w wb"><div id="ia" class="i ib"><p>deep</p></div></div>"""
