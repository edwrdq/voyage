# frozen_string_literal: true

require "test_helper"

class SubmittedElsewhereFlagTest < ActionDispatch::IntegrationTest
  setup do
    Setting.current.update!(default_hackatime_start_on: Date.new(2026, 12, 9))
    @project = shipped("ts-1")
    @admin = create_user(admin: true)
  end

  test "a ship that other programs also received is flagged for an admin with the programs and dates" do
    stub_other_submissions("ts-1", [ submission("Twisted", "2026-12-27"), submission("Molten", "2026-12-29") ])
    sweep

    assert @project.reload.flagged?
    assert_requested(:get, other_submissions_url("ts-1"), headers: { "Authorization" => "Bearer ysws_test" })

    sign_in_as create_reviewer
    post review_project_decision_path(@project), params: {
      review_decision: { verdict: "approve", message: "Nice.", justification: "Checked." }
    }
    assert @project.reload.submitted?

    sign_in_as @admin
    get review_project_path(@project)
    assert_response :success
    assert_select "p, div, li", text: /Twisted on 2026-12-27 and Molten on 2026-12-29/
    save_artifact("submitted_elsewhere_flagged")
  end

  test "a program that receives the project after an earlier sweep is still caught" do
    stub_other_submissions("ts-1", [])
    sweep
    assert_not @project.reload.flagged?

    stub_other_submissions("ts-1", [ submission("Twisted", "2026-12-27") ])
    sweep
    assert @project.reload.flagged?
  end

  test "a flag an admin cleared stays cleared until the project is shipped again" do
    stub_other_submissions("ts-1", [ submission("Twisted", "2026-12-27") ])
    sweep
    @project.reload.unflag!(actor: @admin, body: "Withdrawn from Twisted.")
    sweep
    assert_not @project.reload.flagged?
    assert_equal 1, @project.events.where(kind: :flagged).count

    travel 1.minute
    @project.reject!(reviewer: @admin, reason: "Fix the README.")
    assert @project.reload.ship!(actor: @project.user)
    @project.update_columns(fraud_project_id: "ts-2")
    stub_other_submissions("ts-2", [ submission("Twisted", "2026-12-27") ])
    sweep
    assert @project.reload.flagged?
  end

  test "a program that wasn't in the flag an admin cleared raises a new one" do
    stub_other_submissions("ts-1", [ submission("Twisted", "2026-12-27") ])
    sweep
    @project.reload.unflag!(actor: @admin, body: "Withdrawn from Twisted.")

    stub_other_submissions("ts-1", [ submission("Molten", "2026-12-29") ])
    sweep
    assert_match "Molten on 2026-12-29", @project.reload.flag_reasons.sole.body
  end

  test "a program found while the ship is still flagged is added to the reason" do
    stub_other_submissions("ts-1", [ submission("Twisted", "2026-12-27") ])
    sweep
    stub_other_submissions("ts-1", [ submission("Twisted", "2026-12-28"), submission("Molten", "2026-12-29") ])
    2.times { sweep }

    assert_match "Twisted on 2026-12-28 and Molten on 2026-12-29", @project.reload.flag_reasons.sole.body
    assert_equal 1, @project.events.where(kind: :commented).count
  end

  test "the flag is raised once a fraud flag it was noted beside is lowered automatically" do
    @project.flag!(actor: nil, body: "Deduction proposed.", details: { Project::DEDUCTION_FLAG => true })
    stub_other_submissions("ts-1", [ submission("Twisted", "2026-12-27") ])
    sweep
    @project.reload.clear_integrity!
    assert_not @project.reload.flagged?

    sweep
    assert_match "Twisted", @project.reload.flag_reasons.last.body
    assert @project.flagged?
  end

  test "a reship drops the flag from the last ship" do
    stub_other_submissions("ts-1", [ submission("Twisted", "2026-12-27") ])
    sweep
    @project.reload.reject!(reviewer: @admin, reason: "Withdraw it from Twisted.")
    assert @project.reload.ship!(actor: @project.user)
    assert_not @project.reload.flagged?
  end

  test "a ship already flagged for something else gets one comment" do
    @project.flag!(actor: create_reviewer, body: "Padded commits.")
    stub_other_submissions("ts-1", [ submission("Twisted", "2026-12-27") ])
    2.times { sweep }

    assert_equal [ "Padded commits." ], @project.events.where(kind: :flagged).pluck(:body)
    assert_equal 1, @project.events.where(kind: :commented).where("body LIKE '%Twisted%'").count
  end

  test "submissions from before hours count and unreadable entries are ignored" do
    stub_other_submissions("ts-1", [ submission("Coral", "2026-12-08"), { "program" => "Molten" }, "nonsense",
                                     { "program" => "Molten", "submittedAt" => "soon" },
                                     { "program" => " ", "submittedAt" => "2026-12-27T00:00:00.000Z" } ])
    sweep
    assert_not @project.reload.flagged?

    stub_request(:get, other_submissions_url("ts-1")).to_return(status: 200, body: "<html></html>")
    sweep
    assert_not @project.reload.flagged?
  end

  test "a long list of programs still fits in a flag" do
    stub_other_submissions("ts-1", Array.new(200) { |i| submission("Program #{i} #{'x' * 60}", "2026-12-27") })
    sweep
    assert @project.reload.flagged?
  end

  test "projects that are decided or not in Telescreen aren't looked up" do
    @project.update_columns(fraud_project_id: nil)
    rejected = shipped("ts-3")
    rejected.reject!(reviewer: @admin, reason: "No.")
    sweep
    assert_not_requested(:get, /other-submissions/)
  end

  test "a project whose lookup fails doesn't stop the ones after it" do
    other = shipped("ts-2")
    stub_other_submissions("ts-2", [ submission("Twisted", "2026-12-27") ])

    stub_request(:get, other_submissions_url("ts-1")).to_timeout
    sweep
    assert other.reload.flagged?

    other.unflag!(actor: @admin, body: "Withdrawn.")
    stub_other_submissions("ts-1", [ submission("Bad\u0000name", "2026-12-27") ])
    stub_other_submissions("ts-2", [ submission("Molten", "2026-12-27") ])
    sweep
    assert other.reload.flagged?
    assert_not @project.reload.flagged?
  end

  test "the sweep stops after several failures in a row but not for unknown projects" do
    ids = %w[ts-2 ts-3 ts-4 ts-5].each { |id| shipped(id) }
    stub_request(:get, /other-submissions/).to_return(status: 404)
    sweep
    assert_requested(:get, /other-submissions/, times: ids.size + 1)

    WebMock.reset_executed_requests!
    stub_request(:get, /other-submissions/).to_return(status: 429)
    sweep
    assert_requested(:get, /other-submissions/, times: SubmittedElsewhereSweepJob::MAX_FAILURES_IN_A_ROW)
  end

  test "nothing is looked up without a Telescreen key" do
    with_fraud(api_key: nil) { SubmittedElsewhereSweepJob.perform_now }
    assert_not_requested(:get, /other-submissions/)
  end

  private

  def sweep = with_fraud { SubmittedElsewhereSweepJob.perform_now }

  def shipped(fraud_id)
    create_shipped_project.tap { |project| project.update_columns(fraud_project_id: fraud_id) }
  end

  def submission(program, date) = { "program" => program, "submittedAt" => "#{date}T09:30:00.000Z" }

  def other_submissions_url(id) = "#{fraud_projects_url}/#{id}/other-submissions"

  def stub_other_submissions(id, submissions)
    stub_request(:get, other_submissions_url(id))
      .to_return(status: 200, body: { submissions: submissions }.to_json, headers: { "Content-Type" => "application/json" })
  end

  def save_artifact(name)
    path = Rails.root.join("tmp/screenshots/#{name}.html")
    FileUtils.mkdir_p(path.dirname)
    File.write(path, response.body)
  end
end
