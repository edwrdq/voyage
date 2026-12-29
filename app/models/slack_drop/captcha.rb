# frozen_string_literal: true

class SlackDrop
  # The pictures and their answers are written by bin/bake-drop-captchas.
  module Captcha
    TITLE = "Voyage captcha"
    ISLANDS = YAML.load_file(Rails.root.join("config/slack/captchas.yml")).freeze
    SQUARES = 1..9
    PICK = "pick"
    CLEAR = "clear"

    def self.deal
      sigil = ISLANDS.keys.sample
      { "island" => sigil, "file" => ISLANDS.dig(sigil, "pictures").sample["file"] }
    end

    # A square's move is "pick:square" or "clear:square", so a double click can't undo itself. Any other move
    # is the submitted window.
    def self.play(puzzle, move)
      return check(puzzle) unless move.is_a?(String)

      action, square = move.split(":", 2)
      square = square.to_i
      return :playing unless SQUARES.include?(square)

      puzzle["picked"] = action == PICK ? picked(puzzle) | [ square ] : picked(puzzle) - [ square ]
      :playing
    end

    def self.check(puzzle)
      # Nil when a deploy removed the picture after it was dealt.
      picture = ISLANDS.dig(puzzle["island"], "pictures").find { it["file"] == puzzle["file"] }
      picture && picked(puzzle).sort == picture["answer"] ? :won : :lost
    end
    private_class_method :check

    def self.picked(puzzle) = puzzle.fetch("picked", [])

    def self.object(puzzle) = ISLANDS.dig(puzzle["island"], "object")

    def self.island_name(puzzle) = WorldMap::STATES.find { it["sigil"] == puzzle["island"] }.fetch("name")

    def self.picture_url(puzzle)
      "#{Rails.application.config.app_url}#{WorldMap.versioned("/slack-drops/#{puzzle["file"]}")}"
    end
  end
end
