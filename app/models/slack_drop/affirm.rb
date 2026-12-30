# frozen_string_literal: true

class SlackDrop
  module Affirm
    TITLE = "Claim your prize"
    WORD = "AFFIRM"

    def self.deal = {}

    def self.play(_puzzle, answers) = answers["word"].to_s.strip.casecmp?(WORD) ? :won : :lost
  end
end
