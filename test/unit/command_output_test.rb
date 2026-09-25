require 'minitest/autorun'
require_relative '../../lib/command_output'

# Regression tests for exec2's output parsing [#37852].
#
# exec2 used to return `output_from_command[0].strip!`, which:
#   1. raised NoMethodError (undefined method `strip!' for nil) when the command
#      succeeded without printing anything. Observed in production.log for
#      parkapp/stress: `git branch --contains <sha>` printed nothing (no local
#      branch contained the commit) and the webhook answered 500.
#   2. returned nil when the first line had nothing to strip (String#strip!
#      returns nil when it doesn't modify the string).
class CommandOutputTest < Minitest::Test

  def test_no_output_is_nil
    assert_nil CommandOutput.first_line([])
  end

  def test_first_line_without_surrounding_whitespace
    assert_equal 'v1.2-3-gabcdef0', CommandOutput.first_line(['v1.2-3-gabcdef0'])
  end

  def test_first_line_is_stripped
    assert_equal '0.1.0-8-ga90f3d5', CommandOutput.first_line(["0.1.0-8-ga90f3d5\n"])
  end

  # `git branch --contains` output: only the first branch is used
  def test_only_first_line
    lines = ["  feature/37851\n", "  feature/37851_2\n", "* master\n"]
    assert_equal 'feature/37851', CommandOutput.first_line(lines)
  end

  def test_blank_first_line_is_empty_string
    assert_equal '', CommandOutput.first_line(["\n", "master\n"])
  end

end
