# frozen_string_literal: true

require "pathname"

# Render the staged documentation only. The checkout examples still exercise
# a downloadable release while the next candidate is undergoing qualification.
module ReleaseGuides
  GUIDES = %w[docs/getting-started/install.md docs/getting-started/quickstart.md
              docs/getting-started/setup.md docs/release/packaging.md].freeze

  def self.render(root, version)
    raise "Expected a CLI version" unless /\A\d+\.\d+\.\d+(?:-[\w.-]+)?(?:\+[\w.-]+)?\z/.match?(version)

    root = Pathname(root)
    pins = root.join(GUIDES.first).read.scan(/^version=(\d+\.\d+\.\d+)$/).flatten
    raise "Expected one published CLI version in install.md" unless pins.one?

    published = pins.first
    GUIDES.each do |guide|
      path = root.join(guide)
      # Match only the selected CLI patch, including v-prefixed installer tags.
      path.write(path.read.gsub(/(?<![\d.])#{Regexp.escape(published)}(?!\d|\.\d)/, version))
    end

    # Preserve the published smoke-test instructions, correction and coverage evidence.
    process = root.join("docs/release/process.md")
    process.write(process.read.gsub("/docs/releases/#{published}/", "/docs/releases/#{version}/"))
    readme = root.join("README.md")
    content = readme.read.sub("[Install OPSd](https://opsd.io/docs/installation)",
                              "[Install CLI #{version}](./docs/getting-started/install.md)")
    readme.write(content.gsub(%r{https://opsd.io/docs/(quickstart|setup|doks-evaluation)\b}) do
      "https://opsd.io/docs/releases/#{version}/#{Regexp.last_match(1)}"
    end)
  end
end

ReleaseGuides.render(*ARGV) if $PROGRAM_NAME == __FILE__
