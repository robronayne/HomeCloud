#!/bin/bash
# Tests bin/next-version in a small repository of its own. Needs only git
set -euo pipefail
SCRIPT=$(cd "$(dirname "$0")/../bin" && pwd)/next-version
FOLDER=$(mktemp -d)
trap 'rm -rf "$FOLDER"' EXIT
cd "$FOLDER"
export GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com
FAILED=0

commit() {  # file, message
  mkdir -p "$(dirname "$1")"
  echo "$RANDOM$RANDOM" >> "$1"
  git add -A
  git commit -q -m "$2"
}
expect() {  # what, version
  local found
  found=$(bash "$SCRIPT")
  if [[ $found == "$2" ]]; then echo "ok      $1"; else echo "FAILED  $1: expected \"$2\", found \"$found\""; FAILED=1; fi
}

git init -q -b main .
mkdir -p cluster/helm/handrail
echo 'appVersion: "0.1.0"' > cluster/helm/handrail/Chart.yaml
commit cluster/handrail/app/a.rb "feat(handrail): add it"
expect "nothing new since the chart got its version" ""
commit cluster/handrail/app/a.rb "fix(handrail): repair it"
expect "the first release starts at the version in the chart" 0.1.1
commit cluster/handrail/app/a.rb "feat(handrail): add more"
commit cluster/handrail/app/a.rb "fix(handrail): repair that"
expect "one feature among fixes" 0.2.0
git tag handrail-v0.2.0
expect "the same commit again" 0.2.0
[[ $(bash "$SCRIPT" notes | wc -l) -eq 3 ]] || { echo "FAILED  the notes have every commit since the last release"; FAILED=1; }
commit cluster/handrail/README.md "feat(handrail): explain it"
commit cluster/handrail/test/a_test.rb "test(handrail): test it"
commit cluster/other "feat!: change something else"
expect "nothing that is in the image" ""
commit cluster/handrail/Gemfile.lock "Update rails"
expect "a commit without a type" 0.2.1
git tag handrail-v0.2.1
for number in 9 10; do
  commit cluster/handrail/app/a.rb "fix: again"
  git tag "handrail-v0.$number.0"
done
git tag other-v7.0.0
commit cluster/handrail/app/a.rb "fix: again"
expect "10 is more than 9, and other tags do not count" 0.10.1
git checkout -q -b branch
commit cluster/handrail/app/b.rb "feat(handrail): add something on a branch"
git checkout -q main
commit cluster/other "chore: go on"
git merge -q --no-ff -m "Merge a branch" branch
expect "a feature that was merged" 0.11.0
commit cluster/handrail/app/a.rb "refactor(handrail)!: remove something"
expect "an exclamation mark" 1.0.0
git reset -q --hard HEAD^
commit cluster/handrail/app/a.rb "$(printf 'fix(handrail): rename it\n\nBREAKING CHANGE: the old name is gone')"
expect "a breaking change in the text" 1.0.0
git checkout -q --detach HEAD
commit cluster/handrail/app/a.rb "fix: newer"
git tag handrail-v1.0.0
git checkout -q main
expect "a newer commit was released first" ""
exit "$FAILED"
