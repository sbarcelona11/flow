# frozen_string_literal: true

module Transforms
  module Expression
    MAX_BYTES = 4.kilobytes
    MAX_TOKENS = 256

    class Invalid < StandardError; end

    # Keeps the token stream the parse stopped at, so an error can say where.
    class Parser < JMESPath::Parser
      attr_reader :stream

      private

      def expr(stream, rbp = 0)
        @stream = stream
        super
      end
    end
    private_constant :Parser

    module_function

    def parse!(text)
      text = text.to_s
      raise Invalid, "The expression is required." if text.strip.empty?
      raise Invalid, "The expression must be at most 4 KB." if text.bytesize > MAX_BYTES
      raise Invalid, "The expression must have at most #{MAX_TOKENS} parts." if parts(text) > MAX_TOKENS

      parser = Parser.new
      begin
        parser.parse(text)
      rescue StandardError => e
        raise Invalid, "The expression can't be read at character #{position(parser)}: #{e.message.chomp('.')}."
      end
    end

    def errors(text)
      parse!(text)
      []
    rescue Invalid => e
      [ e.message ]
    end

    def parts(text)
      JMESPath::Lexer.new.tokenize(text).size - 1
    rescue StandardError => e
      raise Invalid, "The expression can't be read at character 1: #{e.message.chomp('.')}."
    end

    def position(parser) = parser.stream ? parser.stream.token.position.to_i + 1 : 1

    private_class_method :parts, :position
  end
end
