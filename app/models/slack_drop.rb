# frozen_string_literal: true

# A prize Cecil posts in the drops channel with a claim button. The first eligible person to press it wins,
# or the first to solve the drop's game if it has one. Bait drops look like coins and pay nothing.
class SlackDrop < ApplicationRecord
  COINS = 2
  SHELLS = (10..20)
  CLAIM_ACTION = "claim_drop"
  # Game buttons add a suffix, because Slack needs every action_id in a view to be different.
  PLAY_ACTION = "play_drop"
  # Percentages for message drops while the slack_drop_games flag is on. Without it, and in huddles, a drop is
  # always coins without a game.
  PRIZE_ODDS = { "coins" => 50, "shells" => 25, "bait" => 17, "message_boat" => 7, "gem" => 1 }.freeze
  FAIRGROUNDS_PRIZES = %w[shells message_boat].freeze
  # Nil is a plain claim button.
  GAMES_FOR = {
    "coins" => [ nil, "coin_flip", "customs", "captcha", "affirm" ],
    "shells" => %w[coin_flip customs captcha memory affirm],
    "message_boat" => %w[captcha memory dig affirm],
    "gem" => %w[memory dig affirm],
    "bait" => [ nil ]
  }.freeze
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
  SHELL_LIMIT = 40
  LIMIT_WINDOW = 7.days
  GEM_WINDOW = 30.days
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
  enum :prize, { coins: 0, shells: 1, message_boat: 2, gem: 3, bait: 4 }, prefix: true, validate: true
  enum :game, { coin_flip: 0, customs: 1, captcha: 2, memory: 3, dig: 4, affirm: 5 },
       prefix: true, validate: { allow_nil: true }

  belongs_to :slack_huddle, optional: true
  belongs_to :claimed_by, class_name: "User", optional: true
  has_many :ledger_entries, as: :source, dependent: :restrict_with_error
  has_many :shell_entries, as: :source, dependent: :restrict_with_error
  has_many :attempts, class_name: "SlackDropAttempt", dependent: :delete_all

  validates :channel_id, presence: true
  validates :coins, numericality: { only_integer: true, greater_than: 0 }, if: -> { prize_coins? || prize_bait? }
  validates :shells, numericality: { only_integer: true, greater_than: 0 }, if: :prize_shells?
  validates :slack_huddle, presence: true, if: :huddle?

  def self.lines(key) = LINES.fetch(key.to_s)

  def self.message(key, **values) = format(lines(:messages).fetch(key.to_s), **values)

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

      prize, game = "coins", nil
      if Flipper.enabled?(:slack_drop_games)
        prize = roll_prize
        game = roll_game(prize)
      end
      create!(kind: :messages, channel_id: channel_id, prize: prize, game: game,
              coins: %w[coins bait].include?(prize) ? COINS : 0,
              shells: prize == "shells" ? rand(SHELLS) : 0)
    end
    SlackDropPostJob.perform_later(drop.id) if drop
    drop
  end

  def self.roll_prize
    roll = rand(PRIZE_ODDS.values.sum)
    prize = PRIZE_ODDS.find { |_, odds| (roll -= odds).negative? }.first
    FAIRGROUNDS_PRIZES.include?(prize) && !fairgrounds_prizes? ? "coins" : prize
  end

  def self.roll_game(prize) = GAMES_FOR.fetch(prize).sample

  # Anyone can win a drop, so shells and boats wait until both flags are on for everyone.
  def self.fairgrounds_prizes? = Flipper.enabled?(:fairgrounds) && Flipper.enabled?(:silver_shells)

  def self.drop_in_huddle!(huddle)
    create!(kind: :huddle, slack_huddle: huddle, channel_id: huddle.channel_id,
            thread_ts: huddle.thread_ts, coins: COINS).tap do |drop|
      SlackDropPostJob.perform_later(drop.id)
    end
  end

  scope :newest_first, -> { order(created_at: :desc, id: :desc) }

  def claimed? = claimed_at.present?

  def won_by?(slack_id) = claimed? && claimed_by&.slack_id == slack_id

  def game_rules = self.class.const_get(game.camelize)

  def prize_label
    case prize
    when "shells" then "#{shells} silver shells"
    when "message_boat" then "a message boat"
    when "gem" then "a gem"
    else "#{coins} coins"
    end
  end

  def prize_emoji = { "shells" => "🐚", "message_boat" => "⛵", "gem" => "💎" }.fetch(prize, "🪙")

  def permalink
    return nil if message_ts.blank?

    url = "#{Rails.application.config.slack.workspace_url}/archives/#{channel_id}/p#{message_ts.delete('.')}"
    thread_ts.present? ? "#{url}?thread_ts=#{thread_ts}&cid=#{channel_id}" : url
  end

  # Why `slack_id` can't win this drop, or nil when they can.
  def refusal(slack_id, user = User.find_by(slack_id: slack_id))
    return already_claimed if claimed?

    closed || refusal_for(user, slack_id) || limit_refusal(user)
  end

  # Returns nil when `slack_id` won the drop, otherwise a Refusal to show them. A drop with a game is
  # claimed by SlackDropAttempt#play once the game is solved.
  def claim(slack_id)
    user = User.find_by(slack_id: slack_id)
    refused = refusal(slack_id, user)
    return refused if refused

    transaction do
      # The row lock stops two claims by the same person on different drops from both passing the limit check.
      user.lock!
      refused = limit_refusal(user)
      return refused if refused

      won = self.class.where(id: id, claimed_at: nil)
                .update_all(claimed_by_id: user.id, claimed_at: Time.current, updated_at: Time.current) == 1
      return already_claimed unless won

      pay(user)
    end

    SlackDropClaimedJob.perform_later(id)
    nil
  end

  # Counts one more person who pressed a bait drop. Returns a Refusal once the drop has closed.
  def take_bait(slack_id)
    refused = closed
    return refused if refused

    attempt = SlackDropAttempt.create_or_find_by!(slack_drop: self, slack_id: slack_id)
    SlackDropBaitTakenJob.perform_later(id) if attempt.previously_new_record?
    nil
  end

  def announcement
    format(self.class.lines("#{prize_coins? ? kind : prize}_drop").sample, coins: coins, prize: prize_label)
  end

  def congratulation(slack_id)
    format(self.class.lines(prize_coins? ? :claimed : :claimed_prize).sample,
           user: "<@#{slack_id}>", coins: coins, prize: prize_label)
  end

  # Nil until someone has pressed a bait drop.
  def bait_count_text
    return nil unless prize_bait?

    count = attempts.count
    return nil if count.zero?

    count == 1 ? self.class.message(:fallen_one) : self.class.message(:fallen_many, count: count)
  end

  def blocks(text) = Slack::Blocks.render("slack_drops/open", drop: self, text: text)

  def claimed_blocks(text) = Slack::Blocks.render("slack_drops/claimed", drop: self, text: text)

  private

  def already_claimed = Refusal.new(text: "Someone already claimed this drop. Keep an eye out for the next one!")

  def expired = Refusal.new(text: "This drop expired after 24 hours. Keep an eye out for the next one!")

  def program_over = Refusal.new(text: "The program has ended. Drops can't be claimed anymore.")

  def closed
    return expired if created_at < CLAIMABLE_FOR.ago

    program_over if Setting.current.program_over?
  end

  # The caller holds the user row lock and has just won the drop.
  def pay(user)
    case prize
    when "coins" then LedgerEntry.grant!(user: user, kind: :slack_drop, source: self, coins: coins)
    when "gem" then LedgerEntry.grant!(user: user, kind: :slack_drop, source: self, coins: 0, gems: 1)
    when "shells" then ShellEntry.drop!(self, user)
    when "message_boat" then user.increment!(:message_boats_owned)
    else raise ArgumentError, "a #{prize} drop has no prize"
    end
  end

  def limit_refusal(user)
    won = self.class.where(claimed_by: user, prize: prize)

    case prize
    when "coins"
      collected = user.ledger_entries.slack_drop.where(created_at: LIMIT_WINDOW.ago..).sum(:coins)
      coin_limit_reached if collected + coins > COIN_LIMIT
    when "shells"
      collected = won.where(claimed_at: LIMIT_WINDOW.ago..).sum(:shells)
      refuse(:shell_limit, limit: SHELL_LIMIT) if collected + shells > SHELL_LIMIT
    when "message_boat"
      if won.exists?(claimed_at: LIMIT_WINDOW.ago..)
        refuse(:boat_limit)
      elsif user.message_boats_owned >= MessageBoat::MAX_OWNED
        refuse(:boats_full, limit: MessageBoat::MAX_OWNED)
      end
    when "gem"
      refuse(:gem_limit) if won.exists?(claimed_at: GEM_WINDOW.ago..)
    end
  end

  def refuse(key, **values) = Refusal.new(text: self.class.message(key, **values))

  def coin_limit_reached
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
