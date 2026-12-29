# frozen_string_literal: true

class SlackDrop
  module Customs
    TITLE = "Customs form"
    ITEMS = {
      "shells" => "🐚", "parrots" => "🦜", "lanterns" => "🏮", "maps" => "🗺️", "coconuts" => "🥥",
      "umbrellas" => "☂️", "crabs" => "🦀", "teapots" => "🫖", "books" => "📚", "candles" => "🕯️"
    }.freeze
    PACKED = 4

    def self.deal
      packed = ITEMS.keys.sample(PACKED).index_with { rand(2..9) }
      counted = packed.keys.sample
      asked = (packed.keys - [ counted ] + (ITEMS.keys - packed.keys).sample(PACKED - 1)).sample(2)
      # An array, because jsonb doesn't keep the order of an object's keys.
      { "packed" => packed.to_a, "asked" => asked, "counted" => counted }
    end

    def self.play(puzzle, answers)
      packed = puzzle["packed"].to_h
      expected = puzzle["asked"].each_with_index.to_h { |item, i| [ "asked_#{i}", packed.key?(item) ? "yes" : "no" ] }
      expected["counted"] = packed.fetch(puzzle["counted"]).to_s
      answers == expected ? :won : :lost
    end
  end
end
