#!/usr/bin/env ruby
# frozen_string_literal: true
#
# adf2html.rb — convert Atlassian Document Format (ADF) JSON to HTML.
#
# Usage:
#   adf2html.rb [options] [FILE]
#
# Options:
#   -o, --output FILE  write the HTML to FILE instead of STDOUT
#   -f, --fragment     write only the converted content, without the page around it
#   -h, --help         show this help
#
# FILE (default: STDIN) is either a bare ADF document ({"type": "doc", ...}) or
# a Jira issue as returned by /rest/api/3/issue, whose description is converted.
# The output is a complete page with a small stylesheet, unless --fragment is given.
#
# It walks the document the same way as adf2md.rb, which it builds on, but keeps
# what markdown cannot show: merged and colored cells, text colors, alignment
# and side-by-side columns. Attached media and apps/extensions are placeholders,
# as they are in adf2md.rb.
#
# All text is escaped. Only web, mail and phone addresses become links, so a
# javascript: address in a document is shown as plain text.
#
# As a library:
#   require_relative "adf2html"
#   converter = Adf2Html.new
#   converter.convert(adf_hash)  # => HTML fragment String
#   converter.warnings           # => ["unknown node type: foo"]

require "cgi/escape"
require_relative "adf2md"

class Adf2Html < Adf2Md
  # Outermost first.
  MARK_ORDER = %w[link backgroundColor textColor subsup underline strong em strike code].freeze

  DROPPED_MARKS = (Adf2Md::DROPPED_MARKS - MARK_ORDER).freeze

  MARK_TAGS = { "underline" => "u", "strong" => "strong", "em" => "em", "strike" => "s", "code" => "code" }.freeze

  PANEL_TYPES = %w[info note tip warning error success custom].freeze

  LINK_PATTERN  = /\A(?:https?:|mailto:|tel:)/i
  IMAGE_PATTERN = /\Ahttps?:/i
  COLOR_PATTERN = /\A#\h{3,8}\z/

  STYLESHEET = <<~CSS
    body { font: 16px/1.5 system-ui, sans-serif; color: #172b4d; background: #fff; max-width: 60rem; margin: 2rem auto; padding: 0 1rem; }
    a { color: #0052cc; }
    code, pre { font-family: ui-monospace, Menlo, monospace; font-size: .9em; background: #f1f2f4; border-radius: 3px; }
    code { padding: .1em .3em; }
    pre { padding: .75rem 1rem; overflow-x: auto; }
    pre code { padding: 0; font-size: inherit; }
    table { border-collapse: collapse; margin: 1rem 0; }
    th, td { border: 1px solid #c1c7d0; padding: .4rem .6rem; text-align: left; vertical-align: top; }
    th { background: #f4f5f7; }
    blockquote { margin: 1rem 0; padding-left: 1rem; border-left: 3px solid #c1c7d0; }
    img { max-width: 100%; }
    .panel { margin: 1rem 0; padding: .25rem 1rem; border-left: 4px solid #0052cc; background: #e9f2ff; }
    .panel-note { border-color: #6554c0; background: #f3f0ff; }
    .panel-tip, .panel-success { border-color: #1f845a; background: #dcfff1; }
    .panel-warning { border-color: #cf9f02; background: #fff7d6; }
    .panel-error { border-color: #c9372c; background: #ffeceb; }
    .columns { display: flex; gap: 1.5rem; }
    .column { flex: 1; min-width: 0; }
    .tasks, .tasks ul { list-style: none; padding-left: 1.25rem; }
    .status { padding: .1em .4em; border-radius: 3px; background: #dfe1e6; font-size: .8em; font-weight: 600; }
    .mention { color: #0052cc; }
  CSS

  # Wraps a converted fragment in a complete page.
  def self.page(fragment, title:)
    <<~HTML
      <!DOCTYPE html>
      <html lang="en">
      <head>
      <meta charset="utf-8">
      <meta name="viewport" content="width=device-width, initial-scale=1">
      <title>#{CGI.escapeHTML(title)}</title>
      <style>
      #{STYLESHEET}</style>
      </head>
      <body>
      #{fragment}
      </body>
      </html>
    HTML
  end

  # A Jira issue's key and summary; a bare document has no title of its own.
  def self.title_for(json)
    title = [json["key"], json.dig("fields", "summary")].compact.join(" — ")
    title.empty? ? "ADF document" : title
  end

  # --- blocks: each returns HTML with no trailing newline ----------------------

  def blocks(nodes) = render_groups(nodes).map(&:last).join("\n")

  def block(node)
    content = children(node)
    case node["type"]
    when "paragraph"              then paragraph(node)
    when "heading"                then heading(node)
    when "bulletList"             then tag("ul", list_items(content))
    when "orderedList"            then ordered_list(node)
    when "taskList"               then tag("ul", task_items(content), class: "tasks")
    when "decisionList"           then tag("ul", list_items(content, prefix: "<strong>Decision:</strong> "), class: "decisions")
    when "blockquote"             then tag("blockquote", blocks(content))
    when "panel"                  then panel(node)
    when "expand", "nestedExpand" then expand(node)
    when "codeBlock"              then code_block(node)
    when "rule"                   then "<hr>"
    when "table"                  then table(node)
    when "media"                  then media(node)
    when "mediaSingle"            then tag("figure", blocks(content))
    when "caption"                then tag("figcaption", inline(content))
    when "blockCard", "embedCard" then tag("p", card(node))
    when "layoutSection"          then tag("div", blocks(content), class: "columns")
    when "layoutColumn"           then layout_column(node)
    when "extension", "bodiedExtension", "syncBlock" then extension(node)
    when *CONTAINER_TYPES         then blocks(content)
    else
      unknown(node)
      content.empty? ? h(attr(node, "text")) : blocks(content)
    end
  end

  def paragraph(node)
    content = inline(children(node)).strip
    content.empty? ? "" : tag("p", content, style: block_style(node))
  end

  def heading(node)
    tag("h#{attr(node, "level").to_i.clamp(1, 6)}", inline(children(node)).strip, style: block_style(node))
  end

  # Alignment and indentation are marks on the block itself.
  def block_style(node)
    Array(node["marks"]).filter_map do |mark|
      case mark["type"]
      when "alignment"   then "text-align: #{mark.dig("attrs", "align") == "center" ? "center" : "right"}"
      when "indentation" then "margin-left: #{mark.dig("attrs", "level").to_i * 2}rem"
      end
    end.join("; ")
  end

  def list_items(items, prefix: "")
    items.map { |item| tag("li", prefix + item_body(item)) }.join("\n")
  end

  def ordered_list(node)
    first = (attr(node, "order") || 1).to_i
    tag("ol", list_items(children(node)), start: (first unless first == 1))
  end

  # A taskList nests as a sibling of the items, so it gets an item of its own.
  def task_items(items)
    items.map do |item|
      next tag("li", block(item)) if item["type"] == "taskList"

      checked = attr(item, "state") == "DONE" ? " checked" : ""
      tag("li", "<input type=\"checkbox\" disabled#{checked}> #{item_body(item)}")
    end.join("\n")
  end

  # The body of a list item or table cell. An only paragraph loses its <p>,
  # which would add space around the text, unless it is styled.
  def item_body(item)
    nodes = children(item)
    paragraphs, = nodes.partition { |node| node["type"] == "paragraph" }
    return blocks(nodes) if paragraphs.size != 1 || !block_style(paragraphs.first).empty?

    blocks(nodes.flat_map { |node| node["type"] == "paragraph" ? children(node) : [node] })
  end

  def panel(node)
    type = attr(node, "panelType")
    type = "info" unless PANEL_TYPES.include?(type)
    tag("div", blocks(children(node)), class: "panel panel-#{type}")
  end

  def expand(node)
    title = attr(node, "title").to_s.strip
    title = "Details" if title.empty?
    tag("details", "#{tag("summary", h(title))}\n#{blocks(children(node))}")
  end

  def code_block(node)
    language = attr(node, "language").to_s
    tag("pre", tag("code", h(plain_text(node)), class: ("language-#{language}" unless language.empty?)))
  end

  def layout_column(node)
    width = attr(node, "width")
    tag("div", blocks(children(node)), class: "column", style: ("flex: #{width}" if width.is_a?(Numeric)))
  end

  def media(node)
    alt = attr(node, "alt").to_s
    url = attr(node, "url").to_s
    return tag("img", nil, src: url, alt: alt) if url.match?(IMAGE_PATTERN)

    placeholder(alt.empty? ? "attached media" : "attached media: #{alt}")
  end

  def card(node)
    url  = attr(node, "url") || node.dig("attrs", "data", "url")
    name = node.dig("attrs", "data", "name") || url
    url ? link(url, h(name)) : placeholder(name || "card without a link")
  end

  def extension(node)
    body = blocks(children(node))
    return body unless body.empty?

    text = attr(node, "text").to_s
    text.empty? ? placeholder([node["type"], attr(node, "extensionKey")].compact.join(": ")) : h(text)
  end

  # --- tables ------------------------------------------------------------------

  def table(node)
    rows = children(node).map { |row| tag("tr", children(row).map { |cell| table_cell(cell) }.join) }
    rows.empty? ? "" : tag("table", "\n#{rows.join("\n")}\n")
  end

  def table_cell(cell)
    background = attr(cell, "background").to_s
    tag(cell["type"] == "tableHeader" ? "th" : "td", item_body(cell),
        colspan: span(cell, "colspan"), rowspan: span(cell, "rowspan"),
        style: ("background: #{background}" if background.match?(COLOR_PATTERN)))
  end

  # A span of 1 is the default, so it needs no attribute.
  def span(cell, name)
    count = attr(cell, name).to_i
    count if count > 1
  end

  # --- inline ------------------------------------------------------------------

  def inline_node(node)
    case node["type"]
    when "hardBreak"       then "<br>"
    when "mention"         then tag("span", h(mention_name(node)), class: "mention")
    when "emoji"           then h(attr(node, "text") || attr(node, "shortName"))
    when "inlineCard"      then card(node)
    when "status"          then tag("span", h(attr(node, "text")), class: "status")
    when "date"            then tag("time", h(date(attr(node, "timestamp"))))
    when "placeholder"     then placeholder(attr(node, "text"))
    when "mediaInline"     then media(node)
    when "inlineExtension" then extension(node)
    else
      unknown(node)
      children(node).empty? ? h(attr(node, "text")) : inline(children(node))
    end
  end

  def mention_name(node)
    name = attr(node, "text") || attr(node, "displayName") || attr(node, "id")
    "@#{name.to_s.delete_prefix("@")}"
  end

  def text_run(nodes)
    apply_marks(nodes.map { |node| [h(node["text"]), ordered_marks(node["marks"])] })
  end

  # Keeps the marks HTML can show, outermost first.
  def ordered_marks(marks)
    known, others = Array(marks).partition { |mark| MARK_ORDER.include?(mark["type"]) }
    others.each { |mark| warn_once("unknown mark type: #{mark["type"]}") unless DROPPED_MARKS.include?(mark["type"]) }
    known.sort_by { |mark| MARK_ORDER.index(mark["type"]) }
  end

  # html is already escaped.
  def wrap(mark, html)
    type = mark["type"]
    case type
    when "link"            then link(mark.dig("attrs", "href"), html)
    when "subsup"          then tag(mark.dig("attrs", "type") == "sup" ? "sup" : "sub", html)
    when "textColor"       then colored(html, "color", mark.dig("attrs", "color"))
    when "backgroundColor" then colored(html, "background", mark.dig("attrs", "color"))
    else tag(MARK_TAGS.fetch(type), html)
    end
  end

  def colored(html, property, color)
    color.to_s.match?(COLOR_PATTERN) ? tag("span", html, style: "#{property}: #{color}") : html
  end

  def link(url, html) = url.to_s.match?(LINK_PATTERN) ? tag("a", html, href: url) : html

  # --- helpers -----------------------------------------------------------------

  def h(text) = CGI.escapeHTML(text.to_s)

  # content is HTML, or nil for a tag that has no closing tag. Attribute values
  # are escaped; nil ones, and an empty class or style, are left out.
  def tag(name, content, **attributes)
    attributes = attributes.reject { |key, value| value.nil? || (value == "" && %i[class style].include?(key)) }
    opening = "<#{name}#{attributes.map { |key, value| " #{key}=\"#{h(value)}\"" }.join}>"
    content.nil? ? opening : "#{opening}#{content}</#{name}>"
  end

  def placeholder(text) = tag("em", "(#{h(text)})")

  # --- command line ------------------------------------------------------------

  # Returns [options, paths]. Prints help and exits for --help.
  def self.parse_options(argv)
    options = { output: nil, fragment: false }
    parser = OptionParser.new do |o|
      o.banner = "usage: adf2html.rb [options] [FILE]"
      o.separator "  FILE is an ADF document or a Jira issue, as JSON (default: STDIN)"
      o.separator ""
      o.on("-o", "--output FILE", "write HTML to FILE instead of STDOUT") { |path| options[:output] = path }
      o.on("-f", "--fragment", "write only the content, without the page around it") { options[:fragment] = true }
      o.on("-h", "--help", "show this help") { puts o; exit }
    end
    paths = parser.parse(argv)
    abort "adf2html: give one FILE at a time\n#{parser}" if paths.size > 1
    [options, paths]
  rescue OptionParser::ParseError => e
    abort "adf2html: #{e.message}\n#{parser}"
  end

  def self.run(argv)
    options, paths = parse_options(argv)
    json     = JSON.parse(paths.empty? || paths.first == "-" ? $stdin.read : File.read(paths.first))
    document = document_from(json)
    abort "adf2html: the issue has no description" if document.nil?

    converter = new
    fragment  = converter.convert(document)
    html      = options[:fragment] ? "#{fragment}\n" : page(fragment, title: title_for(json))
    # Not Kernel#warn: RUBYOPT=-W0 silences it.
    converter.warnings.each { |message| $stderr.puts "adf2html: #{message}" }
    options[:output] ? File.write(options[:output], html) : print(html)
  rescue JSON::ParserError, ArgumentError, SystemCallError => e
    abort "adf2html: #{e.message}"
  end
end

Adf2Html.run(ARGV) if __FILE__ == $PROGRAM_NAME
