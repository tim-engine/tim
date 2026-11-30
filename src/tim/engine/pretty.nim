# Tim Engine — opt-in HTML pretty-printer.
#
# Takes minified engine output and returns it indented, without changing
# semantics: tag names, attribute order and text are preserved verbatim
# (unlike a generic DOM round-trip, custom elements and `<script>` bodies
# survive untouched). Whitespace-sensitive (inline/mixed) content is never
# split across lines; only elements whose children are all elements or
# comments get line breaks.

import std/[strutils]

const
  voidTags = ["area", "base", "br", "col", "embed", "hr", "img",
    "input", "link", "meta", "param", "source", "track", "wbr"]
  rawTextTags = ["script", "style", "pre", "textarea"]

type
  PNodeKind = enum pnTag, pnText, pnComment, pnDecl
  PNode = ref object
    case kind: PNodeKind
    of pnTag:
      name: string
      rawOpen: string
      selfClosed: bool
      children: seq[PNode]
    of pnText:
      text: string
    of pnComment, pnDecl:
      raw: string

proc isWs(s: string): bool =
  for c in s:
    if c notin {' ', '\t', '\r', '\n'}: return false
  true

proc findTagEnd(src: string, start: int): int =
  ## Index of the `>` closing the tag opened at `start` (`<` position),
  ## skipping quoted attribute values. Returns -1 when unterminated.
  var i = start + 1
  var quote = '\0'
  while i < src.len:
    let c = src[i]
    if quote != '\0':
      if c == quote: quote = '\0'
    elif c == '"' or c == '\'':
      quote = c
    elif c == '>':
      return i
    inc i
  -1

proc findRawClose(src: string, start: int, tag: string): int =
  ## Index of `<` starting `</tag` (case-insensitive) at or after `start`,
  ## or -1. Used for script/style/pre/textarea bodies.
  let needle = "</" & tag
  var i = start
  while i + needle.len <= src.len:
    if src[i] == '<' and src[i ..< i + needle.len].cmpIgnoreCase(needle) == 0:
      return i
    inc i
  -1

proc parseNodes(src: string, pos: var int, stopTag = ""): seq[PNode] =
  ## Parse siblings until `</stopTag>`, a mismatched close, or EOF.
  result = @[]
  while pos < src.len:
    let c = src[pos]
    if c != '<':
      let start = pos
      while pos < src.len and src[pos] != '<': inc pos
      result.add(PNode(kind: pnText, text: src[start ..< pos]))
      continue
    if pos + 1 >= src.len:
      result.add(PNode(kind: pnText, text: "<"))
      inc pos
      continue
    let nxt = src[pos + 1]
    if nxt != '/' and nxt != '!' and nxt != '?' and not nxt.isAlphaAscii():
      # Not a tag (e.g. `a < b` in text) — keep the `<` as text.
      result.add(PNode(kind: pnText, text: "<"))
      inc pos
      continue
    if src[pos + 1 ..< min(pos + 4, src.len)] == "!--":
      let closeIdx = src.find("-->", pos + 4)
      if closeIdx < 0:
        result.add(PNode(kind: pnComment, raw: src[pos .. ^1]))
        pos = src.len
      else:
        result.add(PNode(kind: pnComment, raw: src[pos .. closeIdx + 2]))
        pos = closeIdx + 3
      continue
    if nxt == '!' or nxt == '?':
      let gt = findTagEnd(src, pos)
      if gt < 0:
        result.add(PNode(kind: pnDecl, raw: src[pos .. ^1]))
        pos = src.len
      else:
        result.add(PNode(kind: pnDecl, raw: src[pos .. gt]))
        pos = gt + 1
      continue
    if nxt == '/':
      var j = pos + 2
      while j < src.len and src[j] in {' ', '\t', '\r', '\n'}: inc j
      let nameStart = j
      while j < src.len and (src[j].isAlphaNumeric() or src[j] in {'-', ':', '_'}): inc j
      let name = src[nameStart ..< j].toLowerAscii()
      let gt = findTagEnd(src, pos)
      pos = if gt < 0: src.len else: gt + 1
      if stopTag.len > 0 and name == stopTag:
        return
      # Stray or mismatched close tag — keep it verbatim so nothing is lost.
      result.add(PNode(kind: pnText, text: "</" & name & ">"))
      continue
    # Opening tag.
    let gt = findTagEnd(src, pos)
    if gt < 0:
      result.add(PNode(kind: pnText, text: src[pos .. ^1]))
      pos = src.len
      continue
    let rawOpen = src[pos .. gt]
    var j = pos + 1
    while j <= gt and not (src[j].isAlphaNumeric() or src[j] in {'-', ':', '_'}): inc j
    let nameStart = j
    while j <= gt and (src[j].isAlphaNumeric() or src[j] in {'-', ':', '_'}): inc j
    let name = src[nameStart ..< j].toLowerAscii()
    var k = gt - 1
    while k > pos and src[k] in {' ', '\t', '\r', '\n'}: dec k
    let selfClosed = src[k] == '/'
    pos = gt + 1
    if name in voidTags or selfClosed:
      result.add(PNode(kind: pnTag, name: name, rawOpen: rawOpen,
        selfClosed: true, children: @[]))
    elif name in rawTextTags:
      let closeIdx = findRawClose(src, pos, name)
      if closeIdx < 0:
        result.add(PNode(kind: pnTag, name: name, rawOpen: rawOpen,
          selfClosed: false, children: @[PNode(kind: pnText,
            text: src[pos .. ^1])]))
        pos = src.len
      else:
        let body = src[pos ..< closeIdx]
        let gt2 = findTagEnd(src, closeIdx)
        pos = if gt2 < 0: src.len else: gt2 + 1
        result.add(PNode(kind: pnTag, name: name, rawOpen: rawOpen,
          selfClosed: false, children: @[PNode(kind: pnText, text: body)]))
    else:
      let children = parseNodes(src, pos, name)
      result.add(PNode(kind: pnTag, name: name, rawOpen: rawOpen,
        selfClosed: false, children: children))

proc hasNonWsText(node: PNode): bool =
  for child in node.children:
    if child.kind == pnText and not child.text.isWs():
      return true
  false

proc hasElementChild(node: PNode): bool =
  for child in node.children:
    if child.kind == pnTag: return true
  false

proc renderCompact(node: PNode): string =
  ## Render a node (and its subtree) on a single line, preserving content.
  case node.kind
  of pnText: result = node.text
  of pnComment, pnDecl: result = node.raw
  of pnTag:
    if node.selfClosed or node.name in voidTags:
      result = node.rawOpen
    else:
      result = node.rawOpen
      for child in node.children: result.add(renderCompact(child))
      result.add("</" & node.name & ">")

proc renderNode(node: PNode, level, indentWidth: int, res: var string) =
  let ind = " ".repeat(level * indentWidth)
  case node.kind
  of pnText:
    if not node.text.isWs(): res.add(ind & node.text & "\n")
  of pnComment, pnDecl:
    res.add(ind & node.raw & "\n")
  of pnTag:
    if node.selfClosed or node.name in voidTags:
      res.add(ind & node.rawOpen & "\n")
    elif node.name in rawTextTags:
      res.add(ind & node.rawOpen)
      for child in node.children: res.add(renderCompact(child))
      res.add("</" & node.name & ">\n")
    elif node.hasNonWsText() or not node.hasElementChild():
      # Inline or mixed content stays on one line: splitting would add
      # whitespace text nodes and change rendering.
      res.add(ind & node.rawOpen)
      for child in node.children: res.add(renderCompact(child))
      res.add("</" & node.name & ">\n")
    else:
      res.add(ind & node.rawOpen & "\n")
      for child in node.children:
        renderNode(child, level + 1, indentWidth, res)
      res.add(ind & "</" & node.name & ">\n")

proc prettyHtml*(html: string, indentWidth = 2): string =
  ## Format minified `html` with one node per line (see module docs).
  if html.strip().len == 0: return ""
  var pos = 0
  let nodes = parseNodes(html, pos)
  for node in nodes:
    renderNode(node, 0, indentWidth, result)
