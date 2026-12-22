# frozen_string_literal: true

require "json"
require "minitest/autorun"
require "pathname"

class DocumentationCatalogTest < Minitest::Test
  DOCS = Pathname(__dir__).join("../docs").realpath

  def test_catalog_matches_the_public_index_and_guides
    catalog = JSON.parse(DOCS.join("website.json").read)
    assert_equal 1, catalog.fetch("schema")
    pages = catalog.fetch("pages")
    %w[source slug].each do |field|
      values = pages.map { |page| page.fetch(field) }
      assert_equal values.uniq, values
    end
    index = DOCS.join("index.md").read
    pages.each do |page|
      source = page.fetch("source")
      assert_match(%r{\A(?:tutorials|how-to|concepts|reference|release|contributing)/[a-z0-9-]+\.md\z}, source)
      assert_match(/\A[a-z0-9-]+\z/, page.fetch("slug"))
      refute_empty page.fetch("description")
      assert_includes index, "(./#{source})"
      assert_match(/\A# .+/, DOCS.join(source).read)
    end
  end

  def test_local_links_resolve_after_the_move
    DOCS.glob("**/*.md").each do |file|
      next if file.to_s.include?("/internal/")

      file.read.scan(/\]\(([^)#\s]+\.md)(?:#[^)]*)?\)/).flatten.each do |target|
        next if target.start_with?("https:", "http:", "/")

        assert_predicate file.dirname.join(target), :file?, "#{file.basename} -> #{target}"
      end
    end
  end
end
