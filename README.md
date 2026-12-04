# bump-version-action

A GitHub Action that sets the version in `package.json` one step above the base branch and pushes the commit to the pull request branch, so that every MyPreflight pull request is ready to release when it merges. The step follows the pull request title, a [Conventional Commit](https://www.conventionalcommits.org/en/v1.0.0/), or is a patch by default.

The version lands in the squash commit, and the release workflow of each repository tags whatever `package.json` says once it reaches `main`.

## Requirements

- The pull request branch checked out with `ref: ${{ github.head_ref }}` and a token that can push to it.
- A GitHub App token for the checkout, from `actions/create-github-app-token` with `permission-contents: write`. A push made with `GITHUB_TOKEN` does not start new workflow runs, so the checks would not run on the bumped commit.
- The app credentials as Actions secrets, and also as Dependabot secrets, because workflows started by Dependabot cannot read Actions secrets.
- `jq`, `npm` and `gh` on the `PATH`, as on GitHub-hosted runners.
- With `update-branch`, the full history, from `fetch-depth: 0` on the checkout. A shallow checkout is deepened first.
- `package.json` and `package-lock.json` formatted the way `npm` writes them, as Prettier also does, so that setting the version changes only its lines.

## Usage

```yaml
- name: Merge main and bump the version by the title
  uses: mypreflight/bump-version-action@<commit SHA>
  with:
    app-slug: ${{ steps.app-token.outputs.app-slug }}
    author: ${{ github.event.pull_request.user.login }}
    signing-key: ${{ secrets.VERSION_BUMP_SIGNING_KEY }}
    title: ${{ github.event.pull_request.title }}
    update-branch: true
```

## Inputs

| Input               | Description                                                                                  | Required | Default                   |
|---------------------|----------------------------------------------------------------------------------------------|----------|---------------------------|
| `app-slug`          | Slug of the GitHub App whose bot commits, and authors too when `author` is empty             | No       | `github-actions`          |
| `author`            | GitHub login that authors the commits, usually the pull request's author                     | No       | `''`                      |
| `base-ref`          | Branch whose version is bumped                                                               | No       | `${{ github.base_ref }}`  |
| `bump`              | Part of the version to increase: `major`, `minor` or `patch`. Ignored when `title` is set    | No       | `patch`                   |
| `signing-key`       | SSH private key, without a passphrase, registered as a signing key on the `author`'s account | No       | `''`                      |
| `title`             | Pull request title in the Conventional Commits form, which picks the part to increase        | No       | `''`                      |
| `update-branch`     | Merge the base branch into the pull request branch first when the branch is behind it        | No       | `false`                   |
| `working-directory` | Directory with the `package.json` file                                                       | No       | `.`                       |

## Outputs

| Output    | Description                                                                                                  |
|-----------|--------------------------------------------------------------------------------------------------------------|
| `version` | The version the pull request branch carries after the run, empty when the base branch did not merge cleanly |

## How it works

The action reads the version from `package.json` on the base branch and increases one part of it. If the pull request branch already has that version, the action does nothing, so it can run on every push. Otherwise it sets the version with `npm version`, which also updates `package-lock.json`, and pushes a commit committed by the app's bot.

### Commit author

With `author`, the person or bot it names authors every commit the action makes: the version bump, the merge of the base branch and the version set back before it. The app's bot stays the committer, unless `signing-key` is one of the author's keys (see below). When the pull request is squashed, GitHub then finds no second author, so the squash commit has no `Co-authored-by` line for the bot.

The action takes the login as the event payload gives it, such as `octocat` or `dependabot[bot]`, or as `gh pr list` does, such as `app/dependabot`. It uses the account's name and its `users.noreply.github.com` address. If no account has that login, the bot authors the commit and the run leaves a warning but succeeds, so a lookup never blocks a pull request.

### Signed commits

The bot's commits are not signed, so GitHub shows a commit it authors for someone with vigilant mode as "Unverified". GitHub signs a bot's commits only when they carry no custom author, and it cannot sign for a person, so the only way to verify a commit authored by a person is to sign it with one of their keys.

With `signing-key`, the action reads the key's public half and looks for it among the `author`'s SSH signing keys on GitHub. When it finds it, the `author` is also the committer of every commit the action makes, and each is signed with the key, so GitHub shows them as "Verified". When the key belongs to someone else, as on a Dependabot pull request, the commits stay unsigned and the bot commits them as usual. A key with a passphrase leaves a warning and the commits unsigned.

The action writes the key to a temporary file only for its own run and deletes it on exit, and it sets the signing up through the environment of its own process, so the repository's git config does not change.

To set it up for one person:

1. Create a key used only for this: `ssh-keygen -t ed25519 -N '' -C 'version bumps' -f version-bump`.
2. Add `version-bump.pub` to the account as a signing key (not an authentication key): `gh ssh-key add version-bump.pub --type signing --title 'Version bumps'`.
3. Store `version-bump` as a secret the workflows can read, such as an organization secret limited to the repositories that use the action, then delete the file.

Anyone who can change a workflow in those repositories can sign commits as that person with the key. Delete the signing key from the account to stop that; commits signed before keep their status.

With `title`, the title picks the part:

| Title                                                                                  | Part  | `1.4.2` becomes |
|----------------------------------------------------------------------------------------|-------|-----------------|
| `feat: …` or `feat(scope): …`                                                          | minor | `1.5.0`         |
| any type with `!` before the colon, such as `feat!: …` or `fix(api)!: …`               | major | `2.0.0`         |
| `build`, `chore`, `ci`, `docs`, `fix`, `perf`, `refactor`, `revert`, `style` or `test` | patch | `1.4.3`         |

Any other title fails the action before it changes anything, with an error saying what a valid title looks like. The type is lowercase and followed by a colon and a space. The part is always counted from the base branch, so changing `feat` to `fix` moves the pull request from `1.5.0` back to `1.4.3`.

The commit messages end with `[dependabot skip]`, so Dependabot can still rebase and update its own pull requests.

### Updating the branch

Once a pull request carries a bumped version, every later change to the version on the base branch conflicts with it, so the branch can no longer be updated from the base. With `update-branch: true`, when the branch is behind the base branch, the action:

1. sets the version on the branch back to the one it was forked from, so the version line no longer differs from the fork point;
2. merges the base branch, which now brings in the base version without a conflict;
3. sets the version one step above the base branch, as usual;

and pushes once. If anything else conflicts, it aborts the merge, pushes nothing, leaves a warning and succeeds, so the author can merge by hand. The version follows on the next run.

Run it after every push to the base branch, for each open pull request, to keep them all mergeable. Leave it off for Dependabot pull requests: Dependabot rebases them itself, and stops doing so once someone else merges into its branch.
