# frozen_string_literal: true

require "test_helper"

module Modules
  class BlockOutputTest < ActiveSupport::TestCase
    Entry = Struct.new(:ports, :target)
    Target = Struct.new(:response_file)

    def entry(out: { "image" => "aixle/file@1" }, response_file: nil)
      Entry.new({ "out" => out }, Target.new(response_file))
    end

    test "port_of strips a json or image extension and keeps any other" do
      assert_equal "image", BlockOutput.port_of("image.png")
      assert_equal "image", BlockOutput.port_of("image.jpeg")
      assert_equal "IMAGE", BlockOutput.port_of("IMAGE.JPG")
      assert_equal "image", BlockOutput.port_of("image.webp")
      assert_equal "rows", BlockOutput.port_of("rows.json")
      assert_equal "notes.md", BlockOutput.port_of("notes.md")
    end

    test "file_name is the first out port and the extension of the first declared type" do
      assert_equal "image.json", BlockOutput.file_name(entry)
      assert_equal "image.png", BlockOutput.file_name(entry(response_file: { content_types: %w[image/png image/jpeg] }))
      assert_equal "image.jpg", BlockOutput.file_name(entry(response_file: { content_types: %w[image/jpeg image/png] }))
      assert_equal "image.webp", BlockOutput.file_name(entry(response_file: { content_types: %w[image/webp] }))
    end

    test "file_name is nil without an out port and for a block with no operation" do
      assert_nil BlockOutput.file_name(entry(out: {}))
      assert_equal "image.json", BlockOutput.file_name(Entry.new({ "out" => { "image" => "aixle/file@1" } }, nil))
    end

    test "image? and name_error read the target's response file" do
      refute BlockOutput.image?(entry)
      assert BlockOutput.image?(entry(response_file: { content_types: %w[image/png] }))
      assert_nil BlockOutput.name_error(Target.new(nil), "x.json")
      assert_equal "output_name must end in .png for an operation that returns an image",
                   BlockOutput.name_error(Target.new({ content_types: %w[image/png] }), "x.json")
    end
  end
end
