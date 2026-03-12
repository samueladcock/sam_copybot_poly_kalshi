# frozen_string_literal: true

DEPLOY_INFO = begin
  # Try environment variables first (set during deploy)
  sha = ENV["GIT_SHA"].to_s.strip
  date = ENV["GIT_DATE"].to_s.strip

  # Try REVISION file (Capistrano / Kamal / custom deploy scripts)
  if sha.empty?
    revision_file = Rails.root.join("REVISION")
    sha = File.read(revision_file).strip if File.exist?(revision_file)
  end

  # Fall back to git commands (works in dev, may not work in prod)
  if sha.empty?
    sha = `git rev-parse --short HEAD 2>/dev/null`.strip
    date = `git log -1 --format=%ci 2>/dev/null`.strip if date.empty?
  end

  {
    sha: sha.empty? ? "unknown" : sha,
    date: date.empty? ? "unknown" : date
  }.freeze
rescue StandardError
  { sha: "unknown", date: "unknown" }.freeze
end
