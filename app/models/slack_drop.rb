# frozen_string_literal: true

# Coins Cecil posts in the drops channel with a claim button; the first eligible person to press it is paid.
class SlackDrop < ApplicationRecord
  COINS = 2
  CLAIM_ACTION = "claim_drop"
  TAGLINES = [
    "ooo you wanna click me so bad",
    "free coins (not clickbait)",
    "free coins in YOUR area",
    "first come first serve!",
    "limited time only!"
  ].freeze
  ACTIVITY_WINDOW = 10.minutes
  MESSAGE_DROP_COOLDOWN = 5.minutes
  ACTIVE_POSTERS_KEY = "slack_drops/active_posters"
  # Ordered highest-first: [minimum distinct posters in ACTIVITY_WINDOW, 1-in-N per-message odds].
  ACTIVITY_TIERS = [
    [ 5, 200 ],
    [ 2, 300 ],
    [ 0, 500 ]
  ].freeze
  COIN_LIMIT = 6
  LIMIT_WINDOW = 7.days
  REPEAT_WINDOW = 5.minutes
  # Someone posting to make a drop appear knows when it lands, so one person's burst only counts this far.
  COUNTED_PER_USER_PER_MINUTE = 5
  CLAIMABLE_FOR = 24.hours
  COUNTED_SUBTYPES = [ nil, "thread_broadcast", "file_share" ].freeze
  LINES = YAML.load_file(Rails.root.join("config/slack/drops.yml")).freeze

  Refusal = Data.define(:text, :url, :link_label) do
    def initialize(text:, url: nil, link_label: nil) = super
  end

  enum :kind, { huddle: 0, messages: 1 }, validate: true

  belongs_to :slack_huddle, optional: true
  belongs_to :claimed_by, class_name: "User", optional: true
  has_many :ledger_entries, as: :source, dependent: :restrict_with_error

  validates :channel_id, presence: true
  validates :coins, numericality: { only_integer: true, greater_than: 0 }
  validates :slack_huddle, presence: true, if: :huddle?

  def self.lines(key) = LINES.fetch(key.to_s)

  def self.enabled?
    Slack::Client.configured? && channel_id.present? && !Setting.current.rsvp_stage? && !Setting.current.program_over?
  end

  def self.channel_id = Rails.application.config.slack.drops_channel_id

  def self.counts?(event)
    COUNTED_SUBTYPES.include?(event["subtype"]) && event["user"].present? && event["bot_id"].blank?
  end

  # Records the message, so only the first of a burst of identical messages returns false.
  def self.repeated?(event)
    text = event["text"].to_s.downcase.squish
    key = "slack_drops/recent/#{event['user']}/#{Digest::SHA256.hexdigest(text)}"
    !Rails.cache.write(key, true, expires_in: REPEAT_WINDOW, unless_exist: true)
  end

  def self.over_user_rate?(event)
    key = "slack_drops/rate/#{event['user']}/#{Time.current.to_i / 60}"
    Rails.cache.increment(key, 1, expires_in: 2.minutes).to_i > COUNTED_PER_USER_PER_MINUTE
  end

  def self.record_active_poster(slack_id)
    raw = Rails.cache.read(ACTIVE_POSTERS_KEY)
    posters = raw.is_a?(Hash) ? raw : {}
    now = Time.current.to_f
    cutoff = now - ACTIVITY_WINDOW.to_f
    posters = posters.select { |_, seen_at| seen_at > cutoff }
    posters[slack_id.to_s] = now
    Rails.cache.write(ACTIVE_POSTERS_KEY, posters, expires_in: ACTIVITY_WINDOW)
    posters.size
  end

  def self.active_poster_count
    raw = Rails.cache.read(ACTIVE_POSTERS_KEY)
    return 0 unless raw.is_a?(Hash)

    cutoff = Time.current.to_f - ACTIVITY_WINDOW.to_f
    raw.count { |_, seen_at| seen_at > cutoff }
  end

  def self.message_drop_odds(posters = active_poster_count)
    ACTIVITY_TIERS.find { |min_posters, _| posters >= min_posters }.last
  end

  def self.message_cooldown_ends_at
    last_at = messages.maximum(:created_at)
    return nil if last_at.nil?

    ends_at = last_at + MESSAGE_DROP_COOLDOWN
    ends_at.future? ? ends_at : nil
  end

  def self.maybe_drop_for_message!(event)
    posters = record_active_poster(event["user"])
    return nil unless SecureRandom.random_number(message_drop_odds(posters)).zero?

    drop_for_messages!
  end

  def self.drop_for_messages!
    # Fetch the singleton row outside the transaction so a create race can't abort it.
    setting = Setting.current
    drop = transaction do
      setting.lock!
      next if messages.where("created_at > ?", MESSAGE_DROP_COOLDOWN.ago).exists?

      create!(kind: :messages, channel_id: channel_id, coins: COINS)
    end
    SlackDropPostJob.perform_later(drop.id) if drop
    drop
  end

  def self.drop_in_huddle!(huddle)
    create!(kind: :huddle, slack_huddle: huddle, channel_id: huddle.channel_id,
            thread_ts: huddle.thread_ts, coins: COINS).tap do |drop|
      SlackDropPostJob.perform_later(drop.id)
    end
  end

  scope :newest_first, -> { order(created_at: :desc, id: :desc) }

  def claimed? = claimed_at.present?

  def permalink
    return nil if message_ts.blank?

    url = "#{Rails.application.config.slack.workspace_url}/archives/#{channel_id}/p#{message_ts.delete('.')}"
    thread_ts.present? ? "#{url}?thread_ts=#{thread_ts}&cid=#{channel_id}" : url
  end

  # Returns nil when `slack_id` won the drop, otherwise a Refusal to show them.
  def claim(slack_id)
    return already_claimed if claimed?
    return expired if created_at < CLAIMABLE_FOR.ago
    return program_over if Setting.current.program_over?

    user = User.find_by(slack_id: slack_id)
    refusal = refusal_for(user, slack_id)
    return refusal if refusal

    transaction do
      # The row lock stops two claims by the same person on different drops from both passing the limit check.
      user.lock!
      collected = user.ledger_entries.slack_drop.where(created_at: LIMIT_WINDOW.ago..).sum(:coins)
      return limit_reached if collected + coins > COIN_LIMIT

      won = self.class.where(id: id, claimed_at: nil)
                .update_all(claimed_by_id: user.id, claimed_at: Time.current, updated_at: Time.current) == 1
      return already_claimed unless won

      LedgerEntry.grant!(user: user, kind: :slack_drop, source: self, coins: coins)
    end

    SlackDropClaimedJob.perform_later(id)
    nil
  end

  def announcement = format(self.class.lines("#{kind}_drop").sample, coins: coins)

  def congratulation(slack_id) = format(self.class.lines(:claimed).sample, user: "<@#{slack_id}>", coins: coins)

  def blocks(text) = Slack::Blocks.render("slack_drops/open", drop: self, text: text)

  def claimed_blocks(text) = Slack::Blocks.render("slack_drops/claimed", drop: self, text: text)

  private

  def already_claimed = Refusal.new(text: "Someone already claimed this drop. Keep an eye out for the next one!")

  def expired = Refusal.new(text: "This drop expired after 24 hours. Keep an eye out for the next one!")

  def program_over = Refusal.new(text: "The program has ended. Coin drops can't be claimed anymore.")

  def limit_reached
    Refusal.new(text: "You've hit the limit of #{COIN_LIMIT} coins from drops in 7 days. " \
                      "Try again once some of those drops are more than 7 days old.")
  end

  def refusal_for(user, slack_id)
    if user.nil?
      Refusal.new(text: "You don't have an account on #{URI(Rails.application.config.app_url).host}. " \
                        "Sign up to collect drops.",
                  url: Rails.application.config.app_url, link_label: "Sign up for #{Keep::NAME}")
    elsif user.slack_drops_disabled? || user.suspended?
      Refusal.new(text: "An admin has disabled your ability to collect drops.")
    elsif user.hackatime_restricted?
      Refusal.new(text: "Your account is banned on Hackatime. You can't collect drops.")
    elsif user.aged_out?
      Refusal.new(text: "You're over 18. You can't collect drops any more.")
    elsif !user.id_verified?
      Refusal.new(text: "Your identity isn't verified yet, so you can't collect drops. Finish verifying with Hack Club first.")
    elsif huddle? && !slack_huddle.present_for?(slack_id, SlackHuddle::MIN_PRESENCE)
      Refusal.new(text: "You haven't been in the huddle for more than five minutes.")
    end
  end
end
