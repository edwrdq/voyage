# frozen_string_literal: true

class SlackDrop
  # The pictures and their answers are written by bin/bake-drop-captchas.
  module Captcha
    TITLE = "Voyage captcha"
    ISLANDS = YAML.load_file(Rails.root.join("config/slack/captchas.yml")).freeze

    def self.deal
      sigil = ISLANDS.keys.sample
      { "island" => sigil, "file" => ISLANDS.dig(sigil, "pictures").sample["file"] }
    end

    def self.play(puzzle, answers)
      # Nil when a deploy removed the picture after it was dealt.
      picture = ISLANDS.dig(puzzle["island"], "pictures").find { it["file"] == puzzle["file"] }
      return :lost if picture.nil?

      Array(answers["squares"]).map(&:to_i).sort == picture["answer"] ? :won : :lost
    end

    def self.object(puzzle) = ISLANDS.dig(puzzle["island"], "object")

    def self.island_name(puzzle) = WorldMap::STATES.find { it["sigil"] == puzzle["island"] }.fetch("name")

    def self.picture_url(puzzle)
      "#{Rails.application.config.app_url}#{WorldMap.versioned("/slack-drops/#{puzzle["file"]}")}"
    end
  end
end
