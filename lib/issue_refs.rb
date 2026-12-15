# The "Ramas" field of a Redmine issue [#214463]: its branches in GitLab
# (those whose name carries its number, feature/1234_..., as IssueIdExtractor
# tells it) and their merge requests, as a Textile table: project, branch,
# merge request and state. One row per merge request of a branch, or one for
# a branch without them.
#
# The field is its own record: each push or merge request event of one of the
# issue's branches reads it, applies what the event says (a branch pushed or
# deleted, a merge request opened, changed, merged or closed) and writes it
# again, as the plugin's notes did, from the event alone. A line that isn't
# one of its rows (edited by hand) is kept, after the table.
#
# Plain Ruby (no Rails): IssueRefsUpdater uses it from the webhook, and
# script/issue_refs.rb to write it for issues that had branches before.
module IssueRefs

  Branch = Struct.new(:project, :name, :url, :exists, keyword_init: true)
  MergeRequest = Struct.new(:project, :iid, :title, :state, :draft, :source_branch, :url, :merged_on, keyword_init: true)
  Refs = Struct.new(:branches, :merge_requests, :other, keyword_init: true)

  GREEN = '#1a7f37'.freeze
  AMBER = '#9a6700'.freeze
  BLUE = '#0969da'.freeze
  RED = '#cf222e'.freeze
  GRAY = '#59636e'.freeze

  HEADER = '|_. Proyecto |_. Rama |_. MR |_. Estado |'.freeze
  ROW = %r{\A\| (?<project>[^|\s]+) \| (?:"(?<name>[^"]+)":(?<url>\S+)|@(?<dname>[^@]+)@) \| (?:"!(?<iid>\d+)":(?<mr_url>\S+) <notextile>(?<title>.*?)</notextile>)? ?\| (?<state>.*?) \|\z}

  def self.empty
    Refs.new(branches: [], merge_requests: [], other: [])
  end

  # The field's text, back as data
  def self.parse(text)
    refs = empty
    text.to_s.gsub("\r\n", "\n").split("\n").map(&:rstrip).reject(&:empty?).each do |line|
      next if line == HEADER
      m = ROW.match(line)
      unless m
        refs.other << line
        next
      end
      name = m[:name] || m[:dname]
      state = m[:state]
      branch = refs.branches.find { |b| b.project == m[:project] && b.name == name }
      unless branch
        branch = Branch.new(project: m[:project], name: name, url: m[:url], exists: !state.include?('rama borrada'))
        refs.branches << branch
      end
      next unless m[:iid]
      mr_state, draft = if state.include?('fusionada') then ['merged', false]
                        elsif state.include?('cerrado') then ['closed', false]
                        elsif state.include?('bloqueado') then ['locked', false]
                        else ['opened', state.include?('borrador')]
                        end
      refs.merge_requests << MergeRequest.new(project: m[:project], iid: m[:iid].to_i, url: m[:mr_url], state: mr_state,
                                              draft: draft, source_branch: name, merged_on: state[%r{\d\d/\d\d/\d{4}}],
                                              title: m[:title].gsub('&#124;', '|').gsub('&lt;', '<').gsub('&gt;', '>'))
    end
    refs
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

  # The text of the field, in Textile (nil when empty). Nothing in it changes
  # on a plain push: the field (and the issue's history) only changes when a
  # branch appears or is deleted, or a merge request changes
  def self.text(refs)
    rows = refs.branches.sort_by { |b| [branch_rank(b, refs.merge_requests), b.project, b.name] }.flat_map do |b|
      own = refs.merge_requests.select { |mr| mr.project == b.project && mr.source_branch == b.name }.sort_by { |mr| -mr.iid }
      own.empty? ? [row(b, nil)] : own.map { |mr| row(b, mr) }
    end
    lines = rows.empty? ? [] : [HEADER] + rows
    lines += [''] + refs.other unless refs.other.empty? || rows.empty?
    lines += refs.other if rows.empty?
    lines.empty? ? nil : lines.join("\n")
  end

  def self.row(branch, mr)
    name = branch.exists ? "\"#{branch.name}\":#{branch.url}" : "@#{branch.name}@"
    mr_cell = mr ? "\"!#{mr.iid}\":#{mr.url} #{notextile(mr.title)}" : ''
    state = case mr&.state
            when nil then branch.exists ? color('sin MR', AMBER) : nil
            when 'merged' then color(mr.merged_on ? "fusionada el #{mr.merged_on}" : 'fusionada', GREEN)
            when 'closed' then color('MR cerrado sin fusionar', RED)
            when 'locked' then color('MR bloqueado', GRAY)
            else color(mr.draft ? 'MR en borrador' : 'MR abierto', BLUE)
            end
    state = [state, branch.exists ? nil : color('rama borrada', GRAY)].compact.join(', ')
    "| #{branch.project} | #{name} | #{mr_cell} | #{state} |"
  end

  # Branches being worked on first, then the merged ones, then the deleted
  def self.branch_rank(branch, mrs)
    return 1 if mrs.any? { |mr| mr.project == branch.project && mr.source_branch == branch.name && mr.state == 'merged' }
    branch.exists ? 0 : 2
  end

  def self.color(text, hex)
    "%{color:#{hex}}#{text}%"
  end

  # Text as it is, without Textile nor cell separators (issues still link)
  def self.notextile(text)
    "<notextile>#{text.to_s.gsub('<', '&lt;').gsub('>', '&gt;').gsub('|', '&#124;')}</notextile>"
  end

end
