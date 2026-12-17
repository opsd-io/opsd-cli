# frozen_string_literal: true

require "yaml"

module OPSd
  module ManifestYaml
    module_function

    def load_file(path)
      load(File.read(path, encoding: "bom|utf-8"), path)
    end

    def load(text, path)
      documents = YAML.parse_stream(text, filename: path.to_s).children
      raise "#{path}: expected one YAML document" if documents.empty?
      if documents.size > 1
        raise "#{path}: second document at line #{documents[1].start_line + 1}. Use one manifest per file."
      end

      # Use the same restricted conversion as safe_load, before mapping keys can be overwritten.
      loader = Psych::ClassLoader::Restricted.new([], [])
      visitor = Psych::Visitors::NoAliasRuby.new(Psych::ScalarScanner.new(loader), loader)
      document = documents.first
      document.each do |node|
        next unless node.mapping?

        seen = {}
        node.children.each_slice(2) do |key, _value|
          line = key.start_line + 1
          raise "#{path}: expected a scalar key at line #{line}" unless key.scalar?

          name = visitor.accept(key)
          if name == "<<" && key.tag != "tag:yaml.org,2002:str"
            raise "#{path}: YAML merge key at line #{line}. Write each field explicitly."
          end
          if seen.key?(name)
            raise "#{path}: duplicate key at line #{line} (first at line #{seen[name]}). Keep one value per key."
          end
          seen[name] = line
        end
      end
      visitor.accept(document)
    end
  end
end
