require 'minitest/autorun'
require 'tmpdir'
require_relative '../../lib/branch_issues'

# The issues of a branch shared by several, from the commits a push brings
# [#214463]
class BranchIssuesTest < Minitest::Test

  def test_from_message
    assert_equal [210337], BranchIssues.from_message("[#210337] Q6000: the sale\n\nBody [#1]\n\nChangelog: none")
    assert_equal [5, 6], BranchIssues.from_message("[refs #5] [#6] x")
    # The "issues" of the block, in its three forms
    message = <<~MSG
      [#95185] Q6000: the 52

      Changelog:
        - apps: [3ATM, 3Terminal]
          issues: [172978, 214242]
          text: Q6000: una "denegada" (52) que trae una autorización se toma por cobro
          details:
            - Solo en la última venta: issues: 999
        - apps: [3ATM]
          issues: 210011
          text: Q6000: x
        - issues:
            - 212133
            - '212134'
          apps: [3ATM]
          text: y
    MSG
    assert_equal [95185, 172978, 214242, 210011, 212133, 212134], BranchIssues.from_message(message)
    # Not in a "Changelog:" line with text, nor after the block
    assert_equal [7], BranchIssues.from_message("[#7] x\n\nChangelog: none\nissues: [8]")
    assert_equal [7], BranchIssues.from_message("[#7] x\n\nChangelog:\n  - text: a\n\nissues: [8]")
    assert_equal [], BranchIssues.from_message("Merge branch 'master' into feature/x")
  end

  def test_main_branch
    assert BranchIssues.main_branch?('master')
    assert BranchIssues.main_branch?('develop')
    assert BranchIssues.main_branch?('stable', 'stable')
    refute BranchIssues.main_branch?('feature/95185_q6000_ux300', 'master')
  end

  # A repository like the plugin's copy: master, a branch shared by several
  # issues, and the branch of one of them made from it
  def test_of_push
    Dir.mktmpdir do |dir|
      git = ['git', '-C', dir, '-c', 'user.name=t', '-c', 'user.email=t@t']
      run = ->(*args) { out, status = Open3.capture2e(*git, *args); assert status.success?, out; out.strip }
      commit = ->(message) { run.call('commit', '-q', '--allow-empty', '-m', message); run.call('rev-parse', 'HEAD') }
      run.call('init', '-q', '-b', 'master')
      commit.call('[#1] in master')
      run.call('checkout', '-q', '-b', 'feature/95185_q6000_ux300')
      a = commit.call('[#95185] first')
      b = commit.call("[#210337] second\n\nChangelog:\n  - apps: [3ATM]\n    issues: [210337, 214242]\n    text: x")
      repo = BranchIssues.command('', 'git', File.join(dir, '.git'))
      push = ->(branch, before, after) { BranchIssues.of_push(repo, branch: branch, before: before, after: after, default_branch: 'master') }
      none = BranchIssues::NO_COMMIT

      # A new branch: its commits that aren't in master
      assert_equal [210337, 214242, 95185], push.call('feature/95185_q6000_ux300', none, b)
      # A push: only the commits it brings
      c = commit.call('[#206636] third')
      assert_equal [206636], push.call('feature/95185_q6000_ux300', b, c)
      assert_equal [], push.call('feature/95185_q6000_ux300', c, c)
      # Rebased on master: master's new commits aren't the branch's
      run.call('checkout', '-q', 'master')
      m = commit.call('[#2] master again')
      run.call('checkout', '-q', 'feature/95185_q6000_ux300')
      run.call('rebase', '-q', 'master')
      rebased = run.call('rev-parse', 'HEAD')
      assert_equal [206636, 210337, 214242, 95185], push.call('feature/95185_q6000_ux300', c, rebased)
      refute_includes push.call('feature/95185_q6000_ux300', none, rebased), 2
      # The branch of one issue made from the shared one only has its own
      run.call('checkout', '-q', '-b', 'feature/212554_x')
      d = commit.call('[#212554] its own')
      assert_equal [212554], push.call('feature/212554_x', none, d)
      # A copy of a branch: nothing of its own
      run.call('branch', 'backup', d)
      assert_equal [], push.call('backup', none, d)
      # Main branches, deletions, commits it doesn't have
      assert_equal [], push.call('master', a, m)
      assert_equal [], push.call('feature/212554_x', d, none)
      assert_equal [], push.call('feature/212554_x', d, 'f' * 40)
      assert_equal [], push.call('feature/212554_x', d, 'HEAD')
      assert_equal [], push.call('feature/212554_x', d, '--all')
      # Too many commits: none counts
      many = BranchIssues::MAX_COMMITS + 1
      run.call('checkout', '-q', '-b', 'feature/9_old', 'master')
      many.times { |i| commit.call("[##{1000 + i}] old") }
      assert_equal [], push.call('feature/9_old', none, run.call('rev-parse', 'HEAD'))
    end
  end

  def test_command
    assert_equal %w[sudo -u git git --git-dir=/var/repos/a\ b], BranchIssues.command('sudo -u git', 'git', '/var/repos/a b')
    assert_equal ['git', '--git-dir=/r'], BranchIssues.command('', 'git', '/r')
  end

end
