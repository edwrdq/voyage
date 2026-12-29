# frozen_string_literal: true

require "test_helper"

class AgedOutTest < ActionDispatch::IntegrationTest
  setup do
    @user = create_user(aged_out: true, username: "bramric")
    sign_in_as @user
  end

  test "the new submission form is closed to them" do
    get new_project_path
    assert_redirected_to projects_path
    assert_match(/over 18/i, flash[:alert])

    assert_no_difference -> { Project.count } do
      post projects_path, params: { project: { title: "A Thing", description: "It does things." } }
    end
  end

  test "what they already had, they can still edit and ship" do
    @user.update!(aged_out: false)
    edited = create_project(user: @user)
    project = create_project(user: @user)
    @user.update!(aged_out: true)

    patch project_path(edited), params: { project: { description: "Now it does more things." } }
    assert_redirected_to project_path(edited)

    get project_path(project)
    File.write(Rails.root.join("tmp/screenshots/aged_out_ship.html"), response.body)
    assert_not_includes response.body, "Your identity needs to be verified"

    assert project.ship!(actor: @user)
    assert project.reload.submitted?
  end

  test "they can keep logging work on a project they already had" do
    @user.update!(aged_out: false)
    project = create_project(user: @user, hackatime_names: %w[thing])
    @user.update!(aged_out: true)
    project.hackatime_links.first.update!(counted_seconds: 8.hours.to_i)

    assert_difference "Devlog.count", 1 do
      post project_devlogs_path(project),
           params: { devlog: { body: "Finished the last level and fixed the save file getting wiped on quit." } }
    end
    assert_redirected_to project_path(project)
  end

  test "a suspended member still can't ship" do
    project = create_project(user: create_user)
    project.user.update_columns(suspended_at: Time.current)

    assert_not project.ship!(actor: project.user)
    assert project.reload.draft?
  end

  test "a verified member of 19 whom Hack Club Auth calls not eligible is aged out at sign-in" do
    member = sign_in_over_age(create_user)

    get new_project_path
    assert_redirected_to projects_path
    follow_redirect!
    assert_select "main", text: /You're over 18, so you can't start new projects\. You can still spend your coins\./
    save "projects"

    sign_in_as create_user(admin: true)
    get admin_user_path(member)
    assert_select "[data-testid='standing-chips']", text: /Aged out/
  end

  test "the recheck ages out a member and lifts it again once Hack Club Auth marks them eligible" do
    member = create_user(hca_access_token: "token", birthday: 19.years.ago.to_date)
    project = create_project(user: member)
    assert_not member.aged_out?

    stub_hca_me({ "verification_status" => "verified", "ysws_eligible" => false })
    RefreshVerificationsJob.perform_now
    assert member.reload.aged_out?

    sign_in_over_age(member)
    get project_path(project)
    assert_select "#ship-blockers", text: /You're over 18, so you can't ship this project/
    save "draft"

    stub_hca_me({ "verification_status" => "verified", "ysws_eligible" => true })
    member.update_columns(verification_checked_at: nil)
    RefreshVerificationsJob.perform_now
    assert_not member.reload.aged_out?
  end

  test "age or a missing eligibility alone doesn't age a member out" do
    over = 19.years.ago.to_date
    assert_not create_user(verification_status: "verified", birthday: over).aged_out?
    assert_not create_user(verification_status: "pending", ysws_eligible: false, birthday: over).aged_out?
    assert_not create_user(verification_status: "verified", ysws_eligible: false, birthday: over + 1.day).aged_out?
    assert_not create_user(verification_status: "verified", ysws_eligible: false).aged_out?
  end

  test "a new member who is already 19 gets a home tour they can finish" do
    create_published_campaign
    sign_in_over_age(create_user(tour_seen_at: nil, island_tour_seen_at: nil))

    get overview_path
    tour = css_select("[data-controller='tour']").sole
    assert_not_includes tour["data-tour-steps-value"], "making your first project"
    assert_select "[data-controller='tour'] a[data-tour-target='skip']", count: 0
    assert_select "[data-controller='tour'] button[data-tour-target='skip']", count: 1
    save "home_tour"

    get projects_path
    assert_select "[data-controller='tour']", count: 0
  end

  private

  def sign_in_over_age(user)
    sign_in_as user, verification_status: "verified", ysws_eligible: false, birthdate: 19.years.ago.to_date.iso8601
    user.reload
  end

  def save(name)
    FileUtils.mkdir_p(Rails.root.join("tmp/screenshots/aged-out"))
    File.write(Rails.root.join("tmp/screenshots/aged-out/#{name}.html"), response.body)
  end
end
