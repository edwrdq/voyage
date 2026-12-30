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

  private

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
