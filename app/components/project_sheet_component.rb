# frozen_string_literal: true

# Review state never appears here.
class ProjectSheetComponent < Ui::BaseComponent
  def initialize(project:, owner:)
    @project = project
    @owner = owner
  end

  private

  attr_reader :project, :owner

  def hours = project.counted_hours

  def approved_hours = project.approved_seconds.positive? ? project.approved_hours : nil

  def awaiting_fraud_check?
    owner && project.awaiting_release? && (project.integrity_unchecked? || project.integrity_pending?)
  end
end
