# frozen_string_literal: true

require "fileutils"
require "tmpdir"
require "minitest/autorun"
require_relative "support/cached_checkout"
require "opsd/provider_catalog_store"

class ProviderCatalogStoreTest < Minitest::Test
  include CachedCheckout

  def test_profile_catalog_reads_profiles_from_provider_metadata
    Dir.mktmpdir("opsd-provider-catalog") do |workspace|
      provider_root = File.join(workspace, "modules", "digitalocean")
      FileUtils.mkdir_p(provider_root)
      File.write(File.join(provider_root, "opsd.yaml"), <<~YAML)
        renderer:
          repo: local
          ref: local
        profiles:
          compute:
            droplet:
              - s-1vcpu-1gb
          databases:
            postgres:
              - db-s-1vcpu-1gb
        addons:
          databases:
            - postgres
      YAML

      store = OPSd::ProviderCatalogStore.new(workspace_root: workspace)

      assert_equal(
        {
          "compute" => { "droplet" => ["s-1vcpu-1gb"] },
          "databases" => { "postgres" => ["db-s-1vcpu-1gb"] }
        },
        store.profile_catalog("digitalocean")
      )
      assert_equal({ "databases" => ["postgres"] }, store.addons_catalog("digitalocean"))
    end
  end

  def test_profile_catalog_requires_provider_metadata_file
    Dir.mktmpdir("opsd-provider-catalog") do |workspace|
      store = OPSd::ProviderCatalogStore.new(workspace_root: workspace)

      error = assert_raises(OPSd::ProviderCatalogStore::MissingMetadataError) { store.profile_catalog("digitalocean") }

      assert_includes error.message, "digitalocean"
      assert_includes error.message, File.join(workspace, "modules", "digitalocean", "opsd.yaml")
    end
  end

  def test_unpinned_lookup_prefers_local_then_main_then_another_release
    with_cached_catalog do |store, local, preferred|
      assert_equal({ "compute" => {} }, store.profile_catalog("digitalocean"))
      assert_equal({ "databases" => ["postgres"] }, store.addons_catalog("digitalocean"))

      preferred.write("profiles: {main: {}}\naddons: {databases: [mysql]}\n")
      commit_cached_provider(preferred.dirname)
      assert_equal({ "main" => {} }, store.profile_catalog("digitalocean"))
      assert_equal({ "databases" => ["mysql"] }, store.addons_catalog("digitalocean"))

      local.write("profiles: {local: {}}\naddons: {}\n")
      assert_equal({ "local" => {} }, store.profile_catalog("digitalocean"))
      assert_empty store.addons_catalog("digitalocean")
    end
  end

  def test_selected_revision_reports_missing_metadata_even_with_a_valid_cache
    with_cached_catalog(allow_cached: false) do |store, local, _|
      error = assert_raises(OPSd::ProviderCatalogStore::MissingMetadataError) { store.addons_catalog("digitalocean") }
      assert_includes error.message, local.to_s
    end
  end

  def test_invalid_local_metadata_never_falls_back_to_a_valid_cached_release
    with_cached_catalog do |store, local, _|
      [
        ["profiles: [", :profile_catalog, "invalid YAML"],
        ["- profiles", :profile_catalog, "not a valid mapping"],
        ["profiles: []", :profile_catalog, "valid profiles catalog"],
        ["addons: false", :addons_catalog, "valid addons catalog"]
      ].each do |contents, method, diagnostic|
        local.write(contents)
        error = assert_raises(RuntimeError) { store.public_send(method, "digitalocean") }
        refute_kind_of OPSd::ProviderCatalogStore::MissingMetadataError, error
        assert_includes error.message, diagnostic
        assert_includes error.message, local.to_s
      end
    end
  end

  def test_a_directory_in_place_of_metadata_is_not_a_missing_catalog
    with_cached_catalog do |store, local, _|
      local.mkpath
      error = assert_raises(RuntimeError) { store.profile_catalog("digitalocean") }
      assert_includes error.message, "regular file"
      assert_includes error.message, local.to_s
    end
  end

  def test_only_the_missing_metadata_exception_allows_a_retry
    with_cached_catalog do |store, local, _|
      local.write("profiles: {}")
      read = YAML.method(:load_file)
      failure = OPSd::ProviderCatalogStore::MissingMetadataError.new("No catalog here")
      reader = lambda do |path|
        raise failure if path == local

        read.call(path)
      end

      YAML.stub(:load_file, reader) do
        assert_equal({ "compute" => {} }, store.profile_catalog("digitalocean"))
        failure = RuntimeError.new("Provider metadata not found for digitalocean: unrelated failure")
        assert_same failure, assert_raises(RuntimeError) { store.profile_catalog("digitalocean") }
        failure = Errno::EACCES.new(local.to_s)
        assert_same failure, assert_raises(Errno::EACCES) { store.profile_catalog("digitalocean") }
      end
    end
  end

  def test_a_broken_preferred_cache_is_not_skipped_for_an_older_release
    with_cached_catalog do |store, _, preferred|
      preferred.write("profiles: [")
      commit_cached_provider(preferred.dirname)
      error = assert_raises(RuntimeError) { store.profile_catalog("digitalocean") }
      assert_includes error.message, preferred.to_s
      assert_includes error.message, "invalid YAML"
    end
  end

  private

  def with_cached_catalog(allow_cached: true)
    Dir.mktmpdir("opsd-provider-catalog") do |workspace|
      root = Pathname(workspace)
      local = root.join("modules/digitalocean/opsd.yaml")
      local.dirname.mkpath
      releases = root.join(".opsd/cache/releases/digitalocean")
      preferred = releases.join("main/modules/digitalocean/opsd.yaml")
      preferred.dirname.mkpath
      cached = releases.join("v0.3.0/modules/digitalocean/opsd.yaml")
      cached.dirname.mkpath
      cached.write("profiles: {compute: {}}\naddons: {databases: [postgres]}\n")
      commit_cached_provider(cached.dirname)
      yield OPSd::ProviderCatalogStore.new(workspace_root: root, allow_cached:), local, preferred
    end
  end
end
