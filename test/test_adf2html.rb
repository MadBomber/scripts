#!/usr/bin/env ruby
# frozen_string_literal: true

require "minitest/autorun"
require_relative "../adf2html"

class TestAdf2Html < Minitest::Test
  def setup = @converter = Adf2Html.new

  def node(type, *content, **attrs) = { "type" => type, "attrs" => attrs.transform_keys(&:to_s), "content" => content }
  def mark(type, **attrs) = { "type" => type, "attrs" => attrs.transform_keys(&:to_s) }
  def text(string, *marks) = { "type" => "text", "text" => string, "marks" => marks.map { it.is_a?(Hash) ? it : mark(it) } }
  def para(*content) = node("paragraph", *content.map { it.is_a?(String) ? text(it) : it })
  def item(*content) = node("listItem", *content)

  def assert_html(expected, *nodes)
    assert_equal expected, @converter.convert(node("doc", *nodes))
  end

  def test_blocks_and_escaping
    assert_html "<h2>A &amp; B</h2>\n<p>&lt;b&gt;</p>\n<hr>", node("heading", text("A & B"), level: 2), para("<b>"), para, node("rule")
  end

  def test_marks_share_tags_and_code_is_innermost
    assert_html "<p><strong>a<code>b</code></strong></p>", para(text("a", "strong"), text("b", "code", "strong"))
    assert_html "<p>H<sub>2</sub>O<sup>2</sup></p>", para("H", text("2", mark("subsup", type: "sub")), "O", text("2", mark("subsup", type: "sup")))
  end

  def test_colors_must_be_hex
    assert_html '<p><span style="color: #ff0000">a</span></p>', para(text("a", mark("textColor", color: "#ff0000")))
    assert_html "<p>a</p>", para(text("a", mark("textColor", color: "red; position: fixed")))
  end

  def test_only_safe_links
    assert_html '<p><a href="https://x.test/?a=1&amp;b=2">a</a></p>', para(text("a", mark("link", href: "https://x.test/?a=1&b=2")))
    assert_html "<p>a</p>", para(text("a", mark("link", href: "javascript:alert(1)")))
    assert_html "<p>javascript:alert(1)</p>", para(node("inlineCard", url: "javascript:alert(1)"))
    assert_html "<em>(attached media: a)</em>", node("media", type: "external", url: "data:x", alt: "a")
  end

  def test_lists
    assert_html "<ul><li>a\n<ul><li>b</li></ul></li></ul>", node("bulletList", item(para("a"), node("bulletList", item(para("b")))))
    assert_html "<ol start=\"3\"><li><p>a</p>\n<p>b</p></li></ol>", node("orderedList", item(para("a"), para("b")), order: 3)
  end

  def test_task_and_decision_lists
    tasks = node("taskList", node("taskItem", text("a"), state: "DONE"), node("taskList", node("taskItem", text("b"), state: "TODO")))
    assert_html "<ul class=\"tasks\"><li><input type=\"checkbox\" disabled checked> a</li>\n<li><ul class=\"tasks\"><li><input type=\"checkbox\" disabled> b</li></ul></li></ul>", tasks
    assert_html '<ul class="decisions"><li><strong>Decision:</strong> go</li></ul>', node("decisionList", node("decisionItem", text("go")))
  end

  def test_panel_expand_quote_and_code
    assert_html '<div class="panel panel-warning"><p>a</p></div>', node("panel", para("a"), panelType: "warning")
    assert_html "<details><summary>T</summary>\n<p>a</p></details>", node("expand", para("a"), title: "T")
    assert_html "<blockquote><p>a</p></blockquote>", node("blockquote", para("a"))
    assert_html "<pre><code class=\"language-ruby\">a &lt; b\n  c</code></pre>", node("codeBlock", text("a < b\n  c"), language: "ruby")
  end

  def test_table_keeps_spans_headers_and_background
    row = node("tableRow", node("tableHeader", para("a|b"), colspan: 2, rowspan: 1), node("tableCell", para("c"), rowspan: 3, background: "#eeeeee"))
    assert_html "<table>\n<tr><th colspan=\"2\">a|b</th><td rowspan=\"3\" style=\"background: #eeeeee\">c</td></tr>\n</table>", node("table", row)
  end

  def test_alignment_and_columns
    assert_html '<p style="text-align: center">a</p>', para("a").merge("marks" => [mark("alignment", align: "center")])
    assert_html "<div class=\"columns\"><div class=\"column\" style=\"flex: 50\"><p>a</p></div></div>", node("layoutSection", node("layoutColumn", para("a"), width: 50))
  end

  def test_inline_nodes
    assert_html '<p><span class="mention">@Ann</span> <span class="status">DONE</span> <time>2026-12-22</time><br>x</p>',
                para(node("mention", id: "1", text: "@Ann"), " ", node("status", text: "DONE"), " ", node("date", timestamp: "1797897600000"), node("hardBreak"), "x")
  end

  def test_media_and_extensions
    assert_html "<figure><img src=\"https://x.test/a.png\" alt=\"\">\n<figcaption>cap</figcaption></figure>", node("mediaSingle", node("media", type: "external", url: "https://x.test/a.png"), node("caption", text("cap")))
    assert_html "<em>(extension: question)</em>", node("extension", extensionKey: "question")
  end

  def test_unknown_types_keep_text_and_warn
    assert_html "<p>kept</p>\n<p>a <strong>b</strong></p>", node("novel", para("kept")), para("a ", node("odd", text("b", "strong", "glow")))
    assert_equal ["unknown node type: \"novel\"", "unknown node type: \"odd\"", "unknown mark type: glow"], @converter.warnings
  end

  def test_page_and_title
    title = Adf2Html.title_for("key" => "X-1", "fields" => { "summary" => "A < B" })
    assert_equal "X-1 — A < B", title
    assert_equal "ADF document", Adf2Html.title_for("type" => "doc")
    page = Adf2Html.page("<p>a</p>", title:)
    assert_includes page, "<title>X-1 — A &lt; B</title>"
    assert_includes page, "<body>\n<p>a</p>\n</body>"
  end
end
