# Redmine GitLab Hook

[![Contributors](https://img.shields.io/github/contributors/phlegx/redmine_gitlab_hook.svg)](https://github.com/phlegx/redmine_gitlab_hook/graphs/contributors)
[![Release](https://img.shields.io/github/release/phlegx/redmine_gitlab_hook.svg)](https://github.com/phlegx/redmine_gitlab_hook/releases)
[![Issues](https://img.shields.io/github/issues/phlegx/redmine_gitlab_hook.svg)](https://github.com/phlegx/redmine_gitlab_hook/issues)
[![License](https://img.shields.io/github/license/phlegx/redmine_gitlab_hook.svg)](http://opensource.org/licenses/MIT)


This plugin allows you to update your local Git repositories in Redmine when changes have been pushed to GitLab.

## Features

* Multiple repositories per Redmine project
* Supports Gitlab repository namespaces 
* Fetches all branches from all remotes
* Auto create repository if not exist
* Set path for auto-created repositories
* Set Git command prefix
* Fetch updates from repository
* Fetch with prune mode

## Description

[Redmine](http://redmine.org) has supported Git repositories for a long time, allowing you to browse your code and view your changesets directly in Redmine. For this purpose, Redmine relies on local clones of the Git repositories.

If your shared repository is on a remote machine - for example on GitLab - this unfortunately means a bit of legwork to keep the local, Redmine-accessible repository up-to-date. The common approach is to set up a cronjob that pulls in any changes with regular intervals and updates Redmine with them.

That approach works perfectly fine, but is a bit heavy-handed and cumbersome. The Redmine GitLab Hook plugin allows GitLab to notify your Redmine installation when changes have been pushed to a repository, triggering an update of your local repository and Redmine data only when it is actually necessary.


## Installation

1. **Installing the plugin**
   1. Follow the plugin installation procedure at [http://www.redmine.org/wiki/redmine/Plugins](http://www.redmine.org/wiki/redmine/Plugins).
   2. Restart Redmine instance.
   3. If you already have a local Git repository set up and working from Redmine go to step 3., otherwise continue at step 2.
2. **Setup Git repository sync**
   1. Adding a Git repository to a project (note, this should work whether you want to use Redmine GitLab Hook or not). Simply follow [this instructions](http://www.redmine.org/projects/redmine/wiki/HowTo_keep_in_sync_your_git_repository_for_redmine). If the repository was cloned with `clone --mirror` please turn on the option `all_branches` in the plugin config page.
   2. Restart Redmine instance.
4. **Setup Redmine repository**
   * In the project settings, activate `repository` module and add a new repository. Repository identifier is composed with `{repository_namespace}_{repository_name}`. 
   * Project identifier `test` in repository namespace `business` with repository name `redmine` results in `business_redmine` as repository identifier.
   * If no repository namespace is used, use only the repository name as repository identifier. E.g. `redmine`.
   * If no repository name is given, the repository identifier is the same as the project identifier. E.g. `test`.
   * If no project identifier is given, the project identifier is the same as the repository name. E.g. `redmine`.
5. **Setup GitLab Web hook**
   1. Go to the repository interface on GitLab.
   2. Under *Web Hooks* add a new *Post-Receive URL* of the format: `{redmine_installation_url}/gitlab_hook?key={redmine_repository_API_key}&project_id={redmine_project_identifier}`
   3. Required parameters
      * **project_id** or **repository_name** parameter
      * **key** = Redmine repository API key
   4. Additional optional parameters
      * **project_id** = Redmine project identifier
      * **repository_name** = Name of the Git repository
      * **repository_namespace** = Namespace of the Git repository
      * **repository_git_url** = Git Repository URL for auto create repository

   **Example:**

   [https://redmine.example.com/gitlab_hook?key=j2g7kds9341hj6sdk&project_id=test&repository_name=redmine&repository_namespace=business](https://redmine.example.com/gitlab_hook?key=j2g7kds9341hj6sdk&project_id=test&repository_name=redmine&repository_namespace=business)

That's it. GitLab will now send a HTTP POST to the Redmine GitLab Hook plugin whenever changes are pushed to GitLab. The plugin then takes care of pulling the changes to the local repository and updating the Redmine database with them.

## The issue's "Ramas" field (i+D3)

On every push and merge request event of a branch of an issue, the plugin
updates the issue's field "Ramas": a table of its branches in GitLab, merged or
not, deleted ones too, with their merge requests (project, branch, merge
request: its link, without the title, and state) [#214463], in chronological
order: the branches as they appeared (a new one goes at the end), the merge
requests of each by number. The branches of an issue:

* those whose name carries its number: `feature/1234_…`, `fix/1234-…`;
* those where a push brings commits of the issue, with its number in the
  subject (`[#1234]`) or in the `issues` of an entry of the commit's
  `Changelog:` block (4access' `util/changelog/README.md`): a branch shared by
  several issues (`feature/95185_q6000_ux300` carried about 20). Read from the
  plugin's copy of the repository, fetched before. Only the push's commits
  that aren't in a main branch (`master`, `main`, `develop`, the project's
  default one): a rebase on master doesn't bring master's issues. A new branch
  only counts the commits no other branch has (a copy, or the branch of one
  issue made from a shared one, doesn't take the issues of that one), and a
  push of more than 300 commits none;
* once there, every later event of the branch: its merge requests, its
  deletion.

As the notes, from the event alone and the repository, without GitLab's API:

* The field is its own record: each event reads it, applies what it says (a
  branch pushed or deleted, a merge request opened, changed, merged or closed)
  and writes it again. A line that isn't one of its rows is kept, after the
  table.
* It is saved as an edit of the issue, by the user of the event, only when it
  changes: nothing in its text changes on a plain push.
* A failure is only logged (`GitLabHook: issue refs …` in `production.log`).
* Settings: the id of the field (empty: the issue custom field named "Ramas"),
  a long text with text formatting, for the trackers that need it.

For an issue whose branches and merge requests came before the plugin kept
them, `script/issue_refs.rb` prints the field from GitLab's API, to write it
once by hand (the shared branches, those with an open merge request, in the
projects where it finds the issue or those of `--project`):

```sh
GITLAB_TOKEN=<read_api token> ruby script/issue_refs.rb 95185 [--project id3/4access] [--json]
```

The issue's "Changelog" field is not the plugin's: the agents write it with
`util/changelog/changelog.py issue <id> --update-redmine` of 4access.

## Debug

To debug the API interface of *redmine_gitlab_hook* try out [RESTClient](http://restclient.net) a nice add-on for Chrome, Firefox and Safari.
Please keep in mind, that the request method must be of type **POST**!

## Assumptions

* GitLab >= 5.x.
* Redmine 3.x running on a *nix-like system. Older versions of Redmine will not work.
* Git 1.7.10 or higher available on the commandline. Also supports Git 1.8 repositories which are mirrored with the new `clone --mirror` command (default: off, please turn on in options when new mirror command was used).

## Contributing

1. Fork it ( https://github.com/[your-username]/redmine_gitlab_hook/fork )
2. Create your feature branch (`git checkout -b my-new-feature`)
3. Commit your changes (`git commit -am 'Add some feature'`)
4. Push to the branch (`git push origin my-new-feature`)
5. Create a new Pull Request

## License

The MIT License

Copyright (c) 2019 Phlegx Systems OG
