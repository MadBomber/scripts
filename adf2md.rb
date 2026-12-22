#!/usr/bin/env ruby
# frozen_string_literal: true
#
# adf2md.rb — convert Atlassian Document Format (ADF) JSON to markdown.
#
# Usage:
#   adf2md.rb [options] [FILE]
#
# Options:
#   -o, --output FILE  write the markdown to FILE instead of STDOUT
#   -h, --help         show this help
#
# FILE (default: STDIN) is either a bare ADF document ({"type": "doc", ...}) or
# a Jira issue as returned by /rest/api/3/issue, whose description is converted.
# For a whole ticket (title, metadata table, description) use jira2md.
#
# ADF that markdown has no equivalent for:
#   panel            GitHub alert (> [!WARNING])
#   expand           <details> with the title as its <summary>
#   underline, sub/superscript   <u>, <sub>, <sup>
#   colors, alignment, font size dropped
#   column layouts   one column after another
#   merged cells     text in the first cell, the rest left blank
#   attached media   a placeholder with the file name (ADF holds only an ID)
#   apps/extensions  a placeholder naming the extension
#
# A node type this script does not know keeps its text and is reported on
# STDERR. Text is not escaped, so markdown typed into Jira stays markdown.
#
# As a library:
#   require_relative "adf2md"
#   converter = Adf2Md.new
#   converter.convert(adf_hash)  # => markdown String
#   converter.warnings           # => ["unknown node type: foo"]

require "json"
require "optparse"

class Adf2Md
  INLINE_TYPES = %w[text hardBreak mention emoji inlineCard status date placeholder
                    mediaInline inlineExtension].freeze
  LIST_TYPES   = %w[bulletList orderedList taskList decisionList].freeze

  # Nodes that only group other blocks.
  CONTAINER_TYPES = %w[doc layoutSection layoutColumn mediaSingle mediaGroup listItem caption
                       bodiedSyncBlock].freeze

  # Outermost first. Code must be innermost: markdown is literal inside backticks.
  MARK_ORDER = %w[link subsup underline strong em strike code].freeze

  # Marks that only affect appearance or editor bookkeeping.
  DROPPED_MARKS = %w[alignment annotation backgroundColor border breakout dataConsumer fontSize
                     fragment indentation textColor].freeze

  ALERTS = { "tip" => "TIP", "success" => "TIP", "warning" => "WARNING", "error" => "CAUTION" }.freeze

  attr_reader :warnings

  # Picks the ADF document out of parsed JSON: the document itself, or a Jira
  # issue's description. Returns nil for an issue without a description.
  def self.document_from(json)
    raise ArgumentError, "expected a JSON object" unless json.is_a?(Hash)
    return json if json["type"] == "doc"

    unless json["fields"].is_a?(Hash) || json["versionedRepresentations"].is_a?(Hash)
      raise ArgumentError, "neither an ADF document nor a Jira issue"
    end

    json.dig("fields", "description") ||
      json.dig("versionedRepresentations", "description")&.values&.last
  end

  def initialize
    @warnings = []
  end

  # Converts one ADF node (usually a doc) to markdown, without a trailing newline.
  def convert(node)
    raise ArgumentError, "expected an ADF node, got #{node.class}" unless node.is_a?(Hash)

    @warnings = []
    blocks([node]).strip
  end

  # --- blocks: each returns markdown with no trailing newline ----------------

  # Joins sibling nodes with blank lines. A run of inline nodes forms one
  # paragraph, because some blocks (taskItem, caption) hold text directly.
  def blocks(nodes)
    render_groups(nodes).map(&:last).join("\n\n")
  end

  # Returns [[type, markdown], ...] for the siblings that produced any output.
  def render_groups(nodes)
    groups = Array(nodes).chunk_while { |a, b| inline?(a) && inline?(b) }
    groups.map { |group| [group.first["type"], inline?(group.first) ? inline(group).strip : block(group.first)] }
          .reject { |_, markdown| markdown.empty? }
  end

  def block(node)
    content = children(node)
    case node["type"]
    when "paragraph"             then inline(content).strip
    when "heading"               then heading(node)
    when "bulletList"            then list(content) { "-" }
    when "orderedList"           then ordered_list(node)
    when "taskList"              then task_list(node)
    when "decisionList"          then list(content, prefix: "**Decision:** ") { "-" }
    when "blockquote"            then quote(blocks(content))
    when "panel"                 then quote("[!#{ALERTS.fetch(attr(node, "panelType"), "NOTE")}]\n#{blocks(content)}")
    when "expand", "nestedExpand" then expand(node)
    when "codeBlock"             then code_block(node)
    when "rule"                  then "---"
    when "table"                 then table(node)
    when "media"                 then media(node)
    when "blockCard", "embedCard" then card(node)
    when "extension", "bodiedExtension", "syncBlock" then extension(node)
    when *CONTAINER_TYPES        then blocks(content)
    else
      unknown(node)
      content.empty? ? attr(node, "text").to_s : blocks(content)
    end
  end

  def heading(node)
    "#{"#" * attr(node, "level").to_i.clamp(1, 6)} #{inline(children(node)).strip.gsub(/\s*\n\s*/, " ")}"
  end

  # Yields each item's index to get its marker.
  def list(items, prefix: "")
    items.each_with_index.map { |item, index| list_item(yield(index), prefix + item_body(item)) }.join("\n")
  end

  def ordered_list(node)
    first = (attr(node, "order") || 1).to_i
    list(children(node)) { |index| "#{first + index}." }
  end

  # A taskList nests as a sibling of the items, not inside one.
  def task_list(node)
    children(node).map do |item|
      next indent(task_list(item), 2) if item["type"] == "taskList"

      list_item("-", "[#{attr(item, "state") == "DONE" ? "x" : " "}] #{item_body(item)}")
    end.join("\n")
  end

  def list_item(marker, body) = "#{marker} #{indent(body, marker.length + 1).lstrip}".rstrip

  # Like blocks, but a nested list follows its text directly, keeping the list tight.
  def item_body(item)
    render_groups(children(item)).reduce(+"") do |body, (type, markdown)|
      separator = LIST_TYPES.include?(type) ? "\n" : "\n\n"
      body.empty? ? body << markdown : body << separator << markdown
    end
  end

  def indent(text, width) = text.gsub(/^(?=.)/, " " * width)

  def quote(text) = text.lines(chomp: true).map { |line| "> #{line}".rstrip }.join("\n")

  def expand(node)
    title = attr(node, "title").to_s.strip
    title = "Details" if title.empty?
    summary = title.gsub("&", "&amp;").gsub("<", "&lt;").gsub(">", "&gt;")
    "<details>\n<summary>#{summary}</summary>\n\n#{blocks(children(node))}\n\n</details>"
  end

  def code_block(node)
    code  = plain_text(node)
    fence = "`" * [3, longest_backtick_run(code) + 1].max
    "#{fence}#{attr(node, "language")}\n#{code}\n#{fence}"
  end

  def media(node)
    alt = attr(node, "alt").to_s
    url = attr(node, "url")
    return "![#{alt}](#{link_target(url)})" if url

    alt.empty? ? "_(attached media)_" : "_(attached media: #{alt})_"
  end

  def card(node)
    url  = attr(node, "url") || node.dig("attrs", "data", "url")
    name = node.dig("attrs", "data", "name") || url
    url ? "[#{name}](#{link_target(url)})" : "_(#{name || "card without a link"})_"
  end

  def extension(node)
    body = blocks(children(node))
    return body unless body.empty?

    text = attr(node, "text").to_s
    text.empty? ? "_(#{[node["type"], attr(node, "extensionKey")].compact.join(": ")})_" : text
  end

  # --- tables ----------------------------------------------------------------

  # Markdown tables need a header, so the first row is always used as one.
  def table(node)
    rows  = table_rows(node)
    width = rows.map(&:size).max.to_i
    return "" if width.zero?

    lines = rows.map { |row| "| #{(row + [""] * (width - row.size)).join(" | ")} |" }
    lines.insert(1, "|#{" --- |" * width}").join("\n")
  end

  # Returns rows of cell markdown, with "" where a merged cell covers a column.
  def table_rows(node)
    covered = Hash.new(0) # column => number of rows below still under a rowspan
    children(node).map do |row|
      cells = []
      children(row).each do |cell|
        skip_covered(cells, covered)
        span = (attr(cell, "colspan") || 1).to_i.clamp(1..)
        span.times do |offset|
          covered[cells.size] = (attr(cell, "rowspan") || 1).to_i - 1
          cells << (offset.zero? ? table_cell(cell) : "")
        end
      end
      skip_covered(cells, covered)
      cells
    end
  end

  def skip_covered(cells, covered)
    while covered[cells.size].positive?
      covered[cells.size] -= 1
      cells << ""
    end
  end

  # A cell is one line, so line breaks become <br>.
  def table_cell(cell)
    cell_lines(children(cell)).join("<br>").gsub("|") { "\\|" }
  end

  # Fences, quotes and <details> cannot work inside a cell; their content can.
  def cell_lines(nodes)
    Array(nodes).chunk_while { |a, b| inline?(a) && inline?(b) }.flat_map do |group|
      node = group.first
      case node["type"]
      when "codeBlock" then plain_text(node).lines(chomp: true).reject { it.strip.empty? }.map { code_span(it) }
      when "expand", "nestedExpand" then [attr(node, "title").to_s, *cell_lines(children(node))]
      when "panel", "blockquote"    then cell_lines(children(node))
      else blocks(group).split(/\s*\n\s*/)
      end
    end.reject(&:empty?)
  end

  # --- inline ----------------------------------------------------------------

  def inline?(node) = INLINE_TYPES.include?(node["type"])

  # Neighbouring text nodes are rendered together so shared marks wrap them once.
  def inline(nodes)
    Array(nodes).chunk_while { |a, b| a["type"] == "text" && b["type"] == "text" }.map do |group|
      group.first["type"] == "text" ? text_run(group) : inline_node(group.first)
    end.join
  end

  def inline_node(node)
    case node["type"]
    when "hardBreak"       then "  \n"
    when "mention"         then "@#{(attr(node, "text") || attr(node, "displayName") || attr(node, "id")).to_s.delete_prefix("@")}"
    when "emoji"           then (attr(node, "text") || attr(node, "shortName")).to_s
    when "inlineCard"      then card(node)
    when "status"          then code_span(attr(node, "text").to_s)
    when "date"            then date(attr(node, "timestamp"))
    when "placeholder"     then "_(#{attr(node, "text")})_"
    when "mediaInline"     then media(node)
    when "inlineExtension" then extension(node)
    else
      unknown(node)
      children(node).empty? ? attr(node, "text").to_s : inline(children(node))
    end
  end

  # ADF dates are midnight UTC in milliseconds; local time would show the day before.
  def date(timestamp)
    Time.at(Integer(timestamp.to_s, 10) / 1000).utc.strftime("%Y-%m-%d")
  rescue ArgumentError
    timestamp.to_s
  end

  def text_run(nodes)
    apply_marks(nodes.map { |node| [node["text"].to_s, ordered_marks(node["marks"])] })
  end

  # Keeps the marks markdown can show, outermost first.
  def ordered_marks(marks)
    known, others = Array(marks).partition { |mark| MARK_ORDER.include?(mark["type"]) }
    others.each { |mark| warn_once("unknown mark type: #{mark["type"]}") unless DROPPED_MARKS.include?(mark["type"]) }
    known.sort_by { |mark| MARK_ORDER.index(mark["type"]) }
  end

  # runs is [[text, marks], ...]; consecutive runs with the same outer mark share it.
  def apply_marks(runs)
    runs.chunk_while { |a, b| a.last.first == b.last.first }.map do |group|
      mark = group.first.last.first
      next group.map(&:first).join unless mark

      wrap(mark, apply_marks(group.map { |text, marks| [text, marks.drop(1)] }))
    end.join
  end

  # Moves surrounding spaces outside the mark: "**bold **" is not bold in markdown.
  def wrap(mark, text)
    return code_span(text) if mark["type"] == "code"

    core = text.strip
    return text if core.empty?

    "#{text[/\A\s*/]}#{wrap_core(mark, core)}#{text[/\s*\z/]}"
  end

  def wrap_core(mark, text)
    case mark["type"]
    when "strong"    then "**#{text}**"
    when "em"        then "_#{text}_"
    when "strike"    then "~~#{text}~~"
    when "underline" then "<u>#{text}</u>"
    when "subsup"    then mark.dig("attrs", "type") == "sup" ? "<sup>#{text}</sup>" : "<sub>#{text}</sub>"
    when "link"
      href = mark.dig("attrs", "href").to_s
      href.empty? ? text : "[#{text}](#{link_target(href)})"
    end
  end

  # Uses a longer fence, padded with spaces, when the text has backticks itself.
  def code_span(text)
    return text if text.empty?
    return "`#{text}`" unless text.include?("`")

    fence = "`" * (longest_backtick_run(text) + 1)
    "#{fence} #{text} #{fence}"
  end

  def link_target(url) = url.to_s.match?(/[\s()]/) ? "<#{url}>" : url.to_s

  def longest_backtick_run(text) = text.scan(/`+/).map(&:length).max.to_i

  # --- helpers ---------------------------------------------------------------

  def children(node) = Array(node["content"])

  def attr(node, name) = node.dig("attrs", name)

  def plain_text(node) = children(node).map { |child| child["text"].to_s }.join

  def unknown(node) = warn_once("unknown node type: #{node["type"].inspect}")

  def warn_once(message)
    @warnings << message unless @warnings.include?(message)
  end

  # --- command line ----------------------------------------------------------

  # Returns [options, paths]. Prints help and exits for --help.
  def self.parse_options(argv)
    options = { output: nil }
    parser = OptionParser.new do |o|
      o.banner = "usage: adf2md.rb [options] [FILE]"
      o.separator "  FILE is an ADF document or a Jira issue, as JSON (default: STDIN)"
      o.separator ""
      o.on("-o", "--output FILE", "write markdown to FILE instead of STDOUT") { |path| options[:output] = path }
      o.on("-h", "--help", "show this help") { puts o; exit }
    end
    paths = parser.parse(argv)
    abort "adf2md: give one FILE at a time\n#{parser}" if paths.size > 1
    [options, paths]
  rescue OptionParser::ParseError => e
    abort "adf2md: #{e.message}\n#{parser}"
  end

  def self.run(argv)
    options, paths = parse_options(argv)
    source   = paths.empty? || paths.first == "-" ? $stdin.read : File.read(paths.first)
    document = document_from(JSON.parse(source))
    abort "adf2md: the issue has no description" if document.nil?

    converter = new
    markdown  = "#{converter.convert(document)}\n"
    # Not Kernel#warn: RUBYOPT=-W0 silences it.
    converter.warnings.each { |message| $stderr.puts "adf2md: #{message}" }
    options[:output] ? File.write(options[:output], markdown) : print(markdown)
  rescue JSON::ParserError, ArgumentError, SystemCallError => e
    abort "adf2md: #{e.message}"
  end
end

Adf2Md.run(ARGV) if __FILE__ == $PROGRAM_NAME
