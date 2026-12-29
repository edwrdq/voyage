# frozen_string_literal: true

module Admin
  class SlackDropsController < BaseController
    STATUSES = { "" => "All", "claimed" => "Claimed", "unclaimed" => "Unclaimed" }.freeze

    def index
      drops = SlackDrop.newest_first.includes(:claimed_by)
      drops = drops.where.not(claimed_at: nil) if params[:status] == "claimed"
      drops = drops.not_prize_bait.where(claimed_at: nil) if params[:status] == "unclaimed"
      @drops = paginate(drops, per: 50)
      @bait_counts = SlackDropAttempt.where(slack_drop_id: @drops.select(&:prize_bait?)).group(:slack_drop_id).count

      @total = SlackDrop.count
      @claimed = SlackDrop.where.not(claimed_at: nil).count
      @bait = SlackDrop.prize_bait.count
      @coins_paid = LedgerEntry.slack_drop.sum(:coins)
      @active_huddles = SlackHuddle.active.order(:next_drop_at)
      @active_posters = SlackDrop.active_poster_count
      @message_drop_odds = SlackDrop.message_drop_odds(@active_posters)
      @cooldown_ends_at = SlackDrop.message_cooldown_ends_at
      @disabled_users = paginate(User.where.not(slack_drops_disabled_at: nil).order(slack_drops_disabled_at: :desc),
                                 param: :disabled_page, per: 25)
    end
  end
end
