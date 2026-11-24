# frozen_string_literal: true

require "net/http"

module Templates
  # The app-owned adapter for the public templates repository. Two requests per
  # sync: resolve the branch head to a commit, then download the tarball of that
  # exact commit. Pinning the commit first means the mirror always records which
  # reviewed state it holds, even if the branch moves mid-download.
  #
  # The repository is fixed in code: every installation (SaaS, self-hosted, AWS
  # Marketplace) mirrors the same catalog (design D1).
  class RepositoryClient
    REPOSITORY = "AixleHQ/flow-templates"
    BRANCH = "main"
    API_BASE = "https://api.github.com"
    CODELOAD_BASE = "https://codeload.github.com"
    TIMEOUT = 15
    MAX_TARBALL_BYTES = 20.megabytes
    DOWNLOAD_DEADLINE = 60

    BRANCH_FORMAT = %r{\A[A-Za-z0-9][A-Za-z0-9._/-]{0,254}\z}

    Error = Class.new(StandardError)

    def initialize(repository: REPOSITORY, branch: BRANCH)
      repository = repository.to_s
      branch = branch.to_s
      unless repository.match?(CatalogSource::REPOSITORY_FORMAT) && repository.split("/").none? { |part| part.match?(/\A\.+\z/) }
        raise Error, "#{repository.first(80).inspect} is not a GitHub owner/name repository"
      end
      raise Error, "#{branch.first(80).inspect} is not a usable branch name" unless branch.match?(BRANCH_FORMAT) && !branch.include?("..")

      @repository = repository
      @branch = branch
    end

    def head_sha
      response = get(URI("#{API_BASE}/repos/#{@repository}/commits/#{@branch}"), accept: "application/vnd.github.sha")
      sha = response.body.to_s.strip
      raise Error, "unexpected commit id from GitHub: #{sha.first(80).inspect}" unless sha.match?(/\A\h{40}\z/)

      sha
    end

    def tarball(sha)
      body = +"".b
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + DOWNLOAD_DEADLINE
      get(URI("#{CODELOAD_BASE}/#{@repository}/tar.gz/#{sha}"), accept: "application/x-gzip") do |chunk|
        body << chunk
        raise Error, "tarball download took longer than #{DOWNLOAD_DEADLINE} seconds" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
        raise Error, "tarball is larger than #{MAX_TARBALL_BYTES} bytes" if body.bytesize > MAX_TARBALL_BYTES
      end
      body
    end

    private

    # With a block, the body is handed over chunk by chunk and never held here, so a caller can stop a download that
    # grows past its limit; without one the whole body is returned.
    def get(uri, accept:, &on_chunk)
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = true
      http.open_timeout = TIMEOUT
      http.read_timeout = TIMEOUT

      request = Net::HTTP::Get.new(uri)
      request["User-Agent"] = "Aixle/1.0"
      request["Accept"] = accept
      # The deployment's optional public-read token, never a tenant's installation
      # token (same rule as Skills::GithubSkillTree).
      token = Settings.github.read_token.presence
      request["Authorization"] = "Bearer #{token}" if token && uri.host == URI(API_BASE).host

      return http.request(request).tap { |response| ensure_success!(uri, response) } unless on_chunk

      http.request(request) do |response|
        ensure_success!(uri, response)
        response.read_body(&on_chunk)
      end
    rescue SocketError, SystemCallError, Net::OpenTimeout, Net::ReadTimeout, OpenSSL::SSL::SSLError => e
      raise Error, "GET #{uri} failed: #{e.message}"
    end

    def ensure_success!(uri, response)
      raise Error, "GET #{uri} returned #{response.code}" unless response.is_a?(Net::HTTPSuccess)
    end
  end
end
