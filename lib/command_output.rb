# Parses the output of the shell commands run by GitlabHookController#exec2.
module CommandOutput

  # @param lines [Array<String>] the command's output lines (File#readlines)
  # @return [String, nil] the first line, stripped; nil if there's no output
  def self.first_line(lines)
    lines.first&.strip
  end

end
