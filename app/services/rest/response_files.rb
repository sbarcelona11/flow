# frozen_string_literal: true

module Rest
  # Takes the base64 image out of a provider's parsed JSON answer before it is redacted, stored or logged. The file is
  # decoded in bounded chunks into a Tempfile, its type is what Marcel sniffs, and the structure keeps placeholders only.
  #
  # `*` in a declared path stands for the items of the array in front of it: the first item whose rest of the path is a
  # non-empty String is the image, every other match is dropped. A segment is a Hash key, or an index when the value
  # there is an Array; nothing is called by name.
  #
  # Limit: only the declared path and long (1,024+ characters) unbroken base64-like strings are removed. MIME-wrapped
  # base64 (line breaks), data: URIs and a payload split across array items can stay in the structure, up to the 10 MB
  # text limit; P14a stores no part of the remaining JSON.
  module ResponseFiles
    Extracted = Data.define(:structured, :file, :error)

    class Refused < StandardError; end

    CHUNK_CHARS = 65_536
    LONG_STRING = 1_024
    LONG_KEY = 256
    MAX_DEPTH = 20
    REASON_LIMIT = 500
    REASON_SCAN = 20_000
    MIME_LIMIT = 256
    ECHO_LIMIT = 100
    MODEL_LIMIT = 100
    BASE64_LIKE = %r{\A[A-Za-z0-9+/_=-]+\z}
    BASE64_RUN = %r{[A-Za-z0-9+/_=-]{64,}}
    CONTROL = /[\x00-\x08\x0A-\x1F\x7F]/
    NOT_AN_IMAGE = "answered without an image"
    NOT_ALLOWED = "not PNG, JPEG or WebP"

    module_function

    def extract(structured, field:, label:, provenance:)
      field = field.is_a?(Hash) ? field.stringify_keys : nil
      return refused("#{label} #{NOT_AN_IMAGE}") unless field && Packages::ResponseFileRules.errors([ field ]).empty?

      document = structured.deep_dup
      locator = Locator.new(field)
      matches = locator.matches(document)
      return refused(without_image(label, structured, field, locator)) if matches.empty?

      check_declared_type!(label, field, locator.declared_type(matches.first))
      file = decode(matches.first.value, label, field["content_types"], provenance)
      begin
        matches.each_with_index { |match, index| match.replace(index.zero? ? kept(file) : dropped(match.value)) }
        swept, text_bytes = sweep(document, label)
        if text_bytes > Step::ACTION_OUTPUT_MAX_BYTES
          raise Refused, "#{label} answered with more than #{ActiveSupport::NumberHelper.number_to_human_size(Step::ACTION_OUTPUT_MAX_BYTES)} of text besides the image"
        end

        Extracted.new(structured: swept, file: file, error: nil)
      rescue Exception # rubocop:disable Lint/RescueException
        file.io.close!
        raise
      end
    rescue Refused => e
      refused(e.message)
    end

    def provenance(operation, arguments)
      field = operation.response_file || {}
      path = field["model_argument"]
      model = path.present? ? Rest::AsyncResponse.dig(arguments, path) : nil
      model = nil unless model.is_a?(String) && model.length.between?(1, MODEL_LIMIT) && !model.match?(/[[:cntrl:]\p{Cf}]/) && !model.match?(AssetLink::TOLERANT_PATTERN)
      { "generated_by" => "#{operation.api_connector.name} / #{operation.name}", "model" => model, "ai_generated" => field["ai_generated"] == true }
    end

    def refused(message) = Extracted.new(structured: nil, file: nil, error: message)

    def dig(value, segments)
      segments.reduce(value) do |current, segment|
        case current
        when Hash then current[segment]
        when Array then segment.match?(/\A\d{1,6}\z/) ? current[segment.to_i] : nil
        end
      end
    end

    def kept(file) = { "file" => "kept", "bytes" => file.bytes }

    def dropped(value) = { "file" => "dropped", "bytes" => estimated_size(readable(value)) }

    def estimated_size(value)
      padding = value.end_with?("==") ? 2 : (value.end_with?("=") ? 1 : 0)
      [ ((value.bytesize / 4) * 3) - padding, 0 ].max
    end

    def check_declared_type!(label, field, declared)
      return unless field["mime_path"]

      declared = readable(declared) if declared.is_a?(String)
      text = declared.is_a?(String)
      control = text && declared.length <= MIME_LIMIT && declared.match?(CONTROL)
      normalized = declared.split(";").first.to_s.strip.downcase if text && declared.length <= MIME_LIMIT
      return if normalized && !control && field["content_types"].include?(normalized)

      shown = if !text then declared.nil? ? "nil" : "a value that is not text"
      else (control ? declared[0, MIME_LIMIT].downcase : normalized || declared[0, MIME_LIMIT].downcase).inspect[0, ECHO_LIMIT]
      end
      raise Refused, "#{label} sent #{shown}, #{NOT_ALLOWED}"
    end

    def decode(string, label, allowed, provenance)
      invalid = "#{label} sent an image that is not valid base64"
      file = Tempfile.new("response_file_", binmode: true)
      done = false
      begin
        write_chunks(string, file, invalid)
        file.flush
        file.rewind
        sniffed = Marcel::MimeType.for(file)
        raise Refused, "#{label} sent a file that looks like #{sniffed}, #{NOT_ALLOWED}" unless allowed.include?(sniffed)

        file.rewind
        done = true
        Connectors::FileResult.new(io: file, content_type: sniffed, bytes: file.size, provenance: provenance)
      ensure
        file.close! unless done
      end
    end

    def write_chunks(string, file, invalid)
      last = string.bytesize - 1
      offset = 0
      while offset <= last
        chunk = string.byteslice(offset, CHUNK_CHARS)
        offset += CHUNK_CHARS
        raise Refused, invalid if offset <= last && chunk.include?("=")

        file.write(Base64.strict_decode64(chunk))
      end
    rescue ArgumentError
      raise Refused, invalid
    end

    def sweep(document, label)
      text_bytes = 0
      swept = sweep_value(document, 0, label) { |bytes| text_bytes += bytes }
      [ swept, text_bytes ]
    end

    def sweep_value(value, depth, label, &tally)
      raise Refused, "#{label} sent an answer nested too deeply" if depth > MAX_DEPTH

      case value
      when Hash
        sweep_hash(value, depth, label, &tally)
      when Array then value.map { |item| sweep_value(item, depth + 1, label, &tally) }
      when String
        value = value.scrub unless value.valid_encoding?
        return { "omitted" => "data" } if value.length >= LONG_STRING && value.match?(BASE64_LIKE)

        tally.call(value.bytesize)
        value
      else value
      end
    end

    def sweep_hash(hash, depth, label, &tally)
      names = KeyNames.new(hash.keys)
      hash.each_with_object({}) do |(key, item), swept|
        swept[sweep_key(key, names, &tally)] = sweep_value(item, depth + 1, label, &tally)
      end
    end

    def sweep_key(key, names, &tally)
      return key unless key.is_a?(String)

      key = names.name(key)
      tally.call(key.bytesize)
      key
    end

    # Keeps a key as it is unless it is long or its scrubbed form is already taken; a renamed key takes the next free
    # `[omitted key N]`, the counter running once across the whole object.
    class KeyNames
      def initialize(keys)
        @taken = keys.select { |key| key.is_a?(String) && key.valid_encoding? && key.length <= LONG_KEY }.to_set
        @counter = 0
      end

      def name(key)
        return key if key.valid_encoding? && key.length <= LONG_KEY

        scrubbed = key.scrub
        if scrubbed.length <= LONG_KEY && @taken.add?(scrubbed)
          scrubbed
        else
          next_free
        end
      end

      private

      def next_free
        @counter += 1 while @taken.include?("[omitted key #{@counter}]")
        "[omitted key #{@counter}]".tap { |name| @taken << name }
      end
    end

    def without_image(label, document, field, locator)
      reason = reason_for(document, field, locator)
      reason ? "#{label} #{NOT_AN_IMAGE}: #{reason}" : "#{label} #{NOT_AN_IMAGE}"
    end

    def reason_for(document, field, locator)
      declared = Array(field["reason_paths"]).filter_map { |path| dig(document, path.to_s.split(".")) }
                                             .grep(String).map { |value| readable(value) }.find { |value| value.strip.present? }
      clean_reason(locator.text_part(document) || declared)
    end

    def readable(text) = text.valid_encoding? ? text : text.scrub

    def without_data(text) = text.gsub(BASE64_RUN, "[data omitted]")

    def clean_reason(text)
      return unless text.is_a?(String)

      cleaned = without_data(text[0, REASON_SCAN]).gsub(/[[:cntrl:]]+/, " ").squish[0, REASON_LIMIT].to_s.strip
      cleaned.presence
    end

    class Locator
      Match = Data.define(:node, :rest, :mime_rest) do
        def value = ResponseFiles.dig(node, rest)

        def declared_type = mime_rest && ResponseFiles.dig(node, mime_rest)

        def replace(placeholder)
          parent = rest.one? ? node : ResponseFiles.dig(node, rest[0...-1])
          key = rest.last
          parent.is_a?(Array) ? parent[key.to_i] = placeholder : parent[key] = placeholder
        end
      end

      def initialize(field)
        @data = field["data_path"].split(".")
        @mime = field["mime_path"]&.split(".")
        @star = @data.index("*")
      end

      def matches(document)
        candidates(document).filter_map do |node, rest, mime_rest|
          value = ResponseFiles.dig(node, rest)
          Match.new(node: node, rest: rest, mime_rest: mime_rest) if value.is_a?(String) && !value.empty?
        end
      end

      def declared_type(match) = match.declared_type

      def text_part(document)
        return unless @star

        items = ResponseFiles.dig(document, @data[0...@star])
        items.is_a?(Array) ? items.filter_map { |item| ResponseFiles.readable(item["text"]) if item.is_a?(Hash) && item["text"].is_a?(String) && ResponseFiles.readable(item["text"]).strip.present? }.first : nil
      end

      private

      def candidates(document)
        return [ [ document, @data, @mime ] ] unless @star

        items = ResponseFiles.dig(document, @data[0...@star])
        return [] unless items.is_a?(Array)

        items.map { |item| [ item, @data[(@star + 1)..], @mime && @mime[(@star + 1)..] ] }
      end
    end
  end
end
