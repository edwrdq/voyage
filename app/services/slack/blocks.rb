# frozen_string_literal: true

module Slack
  # Renders a `.slack_message.slocks` view into a Block Kit `blocks` array, or a `.slack_modal.slocks` view into a modal.
  module Blocks
    def self.render(template, **locals) = render_json(template, :slack_message, locals).fetch("blocks")

    def self.modal(template, **locals) = render_json(template, :slack_modal, locals)

    def self.render_json(template, format, locals)
      JSON.parse(ApplicationController.render(template: template, formats: [ format ], layout: false, locals: locals))
    end
    private_class_method :render_json

    # Shown in push notifications and by clients that can't draw blocks.
    def self.fallback(blocks)
      blocks.flat_map { |block| texts(block) }.compact_blank.join("\n\n")
    end

    def self.texts(block)
      case block["type"]
      when "header", "section"
        [ block.dig("text", "text"), *Array(block["fields"]).map { |field| field["text"] } ]
      when "context"
        [ block["elements"].filter_map { |element| element["text"] }.join(" ") ]
      when "actions"
        block["elements"].filter_map { |element| "<#{element['url']}|#{element.dig('text', 'text')}>" if element["url"] }
      else
        []
      end
    end
    private_class_method :texts
  end
end
