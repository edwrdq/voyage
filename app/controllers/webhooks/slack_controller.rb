# frozen_string_literal: true

module Webhooks
  # Slack's Events API and interactivity requests, verified by the signing secret.
  class SlackController < ActionController::Base
    include Throttling

    MAX_AGE = 5.minutes

    skip_forgery_protection

    throttle to: 600, within: 1.minute, with: -> { head :too_many_requests }, only: :events
    # Every member's presses come from Slack's few addresses, and one game can take many presses.
    throttle to: 3000, within: 1.minute, name: "interactions", with: -> { head :too_many_requests }, only: :interactions

    before_action :verify_signature!

    def events
      return render(plain: params[:challenge]) if params[:type] == "url_verification"

      event = params[:event]&.to_unsafe_h
      receive(event) if params[:type] == "event_callback" && event.present? && drops_channel?(event["channel"])
      head :ok
    end

    def interactions
      payload = JSON.parse(params.require(:payload))
      case payload["type"]
      when "block_actions" then press(payload, Array(payload["actions"]).first)
      when "view_submission" then submit_answers(payload)
      end
      head :ok unless performed?
    rescue JSON::ParserError
      head :bad_request
    end

    private

    def press(payload, action)
      action_id = action.to_h["action_id"].to_s
      if action_id == SlackDrop::CLAIM_ACTION
        claim(SlackDrop.find_by(id: action["value"]), payload)
      elsif action_id.start_with?(SlackDrop::PLAY_ACTION)
        play(payload, action["value"].to_s)
      end
    end

    def claim(drop, payload)
      return if drop.nil?

      slack_id = payload.dig("user", "id")
      if drop.prize_bait?
        refusal = drop.take_bait(slack_id)
        reply(drop, slack_id, "slack_drops/trap") if refusal.nil?
      elsif drop.game
        refusal = drop.refusal(slack_id) || open_game(drop, payload)
      else
        refusal = drop.claim(slack_id)
      end
      reply(drop, slack_id, "slack_drops/refusal", refusal: refusal) if refusal
    end

    def open_game(drop, payload)
      attempt = SlackDropAttempt.start!(drop, payload.dig("user", "id"))
      view_id = interaction_client.open_view(trigger_id: payload["trigger_id"], view: attempt.view)
      hide_symbols_later(attempt, view_id)
      nil
    rescue Slack::Client::Error => e
      Rails.logger.warn("[slack] drop #{drop.id} game didn't open: #{e.message}")
      SlackDrop::Refusal.new(text: SlackDrop.message(:open_failed))
    end

    # A game button's value is "round:move".
    def play(payload, value)
      view_id = payload.dig("view", "id")
      attempt = find_attempt(payload)
      return if attempt.nil?

      round, move = value.split(":", 2)
      view = attempt.play(round.to_i, move)
      interaction_client.update_view(view_id: view_id, view: view)
      hide_symbols_later(attempt, view_id) if attempt.round != round.to_i
    rescue Slack::Client::Error => e
      Rails.logger.warn("[slack] game view #{view_id} didn't update: #{e.message}")
    end

    def interaction_client = Slack::Client.new(timeout: Slack::Client::INTERACTION_TIMEOUT)

    def submit_answers(payload)
      return if payload.dig("view", "callback_id") != SlackDrop::PLAY_ACTION

      attempt = find_attempt(payload)
      return if attempt.nil?

      round = payload.dig("view", "private_metadata").split(":").last.to_i
      render json: { response_action: "update", view: attempt.play(round, answers(payload)) }
    end

    def find_attempt(payload)
      id = payload.dig("view", "private_metadata").to_s.split(":").first
      SlackDropAttempt.find_by(id: id, slack_id: payload.dig("user", "id"))
    end

    # Each input's action_id with what was typed or picked.
    def answers(payload)
      payload.dig("view", "state", "values").to_h.values.reduce({}, :merge).transform_values do |input|
        next input["selected_options"].pluck("value") if input.key?("selected_options")

        input["value"] || input.dig("selected_option", "value")
      end
    end

    def hide_symbols_later(attempt, view_id)
      return unless attempt.showing_symbols?

      SlackDropHideSymbolsJob.set(wait: SlackDrop::Memory::SHOWN_FOR).perform_later(attempt.id, attempt.round, view_id)
    end

    def reply(drop, slack_id, template, **locals)
      blocks = Slack::Blocks.render(template, **locals)
      SlackEphemeralJob.perform_later(channel: drop.channel_id, user: slack_id, text: Slack::Blocks.fallback(blocks),
                                      blocks: blocks, thread_ts: drop.thread_ts)
    end

    def receive(event)
      message = event["subtype"] == "message_changed" ? event["message"] : event

      if message&.dig("room").present?
        SlackHuddle.observe!(channel_id: event["channel"], thread_ts: message["ts"], room: message["room"],
                             joined_at: joined_at(event))
      elsif SlackDrop.counts?(event) && !SlackDrop.repeated?(event) && !SlackDrop.over_user_rate?(event)
        SlackDrop.maybe_drop_for_message!(event)
      end

      SlackHuddle.enqueue_overdue_drops
    end

    # Only the huddle's opening message knows when its first participants joined.
    def joined_at(event)
      started = event.dig("room", "date_start").to_i
      event["subtype"] == "huddle_thread" && started.positive? ? Time.zone.at(started) : Time.current
    end

    def drops_channel?(channel)
      SlackDrop.enabled? && channel.present? && channel == SlackDrop.channel_id
    end

    def verify_signature!
      secret = Rails.application.config.slack.signing_secret
      timestamp = request.headers["X-Slack-Request-Timestamp"].to_s
      signature = request.headers["X-Slack-Signature"].to_s
      return head(:unauthorized) if secret.blank? || timestamp.blank? || signature.blank?
      return head(:unauthorized) if (Time.current.to_i - timestamp.to_i).abs > MAX_AGE.to_i

      expected = "v0=#{OpenSSL::HMAC.hexdigest('SHA256', secret, "v0:#{timestamp}:#{request.raw_post}")}"
      head :unauthorized unless ActiveSupport::SecurityUtils.secure_compare(expected, signature)
    end
  end
end
