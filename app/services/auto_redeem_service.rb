require 'open3'

# AutoRedeemService — runs the bundled autoclaim JS script from Rails.
#
# Shells out to `node autoclaim/dist/run.js` with the account's private key
# and proxy address as env vars, parses the JSON output, and returns results.
#
# To rebuild after changing TS source:
#   cd autoclaim && npm run build:run
#
# Usage:
#   result = AutoRedeemService.new(account).call
#   # => { results: [...], errors: [...] }
#
class AutoRedeemService
  SCRIPT_PATH = Rails.root.join('autoclaim', 'dist', 'run.js').freeze
  TIMEOUT_SECONDS = 180

  def initialize(account)
    @account = account
  end

  def call
    private_key = @account.encrypted_funder_key
    proxy_address = @account.funder_address

    unless private_key.present? && proxy_address.present?
      return { results: [], errors: ['Missing private key or proxy address'] }
    end

    # Ensure private key has 0x prefix for ethers.js
    pk = private_key.start_with?('0x') ? private_key : "0x#{private_key}"

    Rails.logger.info("[AutoRedeem] Running autoclaim script for #{proxy_address}...")

    env = {
      'POLYMARKET_PRIVATE_KEY' => pk,
      'POLYMARKET_PROXY_ADDRESS' => proxy_address,
      'RPC_URL' => 'https://polygon-mainnet.g.alchemy.com/v2/WmL2QdgHyYncDfo6_gyrh'
    }

    stdout, stderr, status = run_with_timeout(env)

    Rails.logger.info("[AutoRedeem] Script exited with status #{status.exitstatus}")
    Rails.logger.info("[AutoRedeem] stderr: #{stderr}") if stderr.present?

    # The last line of stdout is our JSON output
    json_line = stdout.lines.map(&:strip).reject(&:empty?).last

    unless json_line
      Rails.logger.error("[AutoRedeem] No output from script")
      return { results: [], errors: ["Script produced no output. stderr: #{stderr.to_s.truncate(500)}"] }
    end

    begin
      parsed = JSON.parse(json_line)
    rescue JSON::ParserError => e
      Rails.logger.error("[AutoRedeem] Failed to parse output: #{json_line}")
      return { results: [], errors: ["Failed to parse script output: #{e.message}"] }
    end

    results = (parsed['results'] || []).map do |r|
      {
        condition_id: r['conditionId'],
        neg_risk: r['negRisk'],
        tx_hash: r['txHash'],
        title: r['title']
      }
    end

    errors = parsed['errors'] || []

    if results.any?
      Rails.logger.info("[AutoRedeem] Redeemed #{results.length} position(s)")
      results.each { |r| Rails.logger.info("[AutoRedeem]   #{r[:title]} -> #{r[:tx_hash]}") }
    end

    if errors.any?
      Rails.logger.error("[AutoRedeem] #{errors.length} error(s):")
      errors.each { |e| Rails.logger.error("[AutoRedeem]   #{e}") }
    end

    { results: results, errors: errors }
  rescue => e
    Rails.logger.error("[AutoRedeem] Unexpected error: #{e.message}")
    { results: [], errors: [e.message] }
  end

  private

  def run_with_timeout(env)
    stdin, stdout_io, stderr_io, wait_thr = Open3.popen3(
      env,
      'node', SCRIPT_PATH.to_s
    )
    stdin.close

    stdout = ''
    stderr = ''

    # Read in threads to avoid deadlock
    out_thread = Thread.new { stdout = stdout_io.read }
    err_thread = Thread.new { stderr = stderr_io.read }

    # Wait for process with timeout
    unless wait_thr.join(TIMEOUT_SECONDS)
      Process.kill('TERM', wait_thr.pid) rescue nil
      sleep 2
      Process.kill('KILL', wait_thr.pid) rescue nil
      wait_thr.join
      raise "Script timed out after #{TIMEOUT_SECONDS} seconds"
    end

    out_thread.join
    err_thread.join

    stdout_io.close rescue nil
    stderr_io.close rescue nil

    [stdout, stderr, wait_thr.value]
  end
end
