# frozen_string_literal: true

module Rest
  class Pagination
    class Invalid < StandardError; end

    MAX_CURSOR_LENGTH = 2048
    MAX_LINK_BYTES = 16.kilobytes
    MAX_URL_LENGTH = 4096
    LINK = /<([^>]*)>([^<]*)/

    def initialize(config)
      @config = config.to_h.stringify_keys
      @cursors = Set.new
      @urls = Set.new
    end

    def kind = @config["kind"]

    def link_header? = kind == "link_header"

    def first_params
      case kind
      when "page" then page_params(start_page)
      when "offset" then offset_params(0)
      else {}
      end
    end

    def items(body, page:)
      path = @config["items_path"]
      list = path.present? ? AsyncResponse.dig(body, path) : body
      raise Invalid, "page #{page}: #{path.presence || 'the response'} is not a list" unless list.is_a?(Array)

      list
    end

    def next_params(body, page:, items:)
      case kind
      when "cursor" then next_cursor(body)
      when "page" then page_params(start_page + page) unless last_page?(items, @config["size"])
      when "offset" then offset_params(page * @config["limit"]) unless last_page?(items, @config["limit"])
      end
    end

    def seen!(uri)
      @urls.add(uri.to_s)
    end

    def next_uri(link_header, connector:)
      url = next_link(link_header.to_s)
      return if url.nil?

      uri = vet(url, connector)
      uri if @urls.add?(uri.to_s)
    end

    def encoded_size(value, nested: true)
      text = JSON.pretty_generate(value)
      depth = nested ? @config["items_path"].to_s.split(".").size : 0
      text.bytesize + ((text.count("\n") + 1) * 2 * depth)
    end

    def combine(first_body, items)
      path = @config["items_path"]
      return items if path.blank?

      copy = first_body.deep_dup
      *parents, last = path.split(".")
      holder = parents.reduce(copy) { |current, segment| child(current, segment) }
      holder[holder.is_a?(Array) ? last.to_i : last] = items
      copy
    end

    private

    def start_page = @config.fetch("start_page", 1)

    def last_page?(items, size) = items.empty? || (size && items.size < size)

    def page_params(number)
      { @config["page_param"] => number.to_s }.tap { |params| params[@config["size_param"]] = @config["size"].to_s if @config["size_param"] }
    end

    def offset_params(offset) = { @config["offset_param"] => offset.to_s, @config["limit_param"] => @config["limit"].to_s }

    def next_cursor(body)
      cursor = AsyncResponse.dig(body, @config["next_cursor_path"])
      return unless cursor.is_a?(String) || cursor.is_a?(Integer)

      cursor = cursor.to_s
      return if cursor.blank? || cursor.length > MAX_CURSOR_LENGTH || !@cursors.add?(cursor)

      { @config["cursor_param"] => cursor }
    end

    def child(current, segment)
      current.is_a?(Array) ? current[segment.to_i] : current[segment]
    end

    def next_link(header)
      header.byteslice(0, MAX_LINK_BYTES).to_s.scan(LINK).each do |url, params|
        return url.strip if params.scan(/;\s*rel\s*=\s*(?:"([^"]*)"|([^\s;,"]+))/i).any? { |quoted, bare| (quoted || bare).split.map(&:downcase).include?("next") }
      end
      nil
    end

    def vet(url, connector)
      raise Invalid, "the next page URL is too long" if url.length > MAX_URL_LENGTH

      uri = URI.parse(url.start_with?("/") ? "#{origin(connector)}#{url}" : url)
      uri.fragment = nil
      raise Invalid, "the next page URL is not https" unless uri.scheme == "https"
      raise Invalid, "the next page URL is not on #{connector.host}" unless RequestBuilder.same_origin?(uri, connector)

      uri
    rescue URI::InvalidURIError
      raise Invalid, "the next page URL is not valid"
    end

    def origin(connector)
      base = URI.parse(connector.base_url.to_s)
      "#{base.scheme}://#{base.authority}"
    end
  end
end
