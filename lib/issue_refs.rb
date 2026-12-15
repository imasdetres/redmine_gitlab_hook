# The "Ramas" and "MRs" fields of a Redmine issue [#214463]: its branches in
# GitLab (those whose name carries its number, feature/1234_..., as
# IssueIdExtractor tells it) and their merge requests, in Textile.
#
# The fields are their own record: each push or merge request event of one of
# the issue's branches reads them, applies what the event says (a branch
# pushed or deleted, a merge request opened, changed, merged or closed) and
# writes them again, as the plugin's notes did, from the event alone. A line
# that isn't one of theirs (edited by hand) is kept as it is.
#
# Plain Ruby (no Rails): IssueRefsUpdater uses it from the webhook, and
# script/issue_refs.rb to write them for issues that had branches before.
module IssueRefs

  Branch = Struct.new(:project, :name, :url, :exists, keyword_init: true)
  MergeRequest = Struct.new(:project, :iid, :title, :state, :draft, :source_branch, :target_branch, :url,
                            :merged_on, keyword_init: true)

  # What the fields say: {branches: [Branch], merge_requests: [MergeRequest],
  # other: [lines of the fields that aren't theirs]}
  Refs = Struct.new(:branches, :merge_requests, :other_branches, :other_merge_requests, keyword_init: true)

  GREEN = '#1a7f37'.freeze
  AMBER = '#9a6700'.freeze
  BLUE = '#0969da'.freeze
  RED = '#cf222e'.freeze
  GRAY = '#59636e'.freeze

  MR_STATES = { 'abierto' => ['opened', false], 'abierto, en borrador' => ['opened', true], 'fusionado' => ['merged', false],
                'cerrado sin fusionar' => ['closed', false], 'bloqueado' => ['locked', false] }.freeze

  BRANCH_LINE = /\A\* (?:"(?<name>[^"]+)":(?<url>\S+)|@(?<dname>[^@]+)@) \((?<project>[^)\s]+)\):/
  MR_LINE = %r{\A\* "(?<project>[^"!\s]+)!(?<iid>\d+)":(?<url>\S+) %\{color:\#\h+\}(?<state>[^%]+)%(?: el (?<date>\d\d/\d\d/\d{4}))?: <notextile>(?<title>.*)</notextile> \(@(?<source>[^@]+)@ → @(?<target>[^@]+)@\)\z}

  def self.empty
    Refs.new(branches: [], merge_requests: [], other_branches: [], other_merge_requests: [])
  end

  # The fields' texts, back as data
  def self.parse(branches_text, merge_requests_text)
    refs = empty
    lines(branches_text).each do |line|
      m = BRANCH_LINE.match(line)
      if m
        refs.branches << Branch.new(project: m[:project], name: m[:name] || m[:dname], url: m[:url], exists: !m[:name].nil?)
      else
        refs.other_branches << line
      end
    end
    lines(merge_requests_text).each do |line|
      m = MR_LINE.match(line)
      state, draft = m && MR_STATES[m[:state]]
      if state
        refs.merge_requests << MergeRequest.new(project: m[:project], iid: m[:iid].to_i, url: m[:url], state: state, draft: draft,
                                                merged_on: m[:date], title: m[:title].gsub('&lt;', '<').gsub('&gt;', '>'),
                                                source_branch: m[:source], target_branch: m[:target])
      else
        refs.other_merge_requests << line
      end
    end
    refs
  end

  def self.lines(text)
    text.to_s.gsub("\r\n", "\n").split("\n").map(&:rstrip).reject(&:empty?)
  end

  # A push to a branch of the issue: it exists, or it was deleted
  # @param web_url [String] the project's, e.g. https://git.imasdetres.com/id3/4access
  def self.apply_push(refs, project:, web_url:, branch:, deleted:)
    b = refs.branches.find { |x| x.project == project && x.name == branch }
    unless b
      b = Branch.new(project: project, name: branch)
      refs.branches << b
    end
    b.exists = !deleted
    b.url = "#{web_url}/-/tree/#{branch}" unless deleted
    refs
  end

  # A merge request event of a branch of the issue
  # @param attributes [Hash] the payload's object_attributes
  def self.apply_merge_request(refs, project:, web_url:, attributes:)
    iid = attributes['iid'].to_i
    mr = refs.merge_requests.find { |x| x.project == project && x.iid == iid }
    unless mr
      mr = MergeRequest.new(project: project, iid: iid)
      refs.merge_requests << mr
    end
    mr.title = attributes['title'].to_s
    mr.state = attributes['state'].to_s
    mr.draft = attributes['draft'] || attributes['work_in_progress'] || false
    mr.source_branch = attributes['source_branch'].to_s
    mr.target_branch = attributes['target_branch'].to_s
    mr.url = attributes['url'] || "#{web_url}/-/merge_requests/#{iid}"
    if mr.state == 'merged'
      mr.merged_on ||= date(attributes['merged_at'] || attributes['updated_at'])
    else
      mr.merged_on = nil
    end
    # Its branch, known from now on (a merge request is opened on a branch
    # that exists; the deletion of a merged one comes as a push)
    unless refs.branches.any? { |b| b.project == project && b.name == mr.source_branch }
      refs.branches << Branch.new(project: project, name: mr.source_branch, url: "#{web_url}/-/tree/#{mr.source_branch}",
                                  exists: %w[opened locked].include?(mr.state))
    end
    refs
  end

  # "19/11/2024" from GitLab's "2024-11-19T14:13:20Z" or "2024-11-19 14:13:20 UTC"
  def self.date(time)
    m = /\A(\d{4})-(\d\d)-(\d\d)/.match(time.to_s)
    m && "#{m[3]}/#{m[2]}/#{m[1]}"
  end

  # The text of the "Ramas" field, in Textile (nil when empty)
  def self.branches_text(refs)
    mrs = refs.merge_requests
    lines = refs.branches.sort_by { |b| [branch_rank(b, mrs), b.project, b.name] }.map do |b|
      own = mrs.select { |mr| mr.project == b.project && mr.source_branch == b.name }.sort_by(&:iid)
      merged_by = own.select { |mr| mr.state == 'merged' }
      name = b.exists ? "\"#{b.name}\":#{b.url}" : "@#{b.name}@"
      state = if !merged_by.empty?
                "#{color('fusionada', GREEN)} por #{mr_links(merged_by)}#{b.exists ? '' : ', borrada'}"
              elsif !b.exists
                color('borrada sin fusionar', GRAY)
              else
                color('sin fusionar', AMBER)
              end
      others = own - merged_by
      state += ', ' + others.map { |mr| "#{mr_links([mr])} (#{mr_state_word(mr)})" }.join(', ') unless others.empty?
      "* #{name} (#{b.project}): #{state}"
    end
    text(lines + refs.other_branches)
  end

  # The text of the "MRs" field, in Textile (nil when empty)
  def self.merge_requests_text(refs)
    lines = refs.merge_requests.sort_by { |mr| [mr_rank(mr), mr.project, -mr.iid] }.map do |mr|
      state = case mr.state
              when 'merged' then color('fusionado', GREEN) + (mr.merged_on ? " el #{mr.merged_on}" : '')
              when 'closed' then color('cerrado sin fusionar', RED)
              when 'locked' then color('bloqueado', GRAY)
              else color(mr.draft ? 'abierto, en borrador' : 'abierto', BLUE)
              end
      "* #{mr_links([mr])} #{state}: #{notextile(mr.title)} (@#{mr.source_branch}@ → @#{mr.target_branch}@)"
    end
    text(lines + refs.other_merge_requests)
  end

  def self.text(lines)
    lines.empty? ? nil : lines.join("\n")
  end

  def self.branch_rank(branch, mrs)
    return 1 if mrs.any? { |mr| mr.project == branch.project && mr.source_branch == branch.name && mr.state == 'merged' }
    branch.exists ? 0 : 2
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
