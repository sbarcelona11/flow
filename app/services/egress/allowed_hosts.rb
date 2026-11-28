# frozen_string_literal: true

module Egress
  module AllowedHosts
    MAX = 50
    LABEL = /[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?/i
    HOST = /\A#{LABEL}(?:\.#{LABEL})*\z/

    module_function

    def for(project)
      stored = project.settings.is_a?(Hash) ? project.settings["http_allowed_hosts"] : nil
      stored.is_a?(Array) ? stored.grep(String).map { |host| normalize(host) } : []
    end

    def errors(list)
      return [ "http_allowed_hosts must be a list" ] unless list.is_a?(Array)

      messages = list.reject { |value| host?(value) }.map { |value| "#{value} is not a host name" }
      messages << "#{list.size} hosts is more than the limit of #{MAX}" if list.size > MAX
      messages
    end

    def allowed?(project, host)
      return false if host.blank?

      self.for(project).include?(normalize(host))
    end

    def normalize(host) = host.to_s.downcase.chomp(".")

    def host?(value)
      return false unless value.is_a?(String) && value.length <= 253 && HOST.match?(value)

      UrlSafetyValidator.ip_or_nil(value).nil? && !value.split(".").last.match?(/\A\d+\z/)
    end
  end
end
