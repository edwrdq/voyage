# frozen_string_literal: true

class SlackDropHideSymbolsJob < SlackApiJob
  def perform(attempt_id, round, view_id)
    view = SlackDropAttempt.find_by(id: attempt_id)&.hide_symbols(round)
    Slack::Client.new.update_view(view_id: view_id, view: view) if view
  end
end
