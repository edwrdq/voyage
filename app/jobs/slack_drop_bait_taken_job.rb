# frozen_string_literal: true

class SlackDropBaitTakenJob < SlackApiJob
  def perform(drop_id)
    drop = SlackDrop.find_by(id: drop_id)
    return if drop.nil? || drop.message_ts.blank?

    Slack::Client.new.update_message(channel: drop.channel_id, ts: drop.message_ts, text: drop.text,
                                     blocks: drop.blocks(drop.text))
  end
end
