# frozen_string_literal: true

class SubmittedElsewhereSweepJob < ApplicationJob
  queue_as :default

  def perform
    return unless Fraud::Client.configured?

    client = Fraud::Client.new
    Project.submitted.where.not(fraud_project_id: nil).includes(:user).find_each do |project|
      next if project.noted_this_ship?(Project::SUBMITTED_ELSEWHERE_FLAG)

      id = project.fraud_project_id
      project.flag_submitted_elsewhere!(id, client.other_submissions(id))
    rescue Fraud::Client::Refused => e
      # 404 is also the answer from a Telescreen without this endpoint.
      Rails.logger.warn("[fraud] #{e.message}") unless e.status == 404
    end
  rescue Fraud::Client::Error => e
    Rails.logger.warn("[fraud] stopped checking for submissions to other programs: #{e.message}")
  end
end
