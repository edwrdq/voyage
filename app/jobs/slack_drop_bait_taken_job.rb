# frozen_string_literal: true

class SlackDropBaitTakenJob < SlackApiJob
  # One at a time for each drop, so an older count can't replace a newer one.
  limits_concurrency to: 1, key: ->(drop_id) { "slack-drop-bait-#{drop_id}" }

  def perform(drop_id)
    drop = SlackDrop.find_by(id: drop_id)
    return if drop.nil? || drop.message_ts.blank?

    Slack::Client.new.update_message(channel: drop.channel_id, ts: drop.message_ts, text: drop.text,
                                     blocks: drop.blocks(drop.text))
  end
end
