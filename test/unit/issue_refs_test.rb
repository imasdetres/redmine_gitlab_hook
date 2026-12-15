require 'minitest/autorun'
require_relative '../../lib/issue_refs'

# The "Ramas" field of an issue (its branches and merge requests, as a table),
# kept from the plugin's events [#214463]
class IssueRefsTest < Minitest::Test

  WEB = 'https://git.example.com/id3/4access'.freeze

  # Like what #95185 had when the plugin started (written from GitLab's API),
  # oldest first
  TEXT = <<~TEXT.chomp
    |_. Proyecto |_. Rama |_. MR |_. Estado |
    | id3/4access | @feature/95185_patch@ | "!1029":#{WEB}/-/merge_requests/1029 | %{color:#cf222e}MR cerrado sin fusionar%, %{color:#59636e}rama borrada% |
    | id3/4access | @feature/95185_patch@ | "!1033":#{WEB}/-/merge_requests/1033 | %{color:#1a7f37}fusionada el 19/11/2024%, %{color:#59636e}rama borrada% |
    | id3/4access | "feature/95185_x":#{WEB}/-/tree/feature/95185_x |  | %{color:#9a6700}sin MR% |
    | id3/4access | "feature/95185_q6000_ux300":#{WEB}/-/tree/feature/95185_q6000_ux300 | "!1213":#{WEB}/-/merge_requests/1213 | %{color:#0969da}MR abierto% |
  TEXT

  def mr_event(iid, branch, state, extra = {})
    { 'iid' => iid, 'title' => "MR #{iid}", 'state' => state, 'source_branch' => branch, 'target_branch' => 'master',
      'url' => "#{WEB}/-/merge_requests/#{iid}", 'updated_at' => '2026-12-15 03:00:00 UTC' }.merge(extra)
  end

  # Read and written again, the field comes out the same (a plain push
  # changes nothing)
  def test_round_trip
    r = IssueRefs.parse(TEXT)
    assert_equal [['feature/95185_patch', false], ['feature/95185_x', true], ['feature/95185_q6000_ux300', true]],
                 r.branches.map { |b| [b.name, b.exists] }
    assert_equal [[1029, 'closed', nil], [1033, 'merged', '19/11/2024'], [1213, 'opened', nil]],
                 r.merge_requests.map { |m| [m.iid, m.state, m.merged_on] }
    assert_equal TEXT, IssueRefs.text(r)
    IssueRefs.apply_push(r, project: 'id3/4access', web_url: WEB, branch: 'feature/95185_q6000_ux300', deleted: false)
    assert_equal TEXT, IssueRefs.text(r)
  end

  def test_new_branch_and_its_merge_request
    r = IssueRefs.parse(nil)
    IssueRefs.apply_push(r, project: 'id3/4access', web_url: WEB, branch: 'feature/7_x', deleted: false)
    assert_equal "#{IssueRefs::HEADER}\n| id3/4access | \"feature/7_x\":#{WEB}/-/tree/feature/7_x |  | %{color:#9a6700}sin MR% |",
                 IssueRefs.text(r)
    IssueRefs.apply_merge_request(r, project: 'id3/4access', web_url: WEB, attributes: mr_event(5, 'feature/7_x', 'opened', 'draft' => true))
    assert_includes IssueRefs.text(r), "| \"!5\":#{WEB}/-/merge_requests/5 | %{color:#0969da}MR en borrador% |"
    # Merged, and its branch deleted
    IssueRefs.apply_merge_request(r, project: 'id3/4access', web_url: WEB, attributes: mr_event(5, 'feature/7_x', 'merged'))
    IssueRefs.apply_push(r, project: 'id3/4access', web_url: WEB, branch: 'feature/7_x', deleted: true)
    assert_equal "#{IssueRefs::HEADER}\n| id3/4access | @feature/7_x@ | \"!5\":#{WEB}/-/merge_requests/5 | " \
                 '%{color:#1a7f37}fusionada el 15/12/2026%, %{color:#59636e}rama borrada% |', IssueRefs.text(r)
    # A later event of the merged merge request keeps its date
    IssueRefs.apply_merge_request(r, project: 'id3/4access', web_url: WEB,
                                  attributes: mr_event(5, 'feature/7_x', 'merged', 'updated_at' => '2027-01-02T00:00:00Z'))
    assert_includes IssueRefs.text(r), 'fusionada el 15/12/2026'
    # And it survives being read back
    assert_equal IssueRefs.text(r), IssueRefs.text(IssueRefs.parse(IssueRefs.text(r)))
  end

  # In chronological order: a new branch goes at the end, whatever its name or
  # state, and a branch's merge requests as they were opened
  def test_chronological
    r = IssueRefs.parse(TEXT)
    IssueRefs.apply_push(r, project: 'id3/4access', web_url: WEB, branch: 'feature/95185_a', deleted: false)
    IssueRefs.apply_merge_request(r, project: 'id3/4access', web_url: WEB, attributes: mr_event(1300, 'feature/95185_x', 'merged'))
    IssueRefs.apply_merge_request(r, project: 'id3/4access', web_url: WEB, attributes: mr_event(1301, 'feature/95185_b', 'opened'))
    names = IssueRefs.text(r).split("\n").drop(1).map { |l| l.split(' | ')[1][/feature\/\w+/] }
    assert_equal %w[feature/95185_patch feature/95185_patch feature/95185_x feature/95185_q6000_ux300 feature/95185_a feature/95185_b], names
    assert_equal IssueRefs.text(r), IssueRefs.text(IssueRefs.parse(IssueRefs.text(r)))
  end

  def test_deleted_without_merge_request
    r = IssueRefs.parse(nil)
    IssueRefs.apply_push(r, project: 'id3/agents', web_url: 'https://git.example.com/id3/agents', branch: 'feature/7_y', deleted: false)
    IssueRefs.apply_push(r, project: 'id3/agents', web_url: 'https://git.example.com/id3/agents', branch: 'feature/7_y', deleted: true)
    assert_equal "#{IssueRefs::HEADER}\n| id3/agents | @feature/7_y@ |  | %{color:#59636e}rama borrada% |", IssueRefs.text(r)
    assert_equal [false], IssueRefs.parse(IssueRefs.text(r)).branches.map(&:exists)
  end

  # The first event of an issue whose branches came before the plugin: its
  # merge request's branch is added, existing if it's open
  def test_merge_request_of_an_unknown_branch
    r = IssueRefs.parse(nil)
    IssueRefs.apply_merge_request(r, project: 'id3/4access', web_url: WEB, attributes: mr_event(6, 'feature/7_z', 'opened'))
    assert_equal [['feature/7_z', true]], r.branches.map { |b| [b.name, b.exists] }
  end

  # Lines that aren't its rows (edited by hand) stay, after the table
  def test_other_lines_kept
    r = IssueRefs.parse("Nota a mano\n#{TEXT}\n* otra cosa")
    assert_equal ['Nota a mano', '* otra cosa'], r.other
    assert_equal "#{TEXT}\n\nNota a mano\n* otra cosa", IssueRefs.text(r)
    assert_equal 'Nota', IssueRefs.text(IssueRefs.parse('Nota'))
    assert_nil IssueRefs.text(IssueRefs.parse(''))
  end

  # The rows written with the merge request's title, before 15/12/2026: read,
  # and written again without it
  def test_rows_with_title
    old = "#{IssueRefs::HEADER}\n| id3/4access | \"feature/95185_y\":#{WEB}/-/tree/feature/95185_y | " \
          "\"!1213\":#{WEB}/-/merge_requests/1213 <notextile>[#95185] Q6000 &lt;y&gt; UX300 &#124; 2</notextile> | %{color:#0969da}MR abierto% |"
    r = IssueRefs.parse(old)
    assert_equal [[1213, 'opened', "#{WEB}/-/merge_requests/1213"]], r.merge_requests.map { |m| [m.iid, m.state, m.url] }
    assert_equal "#{IssueRefs::HEADER}\n| id3/4access | \"feature/95185_y\":#{WEB}/-/tree/feature/95185_y | " \
                 "\"!1213\":#{WEB}/-/merge_requests/1213 | %{color:#0969da}MR abierto% |", IssueRefs.text(r)
  end

  def test_crlf_from_redmine
    assert_equal TEXT, IssueRefs.text(IssueRefs.parse(TEXT.gsub("\n", "\r\n")))
  end

end
