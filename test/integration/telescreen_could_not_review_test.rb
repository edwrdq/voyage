# frozen_string_literal: true

require "test_helper"

class TelescreenCouldNotReviewTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  setup do
    @project = create_shipped_project(user: create_veteran, repo_url: "https://example.com/repo")
    @project.update_columns(fraud_project_id: "ts-1", integrity_status: Project.integrity_statuses[:pending])
    @admin = create_user(admin: true)
    @item = ShopItem.create!(name: "Sticker", tier: :micro, kind: :fun, stock: 50)
  end

  def approve!
    record_ship_hours(@project, seconds: 10 * 3600)
    @project.approve!(reviewer: @admin, message: "Good.", justification: nil,
                      hours: @project.next_hour_review(reviewer: @admin))
    @project.reload
  end

  def post_outcome(status: "rejected", result: "could_not_review", at: "2026-12-10T10:00:00Z")
    post fraud_webhook_path,
         params: { event: "outcome.set", projectId: "ts-1",
                   outcome: { status: status, result: result, reason: "The repo is private.", reviewedAt: at } },
         as: :json
    assert_response :ok
    @project.reload
  end

  def order!
    ShopOrder.create!(user: @project.user, shop_item: @item, item_name: "Sticker", quantity: 1, status: :placed,
                      region: "usa", unit_coins: 0, total_coins: 0, unit_gems: 0, total_gems: 0)
  end

  def paid_coins = LedgerEntry.where(user: @project.user, source: @project).sum(:coins)

  test "a could_not_review rejection holds the payout and orders until an admin releases it" do
    approve!
    open_order = order!
    post_outcome
    post_outcome

    assert @project.integrity_could_not_review?
    assert @project.approved?
    assert_not @project.permanently_rejected?
    assert_equal 1, @project.events.where(kind: :flagged).count
    assert_equal 0, paid_coins
    assert_equal ShopOrder::UNREVIEWED_INTEGRITY, open_order.reload.hold_reason
    assert_empty ReviewPayout.where(project: @project).where.not(voided_at: nil)

    later_order = order!
    later_order.auto_review!
    assert later_order.reload.on_hold?

    sign_in_as @admin
    get admin_project_path(@project)
    assert_includes response.body, "Couldn&#39;t review"
    FileUtils.mkdir_p(Rails.root.join("tmp/screenshots"))
    File.write(Rails.root.join("tmp/screenshots/telescreen_could_not_review.html"), response.body)

    post release_admin_project_path(@project), params: { reason: "Checked the repo by hand." }
    @project.reload
    assert @project.reward_released?
    assert_not @project.flagged?
    assert_operator paid_coins, :>, 0
    assert open_order.reload.placed?
    assert_nil open_order.hold_reason
    assert later_order.reload.placed?

    released_order = order!
    released_order.auto_review!
    assert_not released_order.reload.on_hold?

    post_outcome
    assert @project.reward_released?
  end

  test "a reward already paid is taken back" do
    approve!
    post_outcome(status: "approved", result: "pass")
    assert @project.reward_released?

    post_outcome(at: "2026-12-10T11:00:00Z")

    assert_not @project.reward_released?
    assert_equal 0, paid_coins
    assert @project.flagged?
  end

  test "a later pass lowers the flag and pays" do
    approve!
    post_outcome
    post_outcome(status: "approved", at: "2026-12-10T11:00:00Z")

    assert @project.integrity_passed?
    assert_not @project.flagged?
    assert @project.reward_released?
  end

  test "a later pass releases only the orders held for could_not_review and keeps an approval" do
    approve!
    approved_order = order!
    approved_order.approve!(actor: @admin)
    staff_hold = order!
    staff_hold.hold!(actor: @admin)
    post_outcome
    assert approved_order.reload.on_hold?

    post_outcome(status: "approved", result: "pass_with_deduction", at: "2026-12-10T11:00:00Z")

    assert approved_order.reload.approved?
    assert staff_hold.reload.on_hold?
    FileUtils.mkdir_p(Rails.root.join("tmp/screenshots"))
    File.write(Rails.root.join("tmp/screenshots/telescreen_released_orders.json"),
               JSON.pretty_generate([ approved_order, staff_hold ].map { it.slice(:id, :status, :hold_reason) }))
  end

  test "orders stay held while another project of the buyer's still needs a decision" do
    approve!
    order = order!
    other = create_shipped_project(user: @project.user, repo_url: "https://example.com/other")
    other.store_integrity!(passed: false, could_not_review: true)
    post_outcome
    post_outcome(status: "approved", result: "pass", at: "2026-12-10T11:00:00Z")
    assert order.reload.on_hold?

    other.record_integrity!(passed: true)
    assert order.reload.placed?
  end

  test "a restricted buyer's orders wait for the restriction to be lifted" do
    approve!
    order = order!
    post_outcome
    @project.user.update_columns(suspended_at: Time.current)
    post_outcome(status: "approved", result: "pass", at: "2026-12-10T11:00:00Z")
    assert_equal User::SUSPENDED_HOLD_REASON, order.reload.hold_reason

    user = User.find(@project.user_id)
    user.update_columns(suspended_at: nil)
    user.release_restriction_holds!
    assert order.reload.placed?
  end

  test "a reverted outcome lowers the flag and leaves the check pending until an admin releases it" do
    approve!
    order = order!
    post_outcome
    post fraud_webhook_path, params: { event: "outcome.cleared", projectId: "ts-1", clearedAt: "2026-12-10T11:00:00Z" },
                             as: :json

    assert @project.reload.integrity_pending?
    assert_not @project.flagged?
    assert order.reload.on_hold?

    sign_in_as @admin
    post release_admin_project_path(@project), params: { reason: "Checked the repo by hand." }
    assert @project.reload.reward_released?
    assert order.reload.placed?
  end

  test "a fraud result after could_not_review still rejects permanently, and the reverse undoes it" do
    approve!
    order = order!
    post_outcome
    post_outcome(result: "fraud", at: "2026-12-10T11:00:00Z")
    assert_equal ShopOrder::FAILED_INTEGRITY, order.reload.hold_reason
    assert @project.integrity_failed?
    assert @project.permanently_rejected?

    post_outcome(at: "2026-12-10T12:00:00Z")
    assert @project.integrity_could_not_review?
    assert_not @project.permanently_rejected?
  end

  test "a reship after an admin rejects it goes back to the normal queue" do
    post_outcome
    @project.reject!(reviewer: @admin, reason: "Make the repo public.")
    @project.reload.ship!(actor: @project.user)

    assert @project.reload.submitted?
    assert_not @project.flagged?
  end

  test "a ship still in review is flagged for an admin" do
    post_outcome

    assert @project.submitted?
    assert @project.flagged?
    assert_not @project.decidable_by?(create_reviewer)
  end
end
