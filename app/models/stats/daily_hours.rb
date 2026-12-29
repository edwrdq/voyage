# frozen_string_literal: true

module Stats
  # Hours tracked on linked projects, shipped for review and reviewed, on each New York day.
  # A reviewed ship counts its tracked hours, whether it was approved or rejected.
  class DailyHours
    def self.call(filter) = Stats.fetch(:daily_hours, filter) { new(filter).to_a }

    def initialize(filter)
      @filter = filter
    end

    def to_a
      (filter.starts_on..filter.ends_on).map do |day|
        { on: day, tracked: hours(tracked[day]), shipped: hours(shipped[day]), reviewed: hours(reviewed[day]) }
      end
    end

    private

    attr_reader :filter

    def user_ids = filter.users.select(:id)

    def tracked
      @tracked ||= CodingDay.where(user_id: user_ids, on: filter.starts_on..filter.ends_on).group(:on).sum(:seconds)
    end

    # Snapshots backfilled by a migration have its run time as created_at; window_end_at is always the ship time.
    def shipped = @shipped ||= ship_seconds_by(:window_end_at)

    def reviewed = @reviewed ||= ship_seconds_by(:decided_at)

    def ship_seconds_by(column)
      ShipSnapshot.joins(:project).where(column => filter.window, projects: { user_id: user_ids })
                  .group(Arel.sql(Stats.day_sql("ship_snapshots.#{column}"))).sum(:tracked_seconds)
    end

    def hours(seconds) = (seconds.to_i / 3600.0).round(1)
  end
end
