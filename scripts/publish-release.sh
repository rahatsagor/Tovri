#!/bin/bash
# Only called after CI, signing, packaging, verification and attestation.
set -euo pipefail

[[ "$GITHUB_REF" == refs/heads/main && "$GITHUB_EVENT_NAME" == workflow_dispatch ]]
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$GITHUB_SHA" =~ ^[0-9a-f]{40}$ ]]
tag="v$VERSION"
repo="repos/$GITHUB_REPOSITORY"
assets=("Tovri-$VERSION.zip" "Tovri-$VERSION.dmg" Tovri.dmg appcast.xml SHA256SUMS)

check_target() {
    local head tags
    head="$(gh api "$repo/git/ref/heads/main" --jq .object.sha)"
    tags="$(gh api "$repo/git/matching-refs/tags/$tag" --jq '.[].ref')"
    if [[ "$head" != "$GITHUB_SHA" ]]; then
        echo "::error::main changed. Start a new Release run for the current commit."
        exit 1
    fi
    if grep -Fxq "refs/tags/$tag" <<<"$tags"; then
        echo "::error::$tag already exists. Refusing to reuse a tag."
        exit 1
    fi
}

check_target
cd dist
shasum -a 256 -c SHA256SUMS
expected="$(shasum -a 256 "${assets[@]}" | LC_ALL=C sort)"
# A failed upload can leave a draft. Resume it by ID, even if the fix
# changed the target SHA. Never edit a published release.
draft="$(gh api --paginate "$repo/releases?per_page=100" |
    jq -sr --arg tag "$tag" '[.[][] | select(.tag_name == $tag)] |
        if length == 0 then empty
        elif length == 1 and .[0].draft then .[0].id
        else error("Release already published or ambiguous") end')"
if [[ -z "$draft" ]]; then
    draft="$(gh api "$repo/releases" -f tag_name="$tag" -f target_commitish="$GITHUB_SHA" \
        -F draft=true -f name="Tovri $VERSION" --jq .id)"
fi
[[ "$draft" =~ ^[0-9]+$ ]]
gh release upload "$tag" --clobber "${assets[@]}"
actual="$(gh api "$repo/releases/$draft" |
    jq -er --arg tag "$tag" 'select(.draft and .tag_name == $tag) | .assets[] |
        select(.state == "uploaded") | ((.digest | ltrimstr("sha256:")) + "  " + .name)' |
    LC_ALL=C sort)"
if [[ "$actual" != "$expected" ]]; then
    echo "::error::Draft uploads do not match the verified release files"
    exit 1
fi

# GitHub creates the missing tag when publishing the draft. Pin it to the
# commit that passed validation, even if main advances during this request.
check_target
gh api --method PATCH "$repo/releases/$draft" -f target_commitish="$GITHUB_SHA" \
    -f name="Tovri $VERSION" -F "body=@$RUNNER_TEMP/notes.md" \
    -F draft=false -f make_latest=true --jq .html_url
