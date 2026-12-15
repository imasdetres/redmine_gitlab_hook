require 'minitest/autorun'
require_relative '../../lib/issue_refs'

# The "Ramas" and "MRs" fields of an issue, kept from the plugin's events
# [#214463]
class IssueRefsTest < Minitest::Test

  WEB = 'https://git.example.com/id3/4access'.freeze

  # What #95185 had when the plugin started (written from GitLab's API)
  BRANCHES = <<~TEXT.chomp
    * "feature/95185_q6000_ux300":#{WEB}/-/tree/feature/95185_q6000_ux300 (id3/4access): %{color:#9a6700}sin fusionar%, "id3/4access!1213":#{WEB}/-/merge_requests/1213 (abierto)
    * @feature/95185_patch@ (id3/4access): %{color:#1a7f37}fusionada% por "id3/4access!1033":#{WEB}/-/merge_requests/1033, borrada
  TEXT
  MRS = <<~TEXT.chomp
    * "id3/4access!1213":#{WEB}/-/merge_requests/1213 %{color:#0969da}abierto%: <notextile>[#95185] Q6000 &lt;y&gt; UX300</notextile> (@feature/95185_q6000_ux300@ → @master@)
    * "id3/4access!1033":#{WEB}/-/merge_requests/1033 %{color:#1a7f37}fusionado% el 19/11/2024: <notextile>Wipay Q6000 [#95185]</notextile> (@feature/95185_patch@ → @master@)
  TEXT

  def refs
    IssueRefs.parse(BRANCHES, MRS)
  end

  def mr_event(iid, branch, state, extra = {})
    { 'iid' => iid, 'title' => "MR #{iid}", 'state' => state, 'source_branch' => branch, 'target_branch' => 'master',
      'url' => "#{WEB}/-/merge_requests/#{iid}", 'updated_at' => '2026-12-15 03:00:00 UTC' }.merge(extra)
  end

  # Read and written again, the fields come out the same (a plain push
  # changes nothing)
  def test_round_trip
    r = refs
    assert_equal ['feature/95185_q6000_ux300', 'feature/95185_patch'], r.branches.map(&:name)
    assert_equal [true, false], r.branches.map(&:exists)
    assert_equal [[1213, 'opened', nil], [1033, 'merged', '19/11/2024']], r.merge_requests.map { |m| [m.iid, m.state, m.merged_on] }
    assert_equal '[#95185] Q6000 <y> UX300', r.merge_requests.first.title
    assert_equal BRANCHES, IssueRefs.branches_text(r)
    assert_equal MRS, IssueRefs.merge_requests_text(r)
    IssueRefs.apply_push(r, project: 'id3/4access', web_url: WEB, branch: 'feature/95185_q6000_ux300', deleted: false)
    assert_equal BRANCHES, IssueRefs.branches_text(r)
  end

  def test_new_branch_and_its_merge_request
    r = IssueRefs.parse(nil, nil)
    IssueRefs.apply_push(r, project: 'id3/4access', web_url: WEB, branch: 'feature/7_x', deleted: false)
    assert_equal "* \"feature/7_x\":#{WEB}/-/tree/feature/7_x (id3/4access): %{color:#9a6700}sin fusionar%", IssueRefs.branches_text(r)
    assert_nil IssueRefs.merge_requests_text(r)
    IssueRefs.apply_merge_request(r, project: 'id3/4access', web_url: WEB, attributes: mr_event(5, 'feature/7_x', 'opened', 'draft' => true))
    assert_includes IssueRefs.merge_requests_text(r), '%{color:#0969da}abierto, en borrador%: <notextile>MR 5</notextile> (@feature/7_x@ → @master@)'
    assert_includes IssueRefs.branches_text(r), "\"id3/4access!5\":#{WEB}/-/merge_requests/5 (borrador)"
    # Merged, and its branch deleted
    IssueRefs.apply_merge_request(r, project: 'id3/4access', web_url: WEB, attributes: mr_event(5, 'feature/7_x', 'merged'))
    IssueRefs.apply_push(r, project: 'id3/4access', web_url: WEB, branch: 'feature/7_x', deleted: true)
    assert_equal "* @feature/7_x@ (id3/4access): %{color:#1a7f37}fusionada% por \"id3/4access!5\":#{WEB}/-/merge_requests/5, borrada",
                 IssueRefs.branches_text(r)
    assert_includes IssueRefs.merge_requests_text(r), '%{color:#1a7f37}fusionado% el 15/12/2026: '
    # A later event of the merged merge request keeps its date
    IssueRefs.apply_merge_request(r, project: 'id3/4access', web_url: WEB,
                                  attributes: mr_event(5, 'feature/7_x', 'merged', 'updated_at' => '2027-01-02T00:00:00Z'))
    assert_includes IssueRefs.merge_requests_text(r), 'el 15/12/2026'
  end

  def test_deleted_without_merging
    r = IssueRefs.parse(nil, nil)
    IssueRefs.apply_push(r, project: 'id3/agents', web_url: 'https://git.example.com/id3/agents', branch: 'feature/7_y', deleted: false)
    IssueRefs.apply_merge_request(r, project: 'id3/agents', web_url: 'https://git.example.com/id3/agents',
                                  attributes: mr_event(9, 'feature/7_y', 'closed', 'url' => 'https://git.example.com/id3/agents/-/merge_requests/9'))
    IssueRefs.apply_push(r, project: 'id3/agents', web_url: 'https://git.example.com/id3/agents', branch: 'feature/7_y', deleted: true)
    assert_equal '* @feature/7_y@ (id3/agents): %{color:#59636e}borrada sin fusionar%, ' \
                 '"id3/agents!9":https://git.example.com/id3/agents/-/merge_requests/9 (cerrado)', IssueRefs.branches_text(r)
    assert_includes IssueRefs.merge_requests_text(r), '%{color:#cf222e}cerrado sin fusionar%'
  end

  # The first event of an issue whose branches came before the plugin: its
  # merge request's branch is added, existing if it's open
  def test_merge_request_of_an_unknown_branch
    r = IssueRefs.parse(nil, nil)
    IssueRefs.apply_merge_request(r, project: 'id3/4access', web_url: WEB, attributes: mr_event(6, 'feature/7_z', 'opened'))
    assert_equal [['feature/7_z', true]], r.branches.map { |b| [b.name, b.exists] }
  end

  # Lines that aren't the plugin's (edited by hand) stay, after its own
  def test_other_lines_kept
    r = IssueRefs.parse("Nota a mano\n#{BRANCHES}", "#{MRS}\n* otra cosa")
    assert_equal ['Nota a mano'], r.other_branches
    assert_equal "#{BRANCHES}\nNota a mano", IssueRefs.branches_text(r)
    assert_equal "#{MRS}\n* otra cosa", IssueRefs.merge_requests_text(r)
  end

  def test_crlf_from_redmine
    r = IssueRefs.parse(BRANCHES.gsub("\n", "\r\n"), MRS.gsub("\n", "\r\n"))
    assert_equal BRANCHES, IssueRefs.branches_text(r)
    assert_equal MRS, IssueRefs.merge_requests_text(r)
  end

end
