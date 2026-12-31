# frozen_string_literal: true

class ReviewCommentsController < ApplicationController
  throttle to: 10, within: 1.minute, only: :create, name: "minute", by: -> { current_user.id }, with: -> { throttled_form }
  throttle to: 60, within: 1.hour, only: :create, name: "hour", by: -> { current_user.id }, with: -> { throttled_form }

  before_action :set_decision
  before_action :require_other_reviewer!, only: %i[dismiss restore]

  def create
    comment = @decision.review_comments.new(author: current_user, body: params[:body].to_s)
    return reject_form(comment.errors.full_messages.to_sentence, decision_page) unless comment.save

    Notices.review_comment(comment)
    replace_thread(helpers.dom_id(comment))
  end

  def destroy
    comment = @decision.review_comments.find(params[:id])
    raise ActionController::RoutingError, "Not Found" unless comment.removable_by?(current_user)

    comment.destroy!
    replace_thread
  end

  def dismiss
    comment = @decision.review_comments.find_by(id: params[:id])
    comment&.update!(dismissed_at: Time.current)
    if turbo_frame_request?
      flash[:closed_comment_id] = comment&.id
      return redirect_to_queue
    end

    replace_thread(closed: comment)
  end

  def restore
    @decision.review_comments.find_by(id: params[:id])&.update!(dismissed_at: nil)
    return redirect_to_queue if turbo_frame_request?

    replace_thread
  end

  private

  def redirect_to_queue = redirect_to(review_root_path(comments_page: params[:comments_page].presence), status: :see_other)

  def require_other_reviewer!
    raise ActionController::RoutingError, "Not Found" if !can_review? || owner?
  end

  # 404 rather than 403: whether a project was reviewed isn't public.
  def set_decision
    @decision = ProjectEvent.find(params[:review_decision_id])
    raise ActionController::RoutingError, "Not Found" unless @decision.discussable_by?(current_user)
  end

  def owner? = @decision.project.user_id == current_user.id

  def decision_page(anchor = @decision.anchor)
    owner? ? project_path(@decision.project, anchor: anchor) : review_project_path(@decision.project, anchor: anchor)
  end

  def replace_thread(anchor = @decision.anchor, closed: nil)
    respond_to do |format|
      format.turbo_stream do
        thread = ReviewThreadComponent.new(decision: @decision, viewer: current_user, updated: true)
        streams = [ turbo_stream.replace(helpers.dom_id(@decision, :thread), thread) ]
        if closed
          streams << turbo_stream.append_all("body", partial: "review_comments/closed_toast",
                                                     locals: { comment: closed, frame: nil })
        end
        render turbo_stream: streams
      end
      format.html { redirect_to decision_page(anchor) }
    end
  end
end
