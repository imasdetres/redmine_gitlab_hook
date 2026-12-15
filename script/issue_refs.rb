#!/usr/bin/env ruby
# The text of the "Ramas" and "MRs" fields of a Redmine issue, from GitLab
# [#214463]: what GitlabHookController writes on each event, for an issue
# that had branches before the plugin kept them, or to check them by hand.
#
#   GITLAB_TOKEN=<read_api token> ruby script/issue_refs.rb 95185 [--project id3/4access ...] [--json]
#
# Without --project it looks for the issue's branches in every project (one
# request each). GITLAB_URL defaults to https://git.imasdetres.com.
require 'json'
require_relative '../lib/issue_refs'

issue = nil
projects = []
json = false
args = ARGV.dup
until args.empty?
  arg = args.shift
  case arg
  when '--project' then projects << args.shift
  when '--json' then json = true
  when /\A\d+\z/ then issue = arg.to_i
  else abort "Usage: #{$0} <issue> [--project <namespace/project> ...] [--json]"
  end
end
abort "Usage: #{$0} <issue> [--project <namespace/project> ...] [--json]" unless issue
token = ENV['GITLAB_TOKEN'] || ENV['GITLAB_APIKEY']
abort 'GITLAB_TOKEN is not set' if token.to_s.empty?
client = IssueRefs::Client.new(ENV['GITLAB_URL'] || 'https://git.imasdetres.com', token, timeout: 30)

if projects.empty?
  all = client.get('/projects', simple: true, archived: false, max_pages: 100)
  projects = all.map { |p| p['path_with_namespace'] }.select do |p|
    client.get("/projects/#{CGI.escape(p)}/repository/branches", search: issue.to_s)
          .any? { |b| IssueIdExtractor.branch_related_to_issue?(b['name'], issue) }
  end
end

refs = IssueRefs.collect(client, issue, projects)
branches = IssueRefs.branches_text(refs)
merge_requests = IssueRefs.merge_requests_text(refs)
if json
  puts JSON.pretty_generate('Ramas' => branches, 'MRs' => merge_requests)
else
  puts "Ramas:\n#{branches}\n\nMRs:\n#{merge_requests}"
end
