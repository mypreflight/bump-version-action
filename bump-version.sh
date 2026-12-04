#!/usr/bin/env bash
set -euo pipefail

if [ -z "$BASE_REF" ]; then
  echo "❌ No base branch. Run the action on a pull request or set the base-ref input."
  exit 1
fi

if [ -n "$TITLE" ]; then
  pattern='^(build|chore|ci|docs|feat|fix|perf|refactor|revert|style|test)(\([^()]+\))?(!)?: [^[:space:]]'
  if [[ ! "$TITLE" =~ $pattern ]]; then
    echo "::error::The title \"$TITLE\" is not a Conventional Commit."
    echo "Start it with a type, an optional scope in brackets and a ! for a breaking change, then a colon and a space: \"feat: …\", \"fix(cargo): …\" or \"feat!: …\"."
    echo "Types: build, chore, ci, docs, feat, fix, perf, refactor, revert, style and test."
    exit 1
  fi
  if [ -n "${BASH_REMATCH[3]}" ]; then
    BUMP=major
  elif [ "${BASH_REMATCH[1]}" = feat ]; then
    BUMP=minor
  else
    BUMP=patch
  fi
fi

case "$BUMP" in
  major | minor | patch) ;;
  *)
    echo "❌ Cannot bump \"$BUMP\". Use major, minor or patch."
    exit 1
    ;;
esac

sign_as_author() {
  KEY_FILE=$(mktemp)
  trap 'rm -f "$KEY_FILE"' EXIT
  printf '%s\n' "$SIGNING_KEY" > "$KEY_FILE"
  chmod 600 "$KEY_FILE"
  if ! PUBLIC_KEY=$(ssh-keygen -y -P '' -f "$KEY_FILE" 2>/dev/null); then
    echo "::warning::The signing key is not an SSH private key without a passphrase, so the commit is not signed."
    return
  fi
  AUTHOR_KEYS=$(gh api --paginate "/users/${AUTHOR}/ssh_signing_keys" --jq '.[].key' 2>/dev/null \
    | awk '{ print $1 " " $2 }') || AUTHOR_KEYS=''
  if ! grep -qxF "$(awk '{ print $1 " " $2 }' <<<"$PUBLIC_KEY")" <<<"$AUTHOR_KEYS"; then
    echo "The signing key is not one of ${AUTHOR}'s signing keys, so ${APP_SLUG}[bot] commits without a signature."
    return
  fi
  export GIT_COMMITTER_NAME="$GIT_AUTHOR_NAME"
  export GIT_COMMITTER_EMAIL="$GIT_AUTHOR_EMAIL"
  local count=${GIT_CONFIG_COUNT:-0} key value
  for setting in gpg.format=ssh "user.signingkey=$KEY_FILE" commit.gpgsign=true; do
    key=${setting%%=*}
    value=${setting#*=}
    export "GIT_CONFIG_KEY_$count=$key" "GIT_CONFIG_VALUE_$count=$value"
    count=$((count + 1))
  done
  export GIT_CONFIG_COUNT=$count
}

IDENTIFIED=false
identify() {
  if [ "$IDENTIFIED" = false ]; then
    USER_ID=$(gh api "/users/${APP_SLUG}[bot]" --jq '.id')
    git config user.name "${APP_SLUG}[bot]"
    git config user.email "${USER_ID}+${APP_SLUG}[bot]@users.noreply.github.com"
    if [ -n "$AUTHOR" ]; then
      case "$AUTHOR" in
        app/*) AUTHOR="${AUTHOR#app/}[bot]" ;;
      esac
      if ACCOUNT=$(gh api "/users/${AUTHOR}" --jq '"\(.id)\t\(.name // .login)"' 2>/dev/null); then
        IFS=$'\t' read -r AUTHOR_ID AUTHOR_NAME <<<"$ACCOUNT"
        export GIT_AUTHOR_NAME="$AUTHOR_NAME"
        export GIT_AUTHOR_EMAIL="${AUTHOR_ID}+${AUTHOR}@users.noreply.github.com"
        if [ -n "$SIGNING_KEY" ]; then
          sign_as_author
        fi
      else
        echo "::warning::No GitHub account \"$AUTHOR\" was found, so ${APP_SLUG}[bot] authors the commit."
      fi
    fi
    IDENTIFIED=true
  fi
}

START=$(git rev-parse HEAD)
MERGED=false

if [ "$UPDATE_BRANCH" = true ]; then
  if [ "$(git rev-parse --is-shallow-repository)" = true ]; then
    git fetch --quiet --unshallow origin
  fi
  git fetch --quiet origin "$BASE_REF"
  BASE=$(git rev-parse FETCH_HEAD)

  if ! git merge-base --is-ancestor "$BASE" HEAD; then
    FORK_VERSION=$(git show "$(git merge-base HEAD "$BASE")":./package.json | jq -r '.version')
    identify
    if [ "$(jq -r '.version' package.json)" != "$FORK_VERSION" ]; then
      npm version "$FORK_VERSION" --no-git-tag-version --ignore-scripts --allow-same-version > /dev/null
      git commit --quiet -am "Set the version back to $FORK_VERSION to merge $BASE_REF [dependabot skip]"
    fi
    if ! git merge --quiet --no-edit -m "Merge $BASE_REF into the pull request [dependabot skip]" "$BASE"; then
      CONFLICTS=$(git diff --name-only --diff-filter=U | paste -sd ',' - | sed 's/,/, /g')
      git merge --abort
      echo "::warning::$BASE_REF does not merge cleanly into the pull request: $CONFLICTS conflict. Merge it by hand; the version follows on the next push."
      exit 0
    fi
    MERGED=true
  fi
else
  git fetch --quiet --depth=1 origin "$BASE_REF"
  BASE=$(git rev-parse FETCH_HEAD)
fi

NEXT_VERSION=$(git show "$BASE":./package.json | jq -r '.version' | awk -F. -v OFS=. -v bump="$BUMP" '
  bump == "major" { $1 += 1; $2 = 0; $3 = 0 }
  bump == "minor" { $2 += 1; $3 = 0 }
  bump == "patch" { $3 += 1 }
  { print }
')

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  echo "version=$NEXT_VERSION" >> "$GITHUB_OUTPUT"
fi

if [ "$(jq -r '.version' package.json)" != "$NEXT_VERSION" ]; then
  identify
  npm version "$NEXT_VERSION" --no-git-tag-version --ignore-scripts > /dev/null
  git commit --quiet -am "Bump the version to $NEXT_VERSION [dependabot skip]"
fi

if [ "$(git rev-parse HEAD)" = "$START" ]; then
  echo "✅ The version is already $NEXT_VERSION."
  exit 0
fi

git push --quiet

if [ "$MERGED" = true ]; then
  echo "✅ Merged $BASE_REF and set the version to $NEXT_VERSION."
else
  echo "✅ Bumped the version to $NEXT_VERSION."
fi
