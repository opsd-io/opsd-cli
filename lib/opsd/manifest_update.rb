# frozen_string_literal: true

require "tempfile"

module OPSd
  # The editor and the conflict check must use the same input bytes.
  class ManifestUpdate
    attr_reader :source

    def initialize(path)
      @path = path
      @directory = File.dirname(path)
      @original = File.lstat(path)
      raise "Expected a regular file for manifest edits: #{path}" unless @original.file?
      raise "Cannot replace a manifest with multiple hard links: #{path}" unless @original.nlink == 1

      @mode = @original.mode & 0o777
      raise Errno::EACCES, path unless @original.writable? && (@mode & 0o222).positive?

      @source = read_bytes.freeze
    rescue Errno::ENOENT
      raise "Manifest file not found: #{path}"
    end

    def publish(contents)
      Tempfile.create(".opsd-manifest-", @directory) do |file|
        file.binmode
        raise IOError, "Incomplete write of #{@path}" unless file.write(contents) == contents.bytesize

        file.flush
        stat = file.stat
        file.chown(@original.uid, @original.gid) if stat.uid != @original.uid || stat.gid != @original.gid
        file.chmod(@mode)
        file.fsync
        file.close

        # Like RenderLock, lock the directory because rename changes the inode.
        File.open(@directory, File::RDONLY) do |directory|
          raise "Cannot lock #{@directory}" unless directory.flock(File::LOCK_EX)
          raise "Manifest changed during edit: #{@path}. Review it and retry." unless unchanged?

          File.rename(file.path, @path)
        end
      end
    end

    private

    def read_bytes
      File.open(@path, File::RDONLY | File::NOFOLLOW | File::NONBLOCK) { |file| file.binmode.read }
    end

    def unchanged?
      current = File.lstat(@path)
      current.dev == @original.dev && current.ino == @original.ino &&
        current.ctime == @original.ctime && current.mode == @original.mode &&
        current.nlink == 1 && read_bytes == @source
    rescue Errno::ENOENT, Errno::ELOOP
      false
    end
  end
end
