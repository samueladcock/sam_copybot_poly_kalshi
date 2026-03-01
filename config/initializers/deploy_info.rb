# frozen_string_literal: true

DEPLOY_INFO = begin
  sha = `git rev-parse --short HEAD 2>/dev/null`.strip
  date = `git log -1 --format=%ci 2>/dev/null`.strip

  {
    sha: sha.empty? ? "unknown" : sha,
    date: date.empty? ? "unknown" : date
  }.freeze
rescue StandardError
  { sha: "unknown", date: "unknown" }.freeze
end
