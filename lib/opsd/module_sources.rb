# frozen_string_literal: true

module OPSd
  # Only accept the literal, multiline module blocks emitted by the composer.
  # Provider requirements also contain a "source" attribute and must stay intact.
  class ModuleSources
    PATH = %r{modules/[a-zA-Z0-9_-]+(?:/[a-zA-Z0-9_-]+)*}

    attr_reader :repo

    def initialize(pin)
      @pin = pin
      @repo = pin.fetch("repo").sub(/\Agit@gitlab\.com:/, "https://gitlab.com/")
      @remote = %r{\Agit::#{Regexp.escape(@repo)}//(#{PATH})\?ref=([^?&#\s]+)\z}
      @local = %r{\A(?:\.\.?/|/)(?:.*/)?modules/#{Regexp.escape(pin.fetch("provider"))}//?(#{PATH})\z}
    end

    def transform(content)
      current = nil
      found = false
      result = content.each_line.map do |line|
        if line.match?(/\A[ \t]*module(?=\s|")/)
          header = line.match(/\Amodule\s+"([^"]+)"\s*\{\s*\z/)
          raise "Invalid module declaration in main.tf" if current || !header

          current = header[1]
          found = false
        elsif current && line.match?(/\A\}\s*\z/)
          raise "Missing source for module #{current} in main.tf" unless found

          current = nil
        elsif current && line.match?(/\A[ \t]*source\b/)
          assignment = line.match(/\A[ \t]*source[ \t]*=[ \t]*"([^"]+)"\s*\z/)
          raise "Expected one literal source for module #{current} in main.tf" if found || !assignment

          found = true
          source = assignment[1]
          path = module_path(source)
          raise "Module #{current} source in main.tf disagrees with opsd.lock.yaml" unless path

          line = line.sub(source) { yield source, path }
        end
        line
      end.join
      raise "Unclosed module #{current} in main.tf" if current

      result
    end

    private

    def module_path(source)
      if (remote = @remote.match(source))
        return remote[1] if @pin.values_at("version", "commit").include?(remote[2])
      elsif (local = @local.match(source))
        return local[1]
      end
      nil
    end
  end
end
