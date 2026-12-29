# frozen_string_literal: true

require "application_system_test_case"

class AdminStatsChartTest < ApplicationSystemTestCase
  test "hovering the chart shows that day's figures, and the range can be set to exact dates" do
    today = Time.current.in_time_zone(Stats::TIME_ZONE).to_date
    yesterday = today - 1
    2.times do
      member = create_user(created_at: yesterday.in_time_zone(Stats::TIME_ZONE).noon)
      VisitDay.create!(user: member, on: yesterday)
      CodingDay.record!(member, on: yesterday, seconds: 75.minutes)
    end
    create_user(created_at: (today - 5).in_time_zone(Stats::TIME_ZONE).noon)
    sign_in_as(create_user(admin: true))

    visit admin_stats_path
    select "Custom", from: "Range"
    fill_in "From", with: today - 2
    fill_in "To", with: today
    screenshot "admin_stats_custom_range"
    click_on "Show"

    assert_selector "a.tab[href*='from=#{(today - 2).iso8601}']", text: "Online"
    members_chart = find(".line-chart:not(#hours-chart)")
    members_chart.find(".line-chart__svg").hover
    within members_chart.find(".line-chart__tip") do
      assert_text yesterday.strftime("%-d %b")
      assert_equal [ "Active 2", "Coded 15m+ 2", "Signups 2" ], all(".line-chart__tip-row").map { |row| row.text.squish }
    end
    screenshot "admin_stats_chart_hover"

    members_chart.send_keys(:right)
    assert_selector ".line-chart__tip", text: today.strftime("%-d %b")

    find("#hours-chart .line-chart__svg").hover
    within "#hours-chart .line-chart__tip" do
      assert_equal [ "Tracked 2.5", "Shipped 0", "Reviewed 0" ], all(".line-chart__tip-row").map { |row| row.text.squish }
    end
    screenshot "admin_stats_hours_hover"

    select "Yesterday", from: "Range"
    assert_no_field "From"
    click_on "Show"
    assert_selector ".line-chart:not(#hours-chart) circle.line-chart__point", count: 3
    screenshot "admin_stats_yesterday"
  end
end
