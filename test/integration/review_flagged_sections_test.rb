# frozen_string_literal: true

require "test_helper"

# Ways the split could go wrong: a project in both sections or neither, one still in review or in its fraud check listed
# as waiting on an admin, the tab count losing a section, or the empty state shown beside a filled section.
class ReviewFlaggedSectionsTest < ActionDispatch::IntegrationTest
  setup { sign_in_as create_user(admin: true) }

  test "flagged projects through both reviews are listed apart from the others" do
    deduction = checked(approved("Deduction"), passed: true, deflate_seconds: 1800)
    could_not_review = checked(approved("Could not review"), passed: false, could_not_review: true)
    unapproved = checked(create_shipped_project(title: "Not approved yet"), passed: true, deflate_seconds: 1800)
    in_review = create_shipped_project(title: "In review")
    pending = approved("Fraud check pending")
    unchecked = approved("Fraud check not sent", integrity: :unchecked)
    [ in_review, pending, unchecked ].each { it.flag!(actor: create_reviewer, body: "Padded commits.") }

    get review_root_path(list: "flagged")
    save_page "review_flagged_sections"

    assert_equal [ deduction, could_not_review ].map(&:title), titles("admin-review")
    assert_equal [ unapproved, in_review, pending, unchecked ].map(&:title), titles("queue")
    assert_select ".stat-filter.is-current strong", text: "6"
    assert_select "[data-section=admin-review] .review-card", text: /Approved, awaiting admin/, count: 2
    assert_select "[data-section=queue] .review-card", text: /Approved, awaiting fraud check/, count: 2

    get review_root_path(list: "flagged", page: 2)
    assert_equal 2, titles("admin-review").size, "a page number past the end shows the first page"

    get review_root_path(list: "flagged", sort: "newest", group: "type")
    assert_equal [ could_not_review, deduction ].map(&:title), titles("admin-review").last(2)

    get review_root_path(list: "flagged", q: "Deduction")
    assert_equal [ "Deduction" ], titles("admin-review")
    assert_select "[data-section=queue]", count: 0
    assert_select "[data-list=flagged]", text: /Nothing flagged/, count: 0

    get review_root_path(list: "flagged", view: "list")
    assert_select "[data-section=admin-review] tbody tr", count: 2
    assert_select "[data-section=queue] tbody tr", count: 4
  end

  test "without a project waiting on an admin only the others are listed" do
    create_shipped_project(title: "In review").flag!(actor: create_reviewer, body: "Padded commits.")

    get review_root_path(list: "flagged")

    assert_select "[data-section=admin-review]", count: 0
    assert_equal [ "In review" ], titles("queue")
    assert_select "[data-list=flagged] h2", text: "Others", count: 0
  end

  test "the owner of a project with a proposed deduction is told an admin is checking it" do
    project = checked(approved("Deduction"), passed: true, deflate_seconds: 1800)

    sign_in_as project.user
    get project_path(project)
    save_page "owner_awaiting_admin_review"

    assert_includes response.body, "Approved, awaiting admin"
    assert_includes response.body, "Its reward will be released after admin review."
    assert_not_includes response.body, "The fraud check is by hand"
    assert_not_includes response.body, "Coins will be released after the fraud check."
  end

  test "the owner of a project still in its fraud check is told coins come after it" do
    project = approved("Pending")

    sign_in_as project.user
    get project_path(project)

    assert_includes response.body, "Approved, awaiting fraud check"
    assert_includes response.body, "Coins will be released after the fraud check."
  end

  # Ways this could go wrong: a check still on its way listed as unsent, a note from an earlier ship counted, a member's own
  # comment matched, the reason hidden because the project was already flagged, or an old flag shown as the current reason.
  test "an approved project whose fraud check could not be sent waits on an admin and says why" do
    unsent = approved("No Hackatime id", integrity: :unchecked)
    hold_unsent(unsent)
    flagged_first = approved("Flagged before the send failed", integrity: :unchecked)
    flagged_first.flag!(actor: create_reviewer(name: "Hornet"), body: "Padded commits.")
    hold_unsent(flagged_first)
    old_ship = approved("Unsent on its last ship", integrity: :unchecked)
    hold_unsent(old_ship)
    old_ship.update_columns(shipped_at: 1.minute.from_now)
    typed = approved("Typed by a reviewer", integrity: :unchecked)
    typed.flag!(actor: create_reviewer, body: "#{ProjectEvent::UNSENT_INTEGRITY_CHECK}: a guess.")
    in_review = create_shipped_project(title: "Unsent, not approved")
    hold_unsent(in_review)

    get review_root_path(list: "flagged")
    save_page "review_flagged_reasons"

    assert_equal [ unsent, flagged_first ].map(&:title).sort, titles("admin-review").sort
    assert_equal [ old_ship, typed, in_review ].map(&:title).sort, titles("queue").sort
    assert_select "[data-section=admin-review] .review-card", text: /Approved, awaiting admin/, count: 2
    assert_select "[data-section=admin-review] [data-flag-reason]", text: /the owner has no Hackatime id/, count: 2
    assert_select "[data-section=admin-review] [data-flag-reason]", text: /Flagged by Hornet:\s+Padded commits\./, count: 1
    assert_select "[data-section=queue] [data-flag-reason]", text: /Flagged earlier:\s+The integrity check could not/, count: 1

    get review_root_path(list: "flagged", view: "list")
    assert_select "[data-section=admin-review] tbody [data-flag-reason]", count: 3

    get review_project_path(flagged_first)
    save_page "review_flagged_reasons_project"
    assert_select ".review-decision [data-flag-reason]", count: 2

    sign_in_as unsent.user
    get project_path(unsent)
    assert_includes response.body, "Its reward will be released after admin review."
    assert_not_includes response.body, ProjectEvent::UNSENT_INTEGRITY_CHECK
  end

  test "only the current flag's reason is shown" do
    project = create_shipped_project(title: "Flagged twice")
    project.flag!(actor: create_reviewer, body: "First concern.")
    project.unflag!(actor: create_user(admin: true), body: "Fine.")
    project.flag!(actor: create_reviewer, body: "Second concern.")

    get review_root_path(list: "flagged")

    assert_select "[data-flag-reason]", text: /Second concern/, count: 1
    assert_select "[data-flag-reason]", text: /First concern/, count: 0
  end

  test "a check that was sent after a failure marks the unsent note as earlier" do
    sent = approved("Sent after a failure", integrity: :unchecked)
    hold_unsent(sent)
    sent.integrity_check_sent!("joe-1")

    get review_root_path(list: "flagged")

    assert_equal [ sent.title ], titles("queue")
    assert_select "[data-section=queue] [data-flag-reason]", text: /Flagged earlier:/, count: 1
  end

  private

  def hold_unsent(project)
    project.user.update_columns(hackatime_user_id: nil)
    with_fraud { Fraud::Submitter.call(project) }
    project.reload
  end

  def approved(title, integrity: :pending)
    project = create_shipped_project(title: title)
    project.update_columns(integrity_status: Project.integrity_statuses[:pending])
    record_ship_hours(project, seconds: 4 * 3600)
    reviewer = create_reviewer
    project.approve!(reviewer: reviewer, message: "Good.", justification: "Checked.",
                     hours: project.next_hour_review(reviewer: reviewer))
    project.update_columns(integrity_status: Project.integrity_statuses[integrity])
    project.reload
  end

  def checked(project, **outcome)
    project.store_integrity!(**outcome)
    project.apply_integrity!(passed: outcome[:passed])
    project.reload
  end

  def titles(section) = css_select("[data-section=#{section}] h3").map { it.text.strip }

  def save_page(name)
    File.write(Rails.root.join("tmp/screenshots/#{name}.html").tap { it.dirname.mkpath }, response.body)
  end
end
