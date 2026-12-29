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

    def self.play(puzzle, move)
      if move == HIDE
        puzzle["hidden"] = true
      elsif puzzle["hidden"] && SYMBOLS.key?(move)
        puzzle["pressed"] << move
      end
      return :playing if puzzle["pressed"].size < LENGTH

      puzzle["pressed"] == puzzle["symbols"] ? :won : :lost
    end
  end
end
