# frozen_string_literal: true

require "fiddle"
require "fileutils"
require "pathname"
require "tmpdir"

module OPSd
  module RenderOutput
    module_function

    # Stage beside the destination so publication stays on one filesystem.
    def publish(destination, lock_update: nil)
      target = Pathname(destination).expand_path
      refuse = "Refusing to overwrite existing directory: #{destination}"
      raise refuse if target.exist? || target.symlink?

      target.dirname.mkpath
      stage = Pathname(Dir.mktmpdir(".opsd-render-", target.dirname))
      begin
        result = yield stage
        publish_output = lambda do
          rename_exclusive(stage.to_s, target.to_s)
          stage = nil
        rescue Errno::EEXIST, Errno::ENOTEMPTY
          raise refuse
        end
        lock_update ? lock_update.publish(&publish_output) : publish_output.call
        result
      ensure
        FileUtils.remove_entry_secure(stage.to_s) if stage
      end
    end

    # File.rename can replace an empty directory created after the initial
    # check. Use the OS no-replace operation and fail closed if unavailable.
    def rename_exclusive(source, target)
      ptr = Fiddle::TYPE_VOIDP
      int = Fiddle::TYPE_INT
      libc = Fiddle::Handle::DEFAULT
      result = case RUBY_PLATFORM
               when /darwin/
                 rename = Fiddle::Function.new(libc["renamex_np"], [ptr, ptr, int], int)
                 rename.call(source, target, 4) # RENAME_EXCL
               when /linux/
                 rename = Fiddle::Function.new(libc["renameat2"], [int, ptr, int, ptr, int], int)
                 rename.call(-100, source, -100, target, 1) # AT_FDCWD, RENAME_NOREPLACE
               else
                 raise "Exclusive publication is unavailable on #{RUBY_PLATFORM}"
               end
      raise SystemCallError.new("Cannot publish #{target}", Fiddle.last_error) unless result.zero?
    end
  end
end
