require_relative 'issue_id_extractor'
require_relative 'issue_refs'

# Keeps the "Ramas" and "MRs" fields of Redmine issues from the GitLab
# events the plugin receives [#214463], as its notes did: from the event
# alone, no GitLab API. Each change is saved as an edit of the issue, by the
# event's user; an issue whose fields don't change isn't touched.
module IssueRefsUpdater

  FIELD_NAMES = { branches: 'Ramas', merge_requests: 'MRs' }.freeze
  NO_COMMIT = '0' * 40

  # The custom fields: the ids of the plugin's settings, or else the fields
  # with those names
  def self.fields
    settings = Setting.plugin_redmine_gitlab_hook || {}
    FIELD_NAMES.each_with_object({}) do |(key, name), result|
      id = settings["#{key}_field_id"].to_s
      field = id.empty? ? IssueCustomField.find_by(name: name) : IssueCustomField.find_by(id: id.to_i)
      result[key] = field if field
    end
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
      logger.info("GitLabHook: issue ##{id}: fields #{changed.join(', ')} updated") if changed
    end
  rescue StandardError => e
    logger.error("GitLabHook: issue refs: #{e.class}: #{e.message}")
  end

  # Reads an issue's fields, applies a change and saves them if they changed,
  # with the issue locked: two events at once don't lose each other's change
  # @return [Array<String>, nil] the names of the fields changed
  def self.update(issue_id, user, &change)
    fields = self.fields
    return nil if fields.empty?
    Issue.transaction do
      issue = Issue.lock.find_by(id: issue_id)
      issue && save_changes(issue, fields, user, &change)
    end
  end

  def self.save_changes(issue, fields, user)
    available = issue.available_custom_fields
    fields = fields.select { |_, field| available.include?(field) }
    return nil if fields.empty?
    current = fields.transform_values { |field| issue.custom_field_value(field).to_s }
    refs = yield IssueRefs.parse(current[:branches], current[:merge_requests])
    values = { branches: IssueRefs.branches_text(refs), merge_requests: IssueRefs.merge_requests_text(refs) }
    changes = fields.each_with_object({}) do |(key, field), result|
      result[field] = values[key].to_s unless same?(values[key], current[key])
    end
    return nil if changes.empty?
    issue.init_journal(user)
    issue.custom_field_values = changes.transform_keys { |field| field.id.to_s }
    unless issue.save
      Rails.logger.warn("GitLabHook: issue ##{issue.id}: the fields could not be saved: #{issue.errors.full_messages.join('; ')}")
      return nil
    end
    changes.keys.map(&:name)
  end

  def self.same?(a, b)
    a.to_s.gsub("\r\n", "\n").strip == b.to_s.gsub("\r\n", "\n").strip
  end

end
