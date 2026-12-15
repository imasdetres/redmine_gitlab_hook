require 'cgi'
require 'json'
require 'net/http'
require 'uri'
require_relative 'issue_id_extractor'

# The GitLab branches and merge requests of a Redmine issue, and the text of
# the issue's "Ramas" and "MRs" fields [#214463].
#
# The branches of an issue are the ones whose name carries its number
# (feature/1234_..., IssueIdExtractor.branch_related_to_issue?), in any
# project; its merge requests, those whose source branch is one of them,
# merged and deleted ones included.
#
# Plain Ruby (no Rails): GitlabHookController uses it on every push and merge
# request event, and script/issue_refs.rb from the command line.
module IssueRefs

  # GitLab's REST API (v4), read only
  class Client
    attr_reader :base_url

    # @param base_url [String] GitLab's URL, e.g. "https://git.imasdetres.com"
    # @param token [String] a token with read_api
    def initialize(base_url, token, timeout: 5)
      @base_url = base_url.sub(%r{/+\z}, '')
      @token = token
      @timeout = timeout
    end

    # GET an API path; a list is followed through all its pages (at most
    # params[:max_pages] of 100, 10 by default)
    def get(path, params = {})
      params = params.dup
      max_pages = params.delete(:max_pages) || 10
      result = nil
      page = 1
      loop do
        uri = URI("#{@base_url}/api/v4#{path}")
        query = params.merge(per_page: 100, page: page)
        uri.query = URI.encode_www_form(query)
        request = Net::HTTP::Get.new(uri)
        request['PRIVATE-TOKEN'] = @token
        response = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == 'https',
                                   open_timeout: @timeout, read_timeout: @timeout) { |http| http.request(request) }
        raise "GitLab #{path}: HTTP #{response.code}" unless response.is_a?(Net::HTTPSuccess)
        body = JSON.parse(response.body)
        return body unless body.is_a?(Array)
        result = (result || []) + body
        next_page = response['X-Next-Page'].to_s
        break if next_page.empty? || page >= max_pages
        page = next_page.to_i
      end
      result
    end
  end

  Branch = Struct.new(:project, :name, :url, :exists, :merged, keyword_init: true)
  MergeRequest = Struct.new(:project, :iid, :title, :state, :draft, :source_branch, :target_branch, :url,
                            :merged_at, keyword_init: true)

  # The GitLab projects the fields name (the ones whose branches and merge
  # requests to look at again), e.g. ["id3/4access"]
  def self.projects_in(text, base_url)
    return [] if text.to_s.empty?
    text.scan(%r{#{Regexp.escape(base_url.sub(%r{/+\z}, ''))}/([^"\s)]+?)/-/(?:tree|merge_requests)/}).flatten.uniq
  end

  # The branches and merge requests of an issue: those of the projects given,
  # plus the projects of the merge requests that name the issue anywhere.
  # @return [Hash] {branches: [Branch], merge_requests: [MergeRequest]}
  def self.collect(client, issue_id, projects)
    issue_id = issue_id.to_i
    related = ->(branch) { IssueIdExtractor.branch_related_to_issue?(branch.to_s, issue_id) }
    projects = projects.dup
    # The merge requests that name the issue, in any project
    client.get('/merge_requests', scope: 'all', state: 'all', search: issue_id.to_s, in: 'title,description').each do |mr|
      projects << project_of(mr) if related.call(mr['source_branch'])
    end
    branches, merge_requests = [], []
    projects.compact.uniq.each do |project|
      path = "/projects/#{CGI.escape(project)}"
      found = client.get("#{path}/repository/branches", search: issue_id.to_s).select { |b| related.call(b['name']) }
      mrs = client.get("#{path}/merge_requests", state: 'all', search: issue_id.to_s, in: 'title,description')
      found.each do |b|
        mrs += client.get("#{path}/merge_requests", state: 'all', source_branch: b['name'])
      end
      mrs = mrs.select { |mr| related.call(mr['source_branch']) }.uniq { |mr| mr['iid'] }
      mrs.each do |mr|
        merge_requests << MergeRequest.new(project: project, iid: mr['iid'], title: mr['title'].to_s, state: mr['state'],
                                           draft: mr['draft'] || mr['work_in_progress'] || false,
                                           source_branch: mr['source_branch'], target_branch: mr['target_branch'],
                                           url: mr['web_url'], merged_at: mr['merged_at'])
      end
      found.each do |b|
        branches << Branch.new(project: project, name: b['name'], url: b['web_url'], exists: true, merged: b['merged'])
      end
      # A deleted branch is still known through its merge requests
      mrs.map { |mr| mr['source_branch'] }.uniq.each do |name|
        next if found.any? { |b| b['name'] == name }
        branches << Branch.new(project: project, name: name, url: nil, exists: false, merged: false)
      end
    end
    { branches: branches, merge_requests: merge_requests }
  end

  # "id3/4access" from a merge request (its reference "id3/4access!12", or
  # else its URL)
  def self.project_of(mr)
    full = mr.dig('references', 'full').to_s
    return full.sub(/!\d+\z/, '') if full.include?('!')
    mr['web_url'].to_s[%r{\Ahttps?://[^/]+/(.+?)/-/merge_requests/}, 1]
  end

  GREEN = '#1a7f37'.freeze
  AMBER = '#9a6700'.freeze
  BLUE = '#0969da'.freeze
  RED = '#cf222e'.freeze
  GRAY = '#59636e'.freeze

  # The text of the "Ramas" field, in Textile (nil without branches). Nothing
  # in it changes on a plain push: the field (and the issue's history) only
  # changes when a branch appears, is merged or is deleted
  def self.branches_text(refs)
    mrs = refs[:merge_requests]
    lines = refs[:branches].sort_by { |b| [branch_rank(b, mrs), b.project, b.name] }.map do |b|
      own = mrs.select { |mr| mr.project == b.project && mr.source_branch == b.name }.sort_by(&:iid)
      merged_by = own.select { |mr| mr.state == 'merged' }
      name = b.exists ? "\"#{b.name}\":#{b.url}" : "@#{b.name}@"
      state = if !merged_by.empty?
                "#{color('fusionada', GREEN)} por #{mr_links(merged_by)}#{b.exists ? '' : ', borrada'}"
              elsif !b.exists
                color('borrada sin fusionar', GRAY)
              elsif b.merged
                # GitLab says "merged" of a branch whose commits are all in the
                # default branch: a new one with nothing pushed yet, too
                color('sin commits fuera de la rama principal', GRAY)
              else
                color('sin fusionar', AMBER)
              end
      others = own - merged_by
      state += ', ' + others.map { |mr| "#{mr_links([mr])} (#{mr_state_word(mr)})" }.join(', ') unless others.empty?
      "* #{name} (#{b.project}): #{state}"
    end
    lines.empty? ? nil : lines.join("\n")
  end

  # The text of the "MRs" field, in Textile (nil without merge requests)
  def self.merge_requests_text(refs)
    lines = refs[:merge_requests].sort_by { |mr| [mr_rank(mr), mr.project, -mr.iid] }.map do |mr|
      state = case mr.state
              when 'merged'
                date = mr.merged_at.to_s[0, 10].split('-').reverse.join('/')
                color('fusionado', GREEN) + (date.empty? ? '' : " el #{date}")
              when 'closed' then color('cerrado sin fusionar', RED)
              when 'locked' then color('bloqueado', GRAY)
              else color(mr.draft ? 'abierto, en borrador' : 'abierto', BLUE)
              end
      "* #{mr_links([mr])} #{state}: #{notextile(mr.title)} (@#{mr.source_branch}@ → @#{mr.target_branch}@)"
    end
    lines.empty? ? nil : lines.join("\n")
  end

  def self.branch_rank(branch, mrs)
    return 2 if mrs.any? { |mr| mr.project == branch.project && mr.source_branch == branch.name && mr.state == 'merged' }
    branch.exists && !branch.merged ? 0 : (branch.exists ? 1 : 3)
  end

  def self.mr_rank(mr)
    { 'opened' => 0, 'locked' => 1, 'merged' => 2, 'closed' => 3 }.fetch(mr.state, 4)
  end

  def self.mr_state_word(mr)
    { 'merged' => 'fusionado', 'closed' => 'cerrado', 'locked' => 'bloqueado' }.fetch(mr.state) { mr.draft ? 'borrador' : 'abierto' }
  end

  def self.mr_links(mrs)
    mrs.map { |mr| "\"#{mr.project}!#{mr.iid}\":#{mr.url}" }.join(', ')
  end

  def self.color(text, hex)
    "%{color:#{hex}}#{text}%"
  end

  # Text as it is, without Textile (issues still link)
  def self.notextile(text)
    "<notextile>#{text.to_s.gsub('<', '&lt;').gsub('>', '&gt;')}</notextile>"
  end

end
