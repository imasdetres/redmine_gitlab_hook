require_relative 'issue_id_extractor'
require_relative 'issue_refs'

# Keeps the "Ramas" field of Redmine issues (their branches and merge
# requests) from the GitLab events the plugin receives [#214463], as its
# notes did: from the event alone, no GitLab API. Each change is saved as an
# edit of the issue, by the event's user; an issue whose field doesn't change
# isn't touched.
module IssueRefsUpdater

  FIELD_NAME = 'Ramas'.freeze
  NO_COMMIT = '0' * 40

  # The custom field: the id of the plugin's settings, or else the field with
  # that name
  def self.field
    id = (Setting.plugin_redmine_gitlab_hook || {})['branches_field_id'].to_s
    id.empty? ? IssueCustomField.find_by(name: FIELD_NAME) : IssueCustomField.find_by(id: id.to_i)
  end

  # Applies a push or merge request event to the issues of its branch
  # (feature/1234_...). A failure is only logged: GitLab disables the webhooks
  # that keep failing
  # @param payload [Hash] the webhook's JSON, with string keys
  def self.update_for_event(payload, logger = Rails.logger)
    project = payload.dig('project', 'path_with_namespace').to_s
    web_url = payload.dig('project', 'web_url').to_s
    case payload['object_kind']
    when 'push'
      branch = payload['ref'].to_s.sub(%r{\Arefs/heads/}, '')
      ids = IssueIdExtractor.from_branch_ref(branch)
      deleted = payload['after'] == NO_COMMIT
      apply = ->(refs) { IssueRefs.apply_push(refs, project: project, web_url: web_url, branch: branch, deleted: deleted) }
      username = payload['user_username']
    when 'merge_request'
      attributes = payload['object_attributes'] || {}
      ids = [IssueIdExtractor.from_mr_source_branch(attributes['source_branch'].to_s)].compact
      apply = ->(refs) { IssueRefs.apply_merge_request(refs, project: project, web_url: web_url, attributes: attributes) }
      username = payload.dig('user', 'username')
    else
      return
    end
    return if ids.empty? || project.empty?
    user = User.find_by_login(username.to_s) || User.anonymous
    ids.uniq.each do |id|
      changed = update(id, user, &apply)
      logger.info("GitLabHook: issue ##{id}: field #{changed} updated") if changed
    end
  rescue StandardError => e
    logger.error("GitLabHook: issue refs: #{e.class}: #{e.message}")
  end

  # Reads an issue's field, applies a change and saves it if it changed, with
  # the issue locked: two events at once don't lose each other's change
  # @return [String, nil] the field's name, when it changed
  def self.update(issue_id, user, &change)
    field = self.field
    return nil unless field
    Issue.transaction do
      issue = Issue.lock.find_by(id: issue_id)
      issue && save_change(issue, field, user, &change)
    end
  end

  def self.save_change(issue, field, user)
    return nil unless issue.available_custom_fields.include?(field)
    current = issue.custom_field_value(field).to_s
    value = IssueRefs.text(yield IssueRefs.parse(current))
    return nil if same?(value, current)
    issue.init_journal(user)
    issue.custom_field_values = { field.id.to_s => value.to_s }
    unless issue.save
      Rails.logger.warn("GitLabHook: issue ##{issue.id}: the field could not be saved: #{issue.errors.full_messages.join('; ')}")
      return nil
    end
    field.name
  end

  def self.same?(a, b)
    a.to_s.gsub("\r\n", "\n").strip == b.to_s.gsub("\r\n", "\n").strip
  end

end
