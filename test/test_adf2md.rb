#!/usr/bin/env ruby
# frozen_string_literal: true

require "minitest/autorun"
require_relative "../adf2md"

class TestAdf2Md < Minitest::Test
  def setup = @converter = Adf2Md.new

  def node(type, *content, **attrs) = { "type" => type, "attrs" => attrs.transform_keys(&:to_s), "content" => content }
  def text(string, *marks) = { "type" => "text", "text" => string, "marks" => marks.map { it.is_a?(Hash) ? it : { "type" => it } } }
  def para(*content) = node("paragraph", *content.map { it.is_a?(String) ? text(it) : it })
  def item(*content) = node("listItem", *content)
  def cell(string, **attrs) = node("tableCell", para(string), **attrs)
  def link(href) = { "type" => "link", "attrs" => { "href" => href } }

  def assert_md(expected, *nodes)
    assert_equal expected, @converter.convert(node("doc", *nodes))
  end

  def test_blocks_are_separated_by_blank_lines
    assert_md "## Title\n\none\n\n---\n\ntwo", node("heading", text("Title"), level: 2), para("one"), node("rule"), para("two")
  end

  def test_code_is_innermost_whatever_the_mark_order
    assert_md "**`x`**", para(text("x", "strong", "code"))
    assert_md "**`x`**", para(text("x", "code", "strong"))
  end

  def test_neighbours_share_a_mark_and_spaces_move_outside
    assert_md "**a`b`** c", para(text("a", "strong"), text("b", "strong", "code"), text(" ", "strong"), text("c"))
  end

  def test_links_and_html_marks
    assert_md "[a **b**](https://x.test)", para(text("a ", link("https://x.test")), text("b", "strong", link("https://x.test")))
    assert_md "[a](<https://x.test/a b>)", para(text("a", link("https://x.test/a b")))
    assert_md "H<sub>2</sub>O <u>u</u>", para(text("H"), text("2", { "type" => "subsup", "attrs" => { "type" => "sub" } }), text("O "), text("u", "underline"))
  end

  def test_backticks_in_code
    assert_md "`` a`b ``", para(text("a`b", "code"))
    assert_md "````ruby\n```\n````", node("codeBlock", text("```"), language: "ruby")
  end

  def test_nested_lists
    assert_md "- a\n  - b\n- c", node("bulletList", item(para("a"), node("bulletList", item(para("b")))), item(para("c")))
    assert_md "9. a\n\n   more\n10. b", node("orderedList", item(para("a"), para("more")), item(para("b")), order: 9)
  end

  def test_task_and_decision_lists
    tasks = node("taskList", node("taskItem", text("done"), state: "DONE"), node("taskList", node("taskItem", text("sub"), state: "TODO")))
    assert_md "- [x] done\n  - [ ] sub", tasks
    assert_md "- **Decision:** go", node("decisionList", node("decisionItem", text("go"), state: "DECIDED"))
  end

  def test_panel_quote_and_expand
    assert_md "> [!WARNING]\n> a\n>\n> b", node("panel", para("a"), para("b"), panelType: "warning")
    assert_md "> [!NOTE]\n> a", node("panel", para("a"), panelType: "info")
    assert_md "> a", node("blockquote", para("a"))
    assert_md "<details>\n<summary>A &amp; B</summary>\n\nbody\n\n</details>", node("expand", para("body"), title: "A & B")
  end

  def test_table_escapes_pipes_and_breaks_lines
    rows = [node("tableRow", cell("a|b"), cell("c")), node("tableRow", node("tableCell", para("d"), node("codeBlock", text("x\ny"))), cell("e"))]
    assert_md "| a\\|b | c |\n| --- | --- |\n| d<br>`x`<br>`y` | e |", node("table", *rows)
  end

  def test_table_flattens_merged_cells
    rows = [node("tableRow", cell("wide", colspan: 2), cell("h")), node("tableRow", cell("tall", rowspan: 2), cell("1"), cell("2")), node("tableRow", cell("3"), cell("4"))]
    assert_md "| wide |  | h |\n| --- | --- | --- |\n| tall | 1 | 2 |\n|  | 3 | 4 |", node("table", *rows)
  end

  def test_inline_nodes
    assert_md "@Ann `DONE` 2026-12-22 🙂", para(node("mention", id: "1", text: "@Ann"), " ", node("status", text: "DONE"), " ", node("date", timestamp: "1797897600000"), " ", node("emoji", shortName: ":slight_smile:", text: "🙂"))
  end

  def test_cards_media_and_extensions
    assert_md "[https://x.test](https://x.test)", node("blockCard", url: "https://x.test")
    assert_md "_(attached media: a.png)_\n\ncap", node("mediaSingle", node("media", type: "file", id: "1", alt: "a.png"), node("caption", text("cap")))
    assert_md "![a](https://x.test/a.png)", node("mediaSingle", node("media", type: "external", url: "https://x.test/a.png", alt: "a"))
    assert_md "_(extension: question)_", node("extension", extensionKey: "question")
  end

  def test_unknown_types_keep_text_and_warn
    assert_md "kept\n\na **b**", node("novel", para("kept")), para("a ", node("odd", text("b", "strong", "glow")))
    assert_equal ["unknown node type: \"novel\"", "unknown node type: \"odd\"", "unknown mark type: glow"], @converter.warnings
  end

  def test_document_from
    doc = node("doc")
    assert_same doc, Adf2Md.document_from(doc)
    assert_same doc, Adf2Md.document_from("fields" => { "description" => doc })
    assert_same doc, Adf2Md.document_from("versionedRepresentations" => { "description" => { "1" => doc } })
    assert_nil Adf2Md.document_from("fields" => {})
    assert_raises(ArgumentError) { Adf2Md.document_from([]) }
    assert_raises(ArgumentError) { Adf2Md.document_from("a" => 1) }
  end
end
