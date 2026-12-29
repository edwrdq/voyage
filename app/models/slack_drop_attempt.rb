# frozen_string_literal: true

# One Slack user's try at a drop's game, or their press on a bait drop. The puzzle holds the answer, so it
# never goes into the modal's metadata.
class SlackDropAttempt < ApplicationRecord
  belongs_to :slack_drop

  validates :slack_id, presence: true

  def self.start!(drop, slack_id)
    create_or_find_by!(slack_drop: drop, slack_id: slack_id).tap do |attempt|
      attempt.with_lock do
        attempt.solved = false
        attempt.deal
        attempt.save!
      end
    end
  end

  def deal
    self.round += 1
    self.puzzle = game.deal
  end

  # Applies one move and returns the modal to show next. A move from an earlier round, such as a double
  # click, changes nothing.
  def play(from_round, move)
    return won_view if slack_drop.won_by?(slack_id)

    refusal = slack_drop.refusal(slack_id)
    return result_view(refusal.text) if refusal

    outcome = with_lock { advance(from_round, move) }
    return view(retrying: outcome == :lost) unless solved?

    refusal = slack_drop.claim(slack_id)
    refusal.nil? || slack_drop.reload.won_by?(slack_id) ? won_view : result_view(refusal.text)
  end

  # Returns the modal without the symbols, or nil when the player is past that round.
  def hide_symbols(from_round)
    with_lock do
      return nil if round != from_round || !showing_symbols?

      advance(from_round, SlackDrop::Memory::HIDE)
    end
    view
  end

  def showing_symbols? = slack_drop.game_memory? && !solved? && !puzzle["hidden"]

  def view(retrying: false)
    Slack::Blocks.modal("slack_drops/games/#{slack_drop.game}",
                        attempt: self, puzzle: puzzle, game: game, retrying: retrying,
                        copy: SlackDrop.lines(:games).fetch(slack_drop.game))
  end

  private

  def game = slack_drop.game_rules

  def advance(from_round, move)
    return :stale if solved? || round != from_round

    outcome = game.play(puzzle, move)
    self.solved = true if outcome == :won
    deal if outcome == :lost
    save!
    outcome
  end

  def won_view = result_view("🎉 #{SlackDrop.message(:won, prize: slack_drop.prize_label)}")

  def result_view(text) = Slack::Blocks.modal("slack_drops/games/result", title_text: game::TITLE, text: text)
end
