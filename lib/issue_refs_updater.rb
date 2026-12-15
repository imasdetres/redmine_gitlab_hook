require_relative 'issue_refs'

# Keeps the "Ramas" and "MRs" fields of Redmine issues from GitLab
# [#214463]: GitlabHookController on each push and merge request event, and
# the rake task redmine:gitlab_hook:issue_refs for issues that had branches
# before. Each change is saved as an edit of the issue, with its history; an
# issue whose fields don't change isn't touched.
module IssueRefsUpdater

  FIELD_NAMES = { branches: 'Ramas', merge_requests: 'MRs' }.freeze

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

  # A GitLab client with the plugin's token, or nil without one
  # @param base_url [String] GitLab's URL, when the settings don't say it
  def self.client(base_url)
    settings = Setting.plugin_redmine_gitlab_hook || {}
    token = settings['gitlab_api_token'].to_s
    return nil if token.empty?
    url = settings['gitlab_url'].to_s.empty? ? base_url : settings['gitlab_url']
    return nil if url.to_s.empty?
    IssueRefs::Client.new(url, token)
  end

  # Updates the fields of an issue
  # @param projects [Array<String>] GitLab projects to look at, besides those
  #   its fields already name
  # @return [Hash, nil] the new values (field id => text) when they changed
  def self.update(issue, client, projects, user, dry_run: false)
    return nil unless issue && client
    available = issue.available_custom_fields
    fields = self.fields.select { |_, field| available.include?(field) }
    return nil if fields.empty?
    current = fields.transform_values { |field| issue.custom_field_value(field).to_s }
    known = current.values.flat_map { |text| IssueRefs.projects_in(text, client.base_url) }
    refs = IssueRefs.collect(client, issue.id, (projects + known).compact.uniq)
    values = { branches: IssueRefs.branches_text(refs), merge_requests: IssueRefs.merge_requests_text(refs) }
    changes = {}
    fields.each do |key, field|
      changes[field.id.to_s] = values[key].to_s unless same?(values[key], current[key])
    end
    return nil if changes.empty?
    return changes if dry_run
    issue.init_journal(user || User.anonymous)
    issue.custom_field_values = changes
    Rails.logger.warn("GitLabHook: issue ##{issue.id}: the fields #{changes.keys.join(', ')} could not be saved: " \
                      "#{issue.errors.full_messages.join('; ')}") unless issue.save
    changes
  end

  # Updates the fields of the issues of a push or merge request event's
  # branch (feature/1234_...)
  # @param payload [Hash] the webhook's JSON, with string keys
  def self.update_for_event(payload, logger = Rails.logger)
    ids = case payload['object_kind']
          when 'push' then IssueIdExtractor.from_branch_ref(payload['ref'].to_s)
          when 'merge_request' then [IssueIdExtractor.from_mr_source_branch(payload.dig('object_attributes', 'source_branch').to_s)].compact
          else []
          end
    return if ids.empty?
    project = payload.dig('project', 'path_with_namespace')
    client = client(payload.dig('project', 'web_url').to_s[%r{\Ahttps?://[^/]+}])
    return unless client
    username = payload['object_kind'] == 'push' ? payload['user_username'] : payload.dig('user', 'username')
    user = User.find_by_login(username.to_s) || User.anonymous
    ids.uniq.each do |id|
      changes = update(Issue.find_by(id: id), client, [project], user)
      logger.info("GitLabHook: issue ##{id}: fields #{changes.keys.join(', ')} updated") if changes
    end
  rescue StandardError => e
    logger.error("GitLabHook: issue refs of #{ids.inspect}: #{e.class}: #{e.message}")
  end

  def self.same?(a, b)
    a.to_s.gsub("\r\n", "\n").strip == b.to_s.gsub("\r\n", "\n").strip
  end

end
