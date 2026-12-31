# frozen_string_literal: true

class SubmittedElsewhereSweepJob < ApplicationJob
  MAX_FAILURES_IN_A_ROW = 3

  queue_as :default
  limits_concurrency to: 1, key: "submitted-elsewhere-sweep", duration: 2.hours, on_conflict: :discard

  def perform
    return unless Fraud::Client.configured?

    client = Fraud::Client.new
    failures = 0
    Project.submitted.where.not(fraud_project_id: nil).includes(:user).find_each do |project|
      id = project.fraud_project_id
      submissions = client.other_submissions(id)
      failures = 0
      project.flag_submitted_elsewhere!(id, submissions)
    rescue Fraud::Client::Error => e
      Rails.logger.warn("[fraud] project #{project.id} not checked for other programs: #{e.message}")
      next if e.is_a?(Fraud::Client::Refused) && e.status == 404

      failures += 1
      next if failures < MAX_FAILURES_IN_A_ROW

      Sentry.capture_exception(e, extra: { project_id: project.id })
      break
    rescue StandardError => e
      Rails.logger.warn("[fraud] project #{project.id} not checked for other programs: #{e.message}")
      Sentry.capture_exception(e, extra: { project_id: project.id })
    end
  end
end
