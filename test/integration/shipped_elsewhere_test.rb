# frozen_string_literal: true

require "test_helper"

class ShippedElsewhereTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  REPO = "maker/a-thing"
  README = "# A Thing\n\nIt sorts parcels."

  setup do
    stub_github_repo(REPO, readme: README, paths: %w[README.md src/main.py], id: 100)
    stub_page("https://a-thing.example/")
  end

  test "every spelling of a GitHub repository is looked up as the same repository" do
    stub_ships_lookup("https://github.com/maker/a-thing", [ ship ])

    [ "https://github.com/maker/a-thing", "http://www.github.com/maker/a-thing/", "https://GitHub.com/maker/a-thing.git",
      "https://github.com/maker/a-thing.git/", "https://github.com//maker/a-thing?tab=readme-ov-file#install",
      "https://github.com/maker/a%2Dthing", "https://github.com/maker/a-thing/tree/main",
      "https://github.com/maker/a-thing/releases", "https://api.github.com/repos/maker/a-thing",
      "https://raw.githubusercontent.com/maker/a-thing/main/README.md",
      "https://maker.github.io/a-thing/" ].each do |url|
      stub_page(url) unless url.match?(%r{//(www\.|api\.)?github\.com}i)
      result = check(repo_url: url)
      assert result.failed?, "#{url}: #{result.status} #{result.message}"
      assert_includes result.evidence.join, "Battletown"
    end
  end

  test "an earlier ship under the repository's old name is found and shown to the reviewer" do
    stub_renamed_repo("maker/old-name", id: 100, full_name: REPO)
    stub_ships_list([ ship(id: "rec2", code_url: "github.com/maker/old-name", hours: 4.53) ], github_username: "maker")
    project = project_with(repo_url: "https://github.com/#{REPO}")

    result = check(project: project)
    assert result.failed?
    assert_includes result.evidence.join, "old-name"
    assert_includes result.evidence.join, "4.53"

    sign_in_as create_user(admin: true)
    get review_project_checks_path(project)
    assert_response :success
    assert_select "li", text: /Battletown/
    assert_select "li", text: /didn't say/
    save_artifact("shipped_elsewhere_review")

    project.update_columns(submitted_elsewhere: true, elsewhere_programs: "Battletown")
    get review_project_checks_path(project)
    assert_select "li", text: /didn't say/, count: 0
  end

  test "a link that redirects to a shipped GitHub repository is followed" do
    stub_page("https://short.example/thing", status: 302, headers: { "Location" => "https://github.com/#{REPO}" })
    stub_page("https://github.com/#{REPO}")
    stub_ships_lookup("https://github.com/#{REPO}", [ ship ])

    assert check(repo_url: "https://short.example/thing").failed?
  end

  test "a repository on another host is looked up by its link and by the link it redirects to" do
    stub_page("https://codeberg.org/maker/old", status: 301, headers: { "Location" => "https://codeberg.org/maker/new" })
    stub_page("https://codeberg.org/maker/new")
    stub_ships_lookup("https://codeberg.org/maker/new", [ ship(code_url: "https://codeberg.org/maker/new") ])

    assert check(repo_url: "https://codeberg.org/maker/old").failed?
  end

  test "a repository that moved to another owner is found through the member's Slack ID" do
    stub_renamed_repo("previous/a-thing", id: 100, full_name: REPO)
    stub_ships_list([ ship(code_url: "https://github.com/previous/a-thing") ], slack_id: "U0MAKER")

    assert check(project: project_with(user: create_user(slack_id: "U0MAKER"))).failed?
  end

  test "a ship with only the same demo link is reported as a weaker match" do
    stub_github_repo("maker/other", readme: README, paths: %w[src/main.py], id: 200)
    stub_ships_list([ ship(code_url: "https://github.com/maker/other", demo_url: "http://www.a-thing.example") ],
                    github_username: "maker")

    result = check
    assert result.failed?
    assert_match(/same demo link/i, result.message)
  end

  test "Voyage's own ships and unrelated ships don't count" do
    stub_github_repo("maker/other", readme: README, paths: %w[src/main.py], id: 200)
    stub_ships_lookup("https://github.com/#{REPO}", [ ship(program: { id: "voyage", name: "Voyage" }) ])
    stub_ships_list([ ship(code_url: "https://github.com/maker/other", demo_url: nil),
                      ship(id: "rec9", code_url: nil, demo_url: nil) ], github_username: "maker")

    result = check
    assert result.passed?, result.message
    assert_match(/approved/, result.message)
  end

  test "a ship with missing details is still reported" do
    stub_ships_lookup("https://github.com/#{REPO}", [ ship(program: nil, hours: nil, approved_at: nil, demo_url: nil) ])

    assert check.failed?
  end

  test "a failed request is an error unless a match was already found" do
    stub_request(:get, ships_url("/ships")).with(query: hash_including({})).to_return(status: 429)
    result = check
    assert result.errored?, result.status

    stub_ships_lookup("https://github.com/#{REPO}", [ ship ])
    result = check
    assert result.failed?
    assert_match(/couldn't/i, result.message)
  end

  test "a failed GitHub request for an earlier ship is an error, not a pass" do
    stub_ships_list([ ship(code_url: "https://github.com/maker/old-name", demo_url: nil) ], github_username: "maker")
    stub_github_json("/repos/maker/old-name", {}, status: 500)

    assert check.errored?
  end

  test "a long list is cut off and the result says so" do
    ships = 30.times.map { |i| ship(id: "rec#{i}", code_url: "https://github.com/maker/p#{i}", demo_url: nil) }
    ships.each_index { |i| stub_github_json("/repos/maker/p#{i}", { "message" => "Not Found" }, status: 404) }
    stub_ships_list(ships, github_username: "maker")

    result = check
    assert result.passed?, result.message
    assert_match(/15 of this member's 30/, result.message)
  end

  test "a ship approved by another program since the start date is flagged for an admin when the checks finish first" do
    project = project_approved_elsewhere(on: "2026-12-09")
    run = ProjectCheckRun.start!(project)
    perform_project_checks
    assert_not project.reload.flagged?, "flagged before it was shipped"

    project.ship!(actor: project.user, check_run: run.reload)
    assert_flagged_once(project)

    reviewer = create_reviewer
    sign_in_as reviewer
    post review_project_decision_path(project), params: {
      review_decision: { verdict: "approve", message: "Nice.", justification: "Checked." }
    }
    assert project.reload.submitted?

    sign_in_as create_user(admin: true)
    get review_root_path(list: "flagged")
    assert_select "[data-list=flagged] h3", text: project.title
    get review_project_path(project)
    assert_match(/Battletown approved this repository on 2026-12-09/, CGI.unescapeHTML(response.body))
    save_artifact("approved_elsewhere_flagged")
  end

  test "a ship made while the checks still run is flagged when they finish, and only once" do
    project = project_approved_elsewhere(on: "2026-12-20")
    run = ProjectCheckRun.start!(project)
    perform_enqueued_jobs(only: ProjectCheckJob)
    project.ship!(actor: project.user, check_run: run.reload)
    assert_not project.reload.flagged?

    perform_enqueued_jobs(only: ReviewerCheckJob)
    assert_flagged_once(project)

    project.unflag!(actor: create_user(admin: true), body: "Different hours.")
    rerun_checks(project)
    assert_not project.reload.flagged?, "flagged again after an admin cleared it"
  end

  test "a ship already flagged for something else keeps that flag and gets one comment" do
    project = project_approved_elsewhere(on: "2026-12-20")
    project.ship!(actor: project.user)
    project.flag!(actor: create_reviewer, body: "Padded commits.")
    2.times { rerun_checks(project) }

    assert_equal [ "Padded commits." ], project.events.where(kind: :flagged).pluck(:body)
    assert_equal 1, project.events.where(kind: :commented).where("body LIKE '%Battletown%'").count
  end

  test "a match from before the start date, without a date or with only the same demo link isn't flagged" do
    project = project_approved_elsewhere(on: "2026-12-08")
    project.ship!(actor: project.user)
    rerun_checks(project)
    assert_not project.reload.flagged?

    stub_ships_lookup("https://github.com/#{REPO}", [ ship(approved_at: nil) ])
    rerun_checks(project)
    assert_not project.reload.flagged?

    stub_ships_lookup("https://github.com/#{REPO}", [])
    stub_github_repo("maker/other", readme: README, paths: %w[src/main.py], id: 200)
    stub_ships_list([ ship(code_url: "https://github.com/maker/other", demo_url: "https://a-thing.example") ],
                    github_username: "maker")
    rerun_checks(project)
    assert_not project.reload.flagged?
  end

  test "a flagged reship goes back to an admin who rejected it but not to a reviewer" do
    { create_user(admin: true) => true, create_reviewer => false }.each do |rejecter, handed_back|
      project = project_approved_elsewhere(on: "2026-12-20")
      project.ship!(actor: project.user)
      project.reject!(reviewer: rejecter, reason: "Fix the README.")
      run = ProjectCheckRun.start!(project)
      perform_project_checks

      assert project.reload.ship!(actor: project.user, check_run: run.reload)
      assert project.reload.flagged?
      assert_equal handed_back, project.claimed_by_id == rejecter.id
    end
  end

  test "a reship without a match drops the flag from the last ship" do
    project = project_approved_elsewhere(on: "2026-12-20")
    project.ship!(actor: project.user)
    rerun_checks(project)
    assert project.reload.flagged?
    project.reject!(reviewer: create_user(admin: true), reason: "Use your own repository.")

    stub_ships_lookup("https://github.com/#{REPO}", [])
    run = ProjectCheckRun.start!(project)
    perform_project_checks
    assert project.reload.ship!(actor: project.user, check_run: run.reload)
    assert_not project.reload.flagged?
  end

  test "a flagged ship still records that its integrity check couldn't be sent" do
    project = project_approved_elsewhere(on: "2026-12-20")
    project.ship!(actor: project.user)
    rerun_checks(project)
    2.times { Fraud::Submitter.new(project.reload).send(:hold, "Telescreen could not be reached") }

    assert_flagged_once(project)
    assert_equal 1, project.events.where(kind: :commented).where("body LIKE 'The integrity check could not be sent%'").count
  end

  test "an approval with an impossible date is still reported but not flagged" do
    project = project_approved_elsewhere(on: "2026-02-31")
    project.ship!(actor: project.user)
    rerun_checks(project)

    assert_not project.reload.flagged?
    assert ProjectCheckRun.where(project: project).last.result_list.find { |row| row.key == "shipped_elsewhere" }.failed?
  end

  private

  def project_approved_elsewhere(on:)
    Setting.current.update!(default_hackatime_start_on: Date.new(2026, 12, 9))
    stub_ships_lookup("https://github.com/#{REPO}", [ ship(approved_at: "#{on}T00:00:00Z") ])
    project_with(repo_url: "https://github.com/#{REPO}")
  end

  def rerun_checks(project)
    ProjectCheckRun.start!(project)
    perform_enqueued_jobs(only: ProjectCheckJob)
    perform_enqueued_jobs(only: ReviewerCheckJob)
  end

  def assert_flagged_once(project)
    assert project.reload.flagged?
    assert_equal 1, project.events.where(kind: :flagged).count
  end

  def project_with(repo_url: "https://github.com/#{REPO}", user: create_user)
    create_project(user: user, checks_passed: false, repo_url: repo_url, demo_url: "https://a-thing.example/")
  end

  def check(project: nil, repo_url: "https://github.com/#{REPO}")
    project ||= project_with(repo_url: repo_url)
    run = ProjectCheckRun.start!(project)
    perform_project_checks
    run.reload.result_list.find { |result| result.key == "shipped_elsewhere" }
  end

  def ship(id: "rec1", code_url: "https://github.com/#{REPO}", program: { id: "battletown", name: "Battletown" }, **attrs)
    { id: id, name: "a-thing", program: program, code_url: code_url,
      canonical_code_url: code_url&.sub(%r{\Ahttps?://}, "")&.downcase, demo_url: "https://maker.example/demo",
      hours: 3.5, approved_at: "2026-12-20T00:00:00Z" }.merge(attrs)
  end

  def stub_renamed_repo(old, id:, full_name:)
    stub_github_json("/repos/#{old}", { "message" => "Moved Permanently" }, status: 301,
                     headers: { "Location" => github_url("/repositories/#{id}") })
    stub_github_json("/repositories/#{id}", { "id" => id, "full_name" => full_name, "default_branch" => "main" })
  end

  def save_artifact(name)
    path = Rails.root.join("tmp/screenshots/#{name}.html")
    FileUtils.mkdir_p(path.dirname)
    File.write(path, response.body)
  end
end
