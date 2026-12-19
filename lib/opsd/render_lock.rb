# frozen_string_literal: true

require "fileutils"
require "tmpdir"
require "yaml"

require_relative "module_lock"

module OPSd
  # The lock and output may be on different filesystems. Replace the lock
  # first, keeping the previous inode until the output has been published.
  class RenderLock
    def initialize(path, previous:, updated:)
      @path = path
      @previous = previous
      @updated = updated
    end

    def publish(&publish_output)
      # Serialize only the commit phase of renders sharing this workspace.
      # Locking the file itself would not survive replacement.
      @path.dirname.open(File::RDONLY) do |directory|
        raise "Cannot lock #{@path.dirname}" unless directory.flock(File::LOCK_EX)
        if @previous == @updated
          verify_previous!
          return yield
        end

        replace(&publish_output)
      end
    end

    private

    def verify_previous!
      return if ModuleLock.read(@path) == @previous

      raise "Workspace lock changed during render: #{@path}. Review it and retry."
    end

    def replace
      directory = Pathname(Dir.mktmpdir(".opsd-lock-", @path.dirname))
      staged = directory.join("opsd.lock.yaml")
      backup = directory.join("previous")
      contents = YAML.dump(@updated).b
      replacement = write_staged(staged, contents)
      install(staged, backup)

      begin
        yield
      rescue StandardError, Interrupt => failure
        begin
          restore(backup, replacement, contents)
        rescue StandardError => rollback
          keep_backup = backup.file?
          recovery = " Original lock saved at #{backup}." if keep_backup
          raise "#{failure.message}. Cannot restore #{@path}: #{rollback.message}.#{recovery}"
        end
        raise
      end
    ensure
      FileUtils.remove_entry_secure(directory.to_s) if directory && !keep_backup
    end

    def write_staged(staged, contents)
      File.open(staged, "wbx", 0o666) do |file|
        raise IOError, "Incomplete write of #{@path}" unless file.write(contents) == contents.bytesize

        file.fsync
        file.stat
      end
    end

    def install(staged, backup)
      verify_previous!
      unless @previous
        # A concurrent creator must never be overwritten.
        return File.link(staged, @path)
      end

      # A writable parent directory alone would allow replacing a read-only lock.
      mode = @path.stat.mode & 0o777
      raise Errno::EACCES, @path.to_s unless @path.writable? && (mode & 0o222).positive?

      staged.chmod(mode)
      File.link(@path, backup)
      staged.rename(@path)
    end

    def restore(backup, replacement, contents)
      current = @path.lstat
      unless current.dev == replacement.dev && current.ino == replacement.ino && @path.binread == contents
        raise "Workspace lock changed during publication"
      end

      @previous ? backup.rename(@path) : @path.unlink
    end
  end
end
