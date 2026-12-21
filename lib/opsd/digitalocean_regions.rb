# frozen_string_literal: true

module OPSd
  module DigitalOceanRegions
    DEFAULT = "fra1"
    BUILT_IN = %w[nyc1 nyc2 nyc3 ams3 sfo2 sfo3 sgp1 lon1 fra1 tor1 blr1 syd1 atl1 ric1].freeze
    EXTRA = "OPSD_DIGITALOCEAN_EXTRA_REGIONS"

    def self.choices
      value = ENV[EXTRA].to_s.strip
      return BUILT_IN if value.empty?

      additional = value.split(",", -1).map(&:strip)
      unless additional.all? { |slug| slug.match?(/\A[a-z]{3}[1-9][0-9]*\z/) }
        raise "#{EXTRA} must contain comma-separated region slugs such as fra1"
      end

      BUILT_IN | additional
    end
  end
end
