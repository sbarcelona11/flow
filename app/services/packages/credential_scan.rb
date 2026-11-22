# frozen_string_literal: true

module Packages
  # Finds a credential-shaped string anywhere in untrusted package data. The
  # manifest's own pattern only matches a whole value; here a token inside a
  # sentence ("use key sk-live_...") counts too, because a package description
  # is shown to people and copied into prompts.
  module CredentialScan
    NODE_BUDGET = 200_000
    EMBEDDED = %r{
      (?<![A-Za-z0-9])(?:sk|pk|rk|ghp|gho|ghs|xox[abprs])[-_][A-Za-z0-9_-]{12,} |
      (?<![A-Z0-9])AKIA[0-9A-Z]{12,} | (?<![A-Za-z0-9_-])AIza[0-9A-Za-z_-]{20,} |
      \b(?:Bearer|Basic)\s+(?=[A-Za-z0-9._~+/=-]{16,})(?=\S*\d)\S+ |
      eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\. | -----BEGIN | ://[^/\s:@]+:[^/\s@]+@
    }x

    module_function

    def credential?(text)
      text.match?(Modules::Manifest::CREDENTIAL_VALUE) || text.match?(EMBEDDED)
    end

    # The path of the first credential-shaped key or value in `root`, or nil. A
    # tree past NODE_BUDGET values is reported as a finding too, so that an
    # oversized value can't be a way past the scan.
    # @return [String, nil]
    def find(root, path = "")
      stack = [ [ root, path ] ]
      count = 0
      while (node, here = stack.pop)
        return "#{here} (too large to scan)" if (count += 1) > NODE_BUDGET

        case node
        when Hash
          node.each do |key, child|
            return "#{here}.#{key}" if key.is_a?(String) && credential?(key)

            stack << [ child, "#{here}.#{key}" ]
          end
        when Array then node.each_with_index { |child, index| stack << [ child, "#{here}[#{index}]" ] }
        when String then return here if credential?(node)
        end
      end
      nil
    end
  end
end
