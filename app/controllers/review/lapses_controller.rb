# frozen_string_literal: true

module Review
  class LapsesController < BaseController
    def show
      @project = Project.not_draft.includes(:user, :hackatime_links).find(params[:project_id])
      @result = Lapse::ProjectTimelapses.call(@project)
      LapseClassification.refresh_durations!(@project, @result.timelapses)
      ids = @result.timelapses.map(&:id)
      @attached = DevlogTimelapse.where(lapse_id: ids).includes(:devlog).index_by(&:lapse_id)
      @classifications = LapseClassification.includes(:project, :classified_by).where(project: @project, lapse_id: ids).index_by(&:lapse_id)
      @window = @project.current_ship_snapshot&.window
      @earlier, @current = @result.timelapses.partition { |timelapse| before_counting_start?(timelapse) }
      render layout: false
    end

    private

    # The start date can move after a ship, and a timelapse in the ship's window still has to be tagged.
    def before_counting_start?(timelapse)
      start = @project.user.counting_start_on&.in_time_zone
      start.present? && timelapse.created_at < start && !@window&.cover?(timelapse.created_at)
    end
  end
end
