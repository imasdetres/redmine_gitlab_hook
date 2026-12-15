#!/usr/bin/env ruby
# The "Ramas" and "MRs" fields of a Redmine issue from GitLab's API
# [#214463]: for issues that had branches and merge requests before the
# plugin kept them from its events, or to check them by hand. It prints them;
# the plugin doesn't use it (nor any token).
#
#   GITLAB_TOKEN=<read_api token> ruby script/issue_refs.rb 95185 [--project id3/4access ...] [--json]
#
# Without --project it looks for the issue's branches in every project (one
# request each). GITLAB_URL defaults to https://git.imasdetres.com.
require 'cgi'
require 'json'
require 'net/http'
require 'uri'
require_relative '../lib/issue_id_extractor'
require_relative '../lib/issue_refs'

# GET an API path, every page of a list
def gitlab_get(base, token, path, params = {})
  result, page = [], 1
  loop do
    uri = URI("#{base}/api/v4#{path}")
    uri.query = URI.encode_www_form(params.merge(per_page: 100, page: page))
    request = Net::HTTP::Get.new(uri)
    request['PRIVATE-TOKEN'] = token
    response = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == 'https', read_timeout: 60) { |h| h.request(request) }
    abort "GitLab #{path}: HTTP #{response.code}" unless response.is_a?(Net::HTTPSuccess)
    body = JSON.parse(response.body)
    return body unless body.is_a?(Array)
    result += body
    break if response['X-Next-Page'].to_s.empty?
    page = response['X-Next-Page'].to_i
  end
  result
end

issue = nil
projects = []
json = false
args = ARGV.dup
usage = "Usage: #{$0} <issue> [--project <namespace/project> ...] [--json]"
until args.empty?
  arg = args.shift
  case arg
  when '--project' then projects << args.shift
  when '--json' then json = true
  when /\A\d+\z/ then issue = arg.to_i
  else abort usage
  end
end
abort usage unless issue
token = ENV['GITLAB_TOKEN'] || ENV['GITLAB_APIKEY']
abort 'GITLAB_TOKEN is not set' if token.to_s.empty?
base = (ENV['GITLAB_URL'] || 'https://git.imasdetres.com').sub(%r{/+\z}, '')
related = ->(branch) { IssueIdExtractor.branch_related_to_issue?(branch.to_s, issue) }

# The merge requests that name the issue, in any project: their projects too
gitlab_get(base, token, '/merge_requests', scope: 'all', state: 'all', search: issue.to_s, in: 'title,description').each do |mr|
  projects << mr.dig('references', 'full').to_s.sub(/!\d+\z/, '') if related.call(mr['source_branch'])
end
if projects.empty?
  all = gitlab_get(base, token, '/projects', simple: true, archived: false)
  projects = all.map { |p| p['path_with_namespace'] }.select do |p|
    gitlab_get(base, token, "/projects/#{CGI.escape(p)}/repository/branches", search: issue.to_s).any? { |b| related.call(b['name']) }
  end
end

refs = IssueRefs.empty
projects.uniq.each do |project|
  path = "/projects/#{CGI.escape(project)}"
  web_url = "#{base}/#{project}"
  branches = gitlab_get(base, token, "#{path}/repository/branches", search: issue.to_s).select { |b| related.call(b['name']) }
  mrs = gitlab_get(base, token, "#{path}/merge_requests", state: 'all', search: issue.to_s, in: 'title,description')
  branches.each { |b| mrs += gitlab_get(base, token, "#{path}/merge_requests", state: 'all', source_branch: b['name']) }
  mrs.select { |mr| related.call(mr['source_branch']) }.uniq { |mr| mr['iid'] }.each do |mr|
    IssueRefs.apply_merge_request(refs, project: project, web_url: web_url, attributes: mr.merge('url' => mr['web_url']))
  end
  # The branches that exist; the others only through their merge requests
  refs.branches.select { |b| b.project == project }.each { |b| b.exists = false }
  branches.each { |b| IssueRefs.apply_push(refs, project: project, web_url: web_url, branch: b['name'], deleted: false) }
end

branches_text = IssueRefs.branches_text(refs)
merge_requests_text = IssueRefs.merge_requests_text(refs)
if json
  puts JSON.pretty_generate('Ramas' => branches_text, 'MRs' => merge_requests_text)
else
  puts "Ramas:\n#{branches_text}\n\nMRs:\n#{merge_requests_text}"
end
