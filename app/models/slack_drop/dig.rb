# frozen_string_literal: true

class SlackDrop
  module Dig
    TITLE = "Dig site"
    WIDTH = 4
    SQUARES = WIDTH * WIDTH
    DIGS = 5

    def self.deal = { "treasure" => rand(SQUARES), "dug" => [] }

    def self.play(puzzle, move)
      square = Integer(move, exception: false)
      return :playing if square.nil? || !square.between?(0, SQUARES - 1) || puzzle["dug"].include?(square)

      puzzle["dug"] << square
      return :won if square == puzzle["treasure"]

      puzzle["dug"].size < DIGS ? :playing : :lost
    end

    # A key under games.dig in config/slack/drops.yml, or nil before the first dig.
    def self.hint(puzzle)
      return nil if puzzle["dug"].empty?

      previous, last = puzzle["dug"].last(2).map { distance(it, puzzle["treasure"]) }
      return "first_miss" if last.nil?

      { -1 => "warmer", 0 => "same", 1 => "colder" }.fetch(last <=> previous)
    end

    def self.distance(from, to)
      (((from / WIDTH) - (to / WIDTH))**2) + (((from % WIDTH) - (to % WIDTH))**2)
    end
    private_class_method :distance
  end
end
