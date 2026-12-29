# frozen_string_literal: true

class SlackDrop
  module Memory
    TITLE = "Chest memory"
    SYMBOLS = {
      "shell" => "🐚", "anchor" => "⚓", "crab" => "🦀", "compass" => "🧭", "octopus" => "🐙", "key" => "🗝️"
    }.freeze
    LENGTH = 3
    SHOWN_FOR = 3.seconds
    HIDE = "hide"

    def self.deal = { "symbols" => Array.new(LENGTH) { SYMBOLS.keys.sample }, "pressed" => [], "hidden" => false }

    # A symbol's move is "position:symbol", so a double click can't fill two positions.
    def self.play(puzzle, move)
      position, symbol = move.to_s.split(":", 2)
      if move == HIDE
        puzzle["hidden"] = true
      elsif puzzle["hidden"] && SYMBOLS.key?(symbol) && position == puzzle["pressed"].size.to_s
        puzzle["pressed"] << symbol
      end
      return :playing if puzzle["pressed"].size < LENGTH

      puzzle["pressed"] == puzzle["symbols"] ? :won : :lost
    end
  end
end
