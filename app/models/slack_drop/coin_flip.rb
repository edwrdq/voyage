# frozen_string_literal: true

class SlackDrop
  # Every game has the same two methods: `deal` returns a new puzzle, and `play` applies a move to that
  # puzzle and returns :won, :lost or :playing.
  module CoinFlip
    TITLE = "Heads or tails"
    SIDES = { "heads" => "Heads", "tails" => "Tails" }.freeze

    def self.deal = {}

    def self.play(_puzzle, guess) = guess == SIDES.keys.sample ? :won : :lost
  end
end
