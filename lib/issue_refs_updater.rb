require_relative 'branch_issues'
require_relative 'issue_id_extractor'
require_relative 'issue_refs'

# Keeps the "Ramas" field of Redmine issues (their branches and merge
# requests) from the GitLab events the plugin receives [#214463], as its
# notes did: from the event alone, no GitLab API. Each change is saved as an
# edit of the issue, by the event's user; an issue whose field doesn't change
# isn't touched.
#
# The issues of an event: the one its branch is named after
# (feature/1234_...), those of the commits a push brings (BranchIssues: a
# branch shared by several issues), and those whose field already has the
# branch, so that they get its merge requests and its deletion.
module IssueRefsUpdater

  FIELD_NAME = 'Ramas'.freeze
  NO_COMMIT = '0' * 40

  # The custom field: the id of the plugin's settings, or else the field with
  # that name
  def self.field
    id = (Setting.plugin_redmine_gitlab_hook || {})['branches_field_id'].to_s
    id.empty? ? IssueCustomField.find_by(name: FIELD_NAME) : IssueCustomField.find_by(id: id.to_i)
  end

  # Applies a push or merge request event to the issues of its branch. A
  # failure is only logged: GitLab disables the webhooks that keep failing
  # @param payload [Hash] the webhook's JSON, with string keys
  # @param git [Array<String>, nil] the command that runs git on the plugin's
  #   copy of the repository, fetched (BranchIssues.command); without it, no
  #   issue from the commits
  def self.update_for_event(payload, logger = Rails.logger, git: nil)
    project = payload.dig('project', 'path_with_namespace').to_s
    web_url = payload.dig('project', 'web_url').to_s
    case payload['object_kind']
    when 'push'
      branch = payload['ref'].to_s.sub(%r{\Arefs/heads/}, '')
      ids = IssueIdExtractor.from_branch_ref(branch)
      deleted = payload['after'] == NO_COMMIT
      if git && !deleted
        ids += BranchIssues.of_push(git, branch: branch, before: payload['before'].to_s, after: payload['after'].to_s,
                                         default_branch: payload.dig('project', 'default_branch'), logger: logger)
      end
      apply = ->(refs) { IssueRefs.apply_push(refs, project: project, web_url: web_url, branch: branch, deleted: deleted) }
      username = payload['user_username']
    when 'merge_request'
      attributes = payload['object_attributes'] || {}
      branch = attributes['source_branch'].to_s
      ids = [IssueIdExtractor.from_mr_source_branch(branch)].compact
      apply = ->(refs) { IssueRefs.apply_merge_request(refs, project: project, web_url: web_url, attributes: attributes) }
      username = payload.dig('user', 'username')
    else
      return
    end
    return if project.empty? || branch.empty?
    ids += listing(project, branch) unless BranchIssues.main_branch?(branch, payload.dig('project', 'default_branch'))
    return if ids.empty?
    user = User.find_by_login(username.to_s) || User.anonymous
    ids.uniq.each do |id|
      changed = update(id, user, &apply)
      logger.info("GitLabHook: issue ##{id}: field #{changed} updated") if changed
    end
  rescue StandardError => e
    logger.error("GitLabHook: issue refs: #{e.class}: #{e.message}")
  end

  # The issues whose field has a branch: its rows, linked or deleted
  # ("feature/x":url or @feature/x@)
  def self.listing(project, branch)
    field = self.field
    return [] unless field
    escape = ->(s) { s.gsub(/[\\%_]/) { |c| "\\#{c}" } }
    row = "%| #{escape.call(project)} | "
    CustomValue.where(custom_field_id: field.id, customized_type: 'Issue')
               .where('value LIKE ? OR value LIKE ?', "#{row}\"#{escape.call(branch)}\":%", "#{row}@#{escape.call(branch)}@ |%")
               .pluck(:customized_id, :value)
               .select { |_id, value| IssueRefs.parse(value).branches.any? { |b| b.project == project && b.name == branch } }
               .map(&:first)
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
