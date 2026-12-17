require 'open3'
require 'shellwords'
require_relative 'issue_id_extractor'

# The issues of a branch that isn't named after them [#214463]: a branch
# shared by several issues (feature/95185_q6000_ux300 carried about 20) has
# commits of each, with its number in the subject ([#1234]) or in the
# "issues" of an entry of the commit's "Changelog:" block (4access'
# util/changelog/README.md). Only the commits a push brings, read from the
# plugin's local copy of the repository, which it fetches before:
#
# - the commits of the push that aren't in a main branch (master, main,
#   develop, the project's default one): a rebase on master brings master's
#   commits again, and they aren't the branch's;
# - a new branch only has the commits no other branch has: one made from
#   another branch (a copy, or the branch of one issue made from the shared
#   one) doesn't take the issues of that one.
#
# Plain Ruby (no Rails), as IssueRefs.
module BranchIssues

  # The branches that live on, with the commits of every issue
  MAIN_BRANCHES = %w[master main develop].freeze
  # A push with more commits than this isn't a branch's work (a branch made
  # from an old one, or from another long-lived branch): none of them counts
  MAX_COMMITS = 300
  NO_COMMIT = ('0' * 40).freeze

  def self.main_branch?(branch, default_branch = nil)
    MAIN_BRANCHES.include?(branch) || branch == default_branch.to_s
  end

  # The issues of the commits a push brings to a branch
  # @param git [Array<String>] the command that runs git on the repository,
  #   e.g. ['git', '--git-dir=/var/repos/id3/4access']
  # @param before [String] the branch's commit before the push (NO_COMMIT for
  #   a new branch)
  # @param after [String] the one after it
  # @return [Array<Integer>]
  def self.of_push(git, branch:, before:, after:, default_branch: nil, logger: nil)
    return [] if branch.to_s.empty? || main_branch?(branch, default_branch) || after == NO_COMMIT
    # Commit ids, nothing git could take for an option
    return [] unless sha?(after) && commit?(git, after)
    bases = (MAIN_BRANCHES + [default_branch.to_s]).uniq.reject(&:empty?).map { |b| "refs/heads/#{b}" }
    bases.select! { |ref| commit?(git, ref) }
    args = [after, '--not'] + bases
    if before == NO_COMMIT || !sha?(before) || !commit?(git, before)
      # Only its own: not in any other branch
      args += ["--exclude=#{branch}", '--branches']
    else
      args << before
    end
    messages = log(git, args)
    return [] unless messages
    if messages.size > MAX_COMMITS
      logger&.info("GitLabHook: #{branch}: #{messages.size} commits in the push, more than #{MAX_COMMITS}: no issue taken from them")
      return []
    end
    from_messages(messages)
  end

  # The issues of some commit messages: the [#1234] of their subject, and the
  # "issues" of their "Changelog:" block
  def self.from_messages(messages)
    messages.flat_map { |m| from_message(m) }.uniq
  end

  def self.from_message(message)
    text = message.to_s.gsub("\r\n", "\n")
    subject = text.lstrip.split("\n", 2).first.to_s
    ids = []
    subject.scan(IssueIdExtractor::BRACKET_REF_RE) { |m| ids << m[0].to_i }
    (ids + changelog_issues(text)).uniq
  end

  # The "issues" of the entries of a "Changelog:" block, as 4access'
  # changelog.py reads it: the indented lines after a line "Changelog:".
  # Not a YAML parser (the entries' texts aren't valid YAML for Ruby's):
  # "issues: [1, 2]", "issues: 1" or a list below it ("- 1")
  def self.changelog_issues(message)
    lines = message.split("\n")
    start = lines.index { |l| l =~ /\AChangelog:\s*\z/ }
    return [] unless start
    body = lines[(start + 1)..-1].take_while { |l| l.strip.empty? || l.start_with?(' ') }
    ids = []
    list_indent = nil
    body.each do |line|
      if (m = line.match(/\A(\s*)(?:-\s+)?issues:\s*(.*?)\s*\z/))
        list_indent = nil
        if m[2].empty?
          list_indent = line.index('issues:')
        else
          m[2].scan(/\d+/) { |id| ids << id.to_i }
        end
      elsif list_indent && (m = line.match(/\A(\s*)-\s*['"]?(\d+)['"]?\s*\z/)) && m[1].size >= list_indent
        ids << m[2].to_i
      elsif !line.strip.empty?
        list_indent = nil
      end
    end
    ids.uniq
  end

  def self.sha?(rev)
    rev.to_s.match?(/\A\h{40}(\h{24})?\z/)
  end

  def self.commit?(git, rev)
    _out, status = Open3.capture2(*git, 'rev-parse', '--verify', '-q', "#{rev}^{commit}")
    status.success?
  rescue StandardError
    false
  end

  # The messages of git log's commits, nil if it fails. One more than
  # MAX_COMMITS at most
  def self.log(git, args)
    out, status = Open3.capture2(*git, 'log', "--max-count=#{MAX_COMMITS + 1}", '--format=%B%x00', *args, '--')
    return nil unless status.success?
    out.split("\0").map(&:strip).reject(&:empty?)
  rescue StandardError
    nil
  end

  # The command that runs git on a repository: the plugin's prefix
  # ("sudo -u git", or nothing), git, and its --git-dir
  def self.command(prefix, git_bin, git_dir)
    Shellwords.split(prefix.to_s) + Shellwords.split(git_bin.to_s) + ["--git-dir=#{git_dir}"]
  end

end
