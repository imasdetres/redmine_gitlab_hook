require 'minitest/autorun'
require_relative '../../lib/issue_refs'

# The "Ramas" and "MRs" fields of an issue from GitLab's answers [#214463]
class IssueRefsTest < Minitest::Test

  BASE = 'https://git.example.com'.freeze

  # Answers GitLab's API paths with canned JSON, and remembers the requests
  class FakeClient
    attr_reader :base_url, :requests

    def initialize(answers)
      @base_url = BASE
      @answers = answers
      @requests = []
    end

    def get(path, params = {})
      @requests << [path, params]
      @answers.fetch([path, params.reject { |k, _| k == :max_pages }]) { [] }
    end
  end

  def mr(iid, branch, state, extra = {})
    { 'iid' => iid, 'title' => "MR #{iid} [#95185]", 'state' => state, 'draft' => false, 'source_branch' => branch,
      'target_branch' => 'master', 'web_url' => "#{BASE}/id3/4access/-/merge_requests/#{iid}",
      'references' => { 'full' => "id3/4access!#{iid}" } }.merge(extra)
  end

  def answers
    p = '/projects/id3%2F4access'
    {
      ['/merge_requests', { scope: 'all', state: 'all', search: '95185', in: 'title,description' }] =>
        [mr(1213, 'feature/95185_q6000_ux300', 'opened'), mr(1033, 'feature/95185_patch', 'merged', 'merged_at' => '2024-11-19T14:13:20Z'),
         mr(1216, 'feature/210186_probe', 'merged')],
      ["#{p}/repository/branches", { search: '95185' }] =>
        [{ 'name' => 'feature/95185_q6000_ux300', 'merged' => false, 'web_url' => "#{BASE}/id3/4access/-/tree/feature/95185_q6000_ux300" },
         { 'name' => 'feature/95185_old', 'merged' => false, 'web_url' => "#{BASE}/id3/4access/-/tree/feature/95185_old" },
         { 'name' => 'feature/95185_new', 'merged' => true, 'web_url' => "#{BASE}/id3/4access/-/tree/feature/95185_new" },
         { 'name' => 'feature/951850_other', 'merged' => false, 'web_url' => "#{BASE}/id3/4access/-/tree/feature/951850_other" }],
      ["#{p}/merge_requests", { state: 'all', search: '95185', in: 'title,description' }] =>
        [mr(1213, 'feature/95185_q6000_ux300', 'opened'), mr(1033, 'feature/95185_patch', 'merged', 'merged_at' => '2024-11-19T14:13:20Z')],
      ["#{p}/merge_requests", { state: 'all', source_branch: 'feature/95185_old' }] =>
        [mr(1029, 'feature/95185_old', 'closed', 'title' => 'Draft: *old* <b>')]
    }
  end

  def test_collect
    client = FakeClient.new(answers)
    refs = IssueRefs.collect(client, 95185, [])
    assert_equal %w[feature/95185_q6000_ux300 feature/95185_old feature/95185_new feature/95185_patch], refs[:branches].map(&:name)
    assert_equal [false], refs[:branches].select { |b| b.name == 'feature/95185_patch' }.map(&:exists)
    assert_equal [1213, 1033, 1029], refs[:merge_requests].map(&:iid)  # Not 1216: its branch is another issue's
    # The project comes from the merge requests that name the issue
    assert_includes client.requests.map(&:first), '/projects/id3%2F4access/repository/branches'
  end

  def test_branches_text
    text = IssueRefs.branches_text(IssueRefs.collect(FakeClient.new(answers), 95185, []))
    assert_equal [
      "* \"feature/95185_old\":#{BASE}/id3/4access/-/tree/feature/95185_old (id3/4access): %{color:#9a6700}sin fusionar%, " \
        "\"id3/4access!1029\":#{BASE}/id3/4access/-/merge_requests/1029 (cerrado)",
      "* \"feature/95185_q6000_ux300\":#{BASE}/id3/4access/-/tree/feature/95185_q6000_ux300 (id3/4access): %{color:#9a6700}sin fusionar%, " \
        "\"id3/4access!1213\":#{BASE}/id3/4access/-/merge_requests/1213 (abierto)",
      "* \"feature/95185_new\":#{BASE}/id3/4access/-/tree/feature/95185_new (id3/4access): " \
        '%{color:#59636e}sin commits fuera de la rama principal%',
      "* @feature/95185_patch@ (id3/4access): %{color:#1a7f37}fusionada% por " \
        "\"id3/4access!1033\":#{BASE}/id3/4access/-/merge_requests/1033, borrada"
    ], text.split("\n")
  end

  def test_merge_requests_text
    text = IssueRefs.merge_requests_text(IssueRefs.collect(FakeClient.new(answers), 95185, []))
    lines = text.split("\n")
    assert_equal "* \"id3/4access!1213\":#{BASE}/id3/4access/-/merge_requests/1213 %{color:#0969da}abierto%: " \
                 '<notextile>MR 1213 [#95185]</notextile> (@feature/95185_q6000_ux300@ → @master@)', lines[0]
    assert_includes lines[1], '%{color:#1a7f37}fusionado% el 19/11/2024: '
    # Titles as they are: no Textile, no HTML
    assert_includes lines[2], '%{color:#cf222e}cerrado sin fusionar%: <notextile>Draft: *old* &lt;b&gt;</notextile>'
  end

  def test_nothing
    refs = IssueRefs.collect(FakeClient.new({}), 1, [])
    assert_nil IssueRefs.branches_text(refs)
    assert_nil IssueRefs.merge_requests_text(refs)
  end

  def test_projects_in
    text = "* \"feature/1_a\":#{BASE}/id3/4access/-/tree/feature/1_a (id3/4access)\n" \
           "* \"grp/sub/proj!3\":#{BASE}/grp/sub/proj/-/merge_requests/3"
    assert_equal %w[id3/4access grp/sub/proj], IssueRefs.projects_in(text, BASE)
    assert_equal [], IssueRefs.projects_in(nil, BASE)
  end

  # Nothing in the text changes on a plain push: the same answers, the same text
  def test_stable
    a = IssueRefs.branches_text(IssueRefs.collect(FakeClient.new(answers), 95185, ['id3/4access']))
    b = IssueRefs.branches_text(IssueRefs.collect(FakeClient.new(answers), 95185, []))
    assert_equal a, b
  end

end
