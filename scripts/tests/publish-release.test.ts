import { afterEach, beforeEach, expect, test } from 'bun:test'
import { spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'

const root = resolve(import.meta.dir, '../..')
const sha = 'a'.repeat(40)
let dir: string

beforeEach(() => {
  dir = mkdtempSync(join(tmpdir(), 'tovri-publish-'))
  mkdirSync(join(dir, 'dist'))
  const assets: { name: string; digest: string; state: string }[] = []
  function asset(name: string, data: string) {
    writeFileSync(join(dir, 'dist', name), data)
    const digest = 'sha256:' + createHash('sha256').update(data).digest('hex')
    assets.push({ name, digest, state: 'uploaded' })
  }
  for (const name of ['Tovri-1.2.3.zip', 'Tovri-1.2.3.dmg', 'Tovri.dmg', 'appcast.xml']) asset(name, name)
  asset('SHA256SUMS', assets.map(a => a.digest.slice(7) + '  ' + a.name + '\n').join(''))
  writeFileSync(join(dir, 'draft.json'), JSON.stringify({ tag_name: 'v1.2.3', draft: true, assets }))
  writeFileSync(join(dir, 'gh'), `#!/bin/bash
set -eu
echo "$*" >> "$RUNNER_TEMP/calls"
case "$*" in
  *git/ref/heads/main*)
    if [[ "$CASE" == moved && -f "$RUNNER_TEMP/uploaded" ]]; then echo newer; else echo "$GITHUB_SHA"; fi ;;
  *git/matching-refs*)
    if [[ "$CASE" == tagged ]]; then echo refs/tags/v1.2.3; else echo refs/tags/v1.2.30; fi ;;
  *--paginate*)
    case "$CASE" in
      retry) echo '[{"id":42,"tag_name":"v1.2.3","draft":true}]' ;;
      published) echo '[{"id":42,"tag_name":"v1.2.3","draft":false}]' ;;
      unavailable) exit 1 ;;
      *) echo '[]' ;;
    esac ;;
  *draft=true*) echo 42 ;;
  "release upload "*)
    [[ "$CASE" != interrupted ]] || exit 1
    touch "$RUNNER_TEMP/uploaded" ;;
  *"PATCH "*) echo published ;;
  *releases/42)
    if [[ "$CASE" == corrupt ]]; then
      jq '.assets[0].digest = "sha256:bad"' "$RUNNER_TEMP/draft.json"
    else
      cat "$RUNNER_TEMP/draft.json"
    fi ;;
  *) exit 2 ;;
esac
`, { mode: 0o755 })
})

afterEach(() => rmSync(dir, { recursive: true, force: true }))

function run(scenario: string) {
  const result = spawnSync('bash', [join(root, 'scripts/publish-release.sh')], {
    cwd: dir, encoding: 'utf8',
    env: {
      PATH: dir + ':' + process.env.PATH, RUNNER_TEMP: dir, CASE: scenario,
      GITHUB_REF: 'refs/heads/main', GITHUB_SHA: sha, VERSION: '1.2.3',
      GITHUB_EVENT_NAME: 'workflow_dispatch', GITHUB_REPOSITORY: 'test/example',
    },
  })
  return { result, calls: readFileSync(join(dir, 'calls'), 'utf8') }
}

for (const scenario of ['tagged', 'published', 'unavailable', 'interrupted', 'corrupt', 'moved']) {
  test('no publication when ' + scenario, () => {
    const { result, calls } = run(scenario)
    expect(result.status).not.toBe(0)
    expect(calls).not.toContain('PATCH')
    if (['tagged', 'published', 'unavailable'].includes(scenario)) expect(calls).not.toContain('release upload')
  })
}

for (const scenario of ['new', 'retry']) {
  test(scenario + ' publication pins the checked SHA after upload', () => {
    const { result, calls } = run(scenario)
    expect(result.status, result.stderr).toBe(0)
    expect(calls.includes('draft=true')).toBe(scenario === 'new')
    expect(calls).toContain('release upload v1.2.3')
    const last = calls.trim().split('\n').at(-1)!
    expect(last).toContain('PATCH repos/test/example/releases/42')
    expect(last).toContain('target_commitish=' + sha)
    expect(last).toContain('draft=false')
  })
}

test('only a manual release can publish, after CI and signed package verification', () => {
  const workflow = readFileSync(join(root, '.github/workflows/release.yml'), 'utf8')
  expect(workflow).toContain('workflow_dispatch:')
  expect(workflow).not.toContain('  push:')
  expect(workflow).toContain('needs: checks')
  expect(workflow).toContain('uses: ./.github/workflows/ci.yml')
  expect(workflow).toContain('default: false')
  const publish = workflow.indexOf('run: bash scripts/publish-release.sh')
  expect(publish).toBeGreaterThan(0)
  for (const gate of ['Check the app', 'Package', 'Appcast', 'Verify release files', 'Prepare and check Homebrew cask', 'Attest build provenance', 'if: inputs.publish']) {
    expect(workflow.slice(0, publish)).toContain(gate)
  }
  expect(workflow.slice(publish)).toContain('if: inputs.publish && env.HAS_TAP_TOKEN')
})
