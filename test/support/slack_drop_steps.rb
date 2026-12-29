# frozen_string_literal: true

# Sends signed Slack requests to the webhook, and records what the app sends back to Slack.
module SlackDropSteps
  extend ActiveSupport::Concern

  CHANNEL = "CVOYAGE"
  SECRET = "signing-secret"
  ARTIFACTS = Rails.root.join("tmp/slack_drops")

  included do
    include ActiveJob::TestHelper

    setup do
      Rails.application.config.slack.token = "xoxb-test"
      Rails.application.config.slack.signing_secret = SECRET
      Rails.application.config.slack.drops_channel_id = CHANNEL
      @posted = []
      stub_request(:post, slack_url("chat.postMessage")).to_return do |request|
        @posted << JSON.parse(request.body)
        slack_ok(ts: "1700000100.000#{@posted.size}")
      end
      @ephemerals = record_requests("chat.postEphemeral")
      @updates = record_requests("chat.update")
    end

    teardown do
      Rails.application.config.slack.token = nil
      Rails.application.config.slack.signing_secret = nil
      Rails.application.config.slack.drops_channel_id = nil
    end
  end

  private

  def record_requests(method, **reply)
    [].tap do |requests|
      stub_request(:post, slack_url(method)).to_return do |request|
        requests << JSON.parse(request.body)
        slack_ok(**reply)
      end
    end
  end

  def slack_ok(**body)
    { status: 200, body: { ok: true, **body }.to_json, headers: { "Content-Type" => "application/json" } }
  end

  def signed_headers(body, at: Time.current)
    timestamp = at.to_i.to_s
    digest = OpenSSL::HMAC.hexdigest("SHA256", SECRET, "v0:#{timestamp}:#{body}")
    { "X-Slack-Request-Timestamp" => timestamp, "X-Slack-Signature" => "v0=#{digest}" }
  end

  def post_interaction(payload)
    body = URI.encode_www_form(payload: payload.to_json)
    post "/webhooks/slack/interactions", params: body,
                                         headers: { "Content-Type" => "application/x-www-form-urlencoded" }
                                                    .merge(signed_headers(body))
  end

  def claim(drop, slack_id)
    post_interaction(type: "block_actions", user: { id: slack_id }, trigger_id: "trigger-#{slack_id}",
                     channel: { id: drop.channel_id },
                     container: { message_ts: drop.message_ts, thread_ts: drop.thread_ts },
                     actions: [ { action_id: SlackDrop::CLAIM_ACTION, value: drop.id.to_s } ])
  end

  # Makes every message drop in the block this prize and game.
  def with_prize(prize, game = nil)
    originals = { roll_prize: SlackDrop.method(:roll_prize), roll_game: SlackDrop.method(:roll_game) }
    SlackDrop.define_singleton_method(:roll_prize) { prize }
    SlackDrop.define_singleton_method(:roll_game) { |_prize| game }
    yield
  ensure
    originals.each { |name, original| SlackDrop.define_singleton_method(name, original) }
  end

  def save_artifact(name, content, ext: "json")
    FileUtils.mkdir_p(ARTIFACTS)
    File.write(ARTIFACTS.join("#{name}.#{ext}"), ext == "json" ? JSON.pretty_generate(content) : content)
  end
end
