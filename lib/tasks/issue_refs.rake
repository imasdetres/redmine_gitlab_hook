# The "Ramas" and "MRs" fields of issues that had branches before the plugin
# kept them, or to check them [#214463]:
#
#   bundle exec rake redmine:gitlab_hook:issue_refs ISSUES=95185,214463 [PROJECTS=id3/4access] [DRY_RUN=1] RAILS_ENV=production
#
# Without PROJECTS, it looks for the issues' branches in every GitLab project
# (one request each). DRY_RUN=1 prints the new values without saving them.
# GitLab's URL is the plugin's setting, or else GITLAB_URL.
namespace :redmine do
  namespace :gitlab_hook do
    desc 'Updates the "Ramas" and "MRs" fields of ISSUES from GitLab'
    task issue_refs: :environment do
      require File.expand_path('../../issue_refs_updater', __FILE__)
      ids = ENV['ISSUES'].to_s.split(',').map(&:to_i).select(&:positive?)
      abort 'ISSUES=<id>[,<id>...]' if ids.empty?
      client = IssueRefsUpdater.client(ENV['GITLAB_URL'])
      abort 'The plugin has no GitLab token in its settings, or no GitLab URL (settings or GITLAB_URL)' unless client
      projects = ENV['PROJECTS'].to_s.split(',')
      ids.each do |id|
        issue = Issue.find_by(id: id)
        next puts("##{id}: no such issue") unless issue
        list = projects
        if list.empty?
          all = client.get('/projects', simple: true, archived: false, max_pages: 100)
          list = all.map { |p| p['path_with_namespace'] }.select do |p|
            client.get("/projects/#{CGI.escape(p)}/repository/branches", search: id.to_s)
                  .any? { |b| IssueIdExtractor.branch_related_to_issue?(b['name'], id) }
          end
        end
        changes = IssueRefsUpdater.update(issue, client, list, User.anonymous, dry_run: ENV['DRY_RUN'].present?)
        if changes.nil?
          puts "##{id}: nothing to change"
        else
          puts "##{id}: #{ENV['DRY_RUN'].present? ? 'would change' : 'changed'} #{changes.keys.join(', ')}"
          changes.each { |field, text| puts "--- #{field}\n#{text}" } if ENV['DRY_RUN'].present?
        end
      end
    end
  end
end
