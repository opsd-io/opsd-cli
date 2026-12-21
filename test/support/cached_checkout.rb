# frozen_string_literal: true

module CachedCheckout
  def commit_cached_provider(root)
    ref = Pathname(root).parent.parent.basename.to_s
    [["init", "-q", "-b", ref], ["remote", "add", "origin", OPSd::ModuleCatalog::DEFAULT_REPOS.fetch("digitalocean")],
     ["add", "."], ["-c", "user.name=Test", "-c", "user.email=test@example.com", "commit", "-qm", "Fixture"]].each do |args|
      assert system("git", "-C", root.to_s, *args)
    end
  end
end
