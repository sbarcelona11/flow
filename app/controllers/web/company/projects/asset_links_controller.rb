# frozen_string_literal: true

# The by-hand path to a temporary public link: a signed-in project writer, on a file the project can reach. The URL is
# in the create response and nowhere else; the list shows purpose, expiry and fetches.
class Web::Company::Projects::AssetLinksController < Web::Company::Projects::ApplicationController
  IMPERSONATED = "Creating a public link needs the person's own session, not an impersonated one."

  rate_limit to: 20, within: 1.minute, only: :create, by: -> { current_user.id },
             with: -> { render json: { error: "Too many links. Try again in a minute." }, status: :too_many_requests }

  def index
    links = asset.asset_links.where(project: current_project).live.includes(:created_by).order(created_at: :desc)
    render json: { links: links.map { |link| AssetLinkResource.new(link).to_h } }
  end

  def create
    return render json: { error: IMPERSONATED }, status: :forbidden if current_user_session&.impersonator_id.present?

    link, url = AssetLink.mint!(target: asset, project: current_project, created_by: current_user,
                                purpose: params[:purpose].to_s, ttl: ttl_param)
    render json: { link: AssetLinkResource.new(link).to_h, url: url }, status: :created
  rescue ActiveRecord::RecordInvalid => e
    render json: { error: e.record.errors.full_messages.to_sentence }, status: :unprocessable_content
  end

  def destroy
    asset.asset_links.where(project: current_project).live.find(params[:id]).revoke!(by: current_user)
    head :no_content
  end

  private

  def asset
    @asset ||= Asset.accessible_from_project(current_project).find(params[:asset_id])
  end

  def ttl_param
    params[:ttl_seconds].presence&.to_i
  end
end
