#!/usr/bin/env ruby
# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
load File.expand_path("../jira2html", __dir__)

class TestJira2Html < Minitest::Test
  DOC = { "type" => "doc", "content" => [{ "type" => "paragraph", "content" => [{ "type" => "text", "text" => "body" }] }] }.freeze

  def issue(**fields)
    { "key" => "X-1", "self" => "https://jira.test/rest/api/3/issue/1",
      "fields" => { "summary" => "A < B", "status" => { "name" => "Done" } }.merge(fields.transform_keys(&:to_s)) }
  end

  def render(issue) = Jira2Html.new.render(issue)

  def test_page_has_title_details_and_description
    html = render(issue(description: DOC))
    assert_includes html, "<h1>X-1 — A &lt; B</h1>"
    assert_includes html, '<tr><th>Ticket</th><td><a href="https://jira.test/browse/X-1">X-1</a></td></tr>'
    assert_includes html, "<tr><th>Status</th><td>Done</td></tr>"
    assert_includes html, "<h2>Description</h2>\n<p>body</p>"
  end

  def test_empty_details_are_left_out = refute_includes(render(issue(labels: [])), "Labels")

  def test_issue_without_description = assert_includes(render(issue), "<em>(no description)</em>")

  def test_convert_writes_html_beside_the_json
    Dir.mktmpdir do |dir|
      path = File.join(dir, "X-1.json")
      File.write(path, JSON.generate(issue(description: DOC)))
      Jira2Html.new.convert(path)
      assert_equal %w[X-1.html X-1.json], Dir.children(dir).sort
    end
  end

  def test_jira2md_still_writes_markdown
    assert_equal "a/X-1.md", Jira2Md.new.output_path_for("a/X-1.json")
    assert_includes Jira2Md.new.render(issue), "| Ticket | [X-1](https://jira.test/browse/X-1) |"
  end
end
