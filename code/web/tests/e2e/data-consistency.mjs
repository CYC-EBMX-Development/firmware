#!/usr/bin/env node
// End-to-end data-consistency test for the firmware management platform.
//
// This script is intentionally framework-free (plain Node, no Vitest) so it can
// drive the real Go backend against a disposable sandbox copy of test/cyc and
// assert on the *on-disk* artifacts that the production App ultimately reads:
//   - firmware.json stays valid JSON
//   - each entry's md5 equals the actual .bin md5
//   - firmware.md5 equals md5(firmware.json bytes) with NO trailing newline
//   - updateInfoFile round-trips (multilingual + "## " sub-headings)
//   - cascade delete removes the entry's exclusive files but preserves shared ones
//
// Usage: node web/tests/e2e/data-consistency.mjs
// Exits non-zero on any failed assertion.

import { spawn, spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { mkdtempSync, rmSync, mkdirSync, readFileSync, existsSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const __dirname = path.dirname(fileURLToPath(import.meta.url))
// From code/web/tests/e2e/ up to the repo root (four levels), then into the
// backend at code/server.
const REPO_ROOT = path.resolve(__dirname, '..', '..', '..', '..')
const SERVER_DIR = path.join(REPO_ROOT, 'code', 'server')
const PORT = Number(process.env.E2E_PORT || 8199)
const BASE = `http://127.0.0.1:${PORT}`
const USER = 'admin'
const PASS = 'admin'

let passed = 0
let failed = 0
const failures = []

function ok(name, cond, detail) {
  if (cond) {
    passed++
    console.log(`  \u2713 ${name}`)
  } else {
    failed++
    failures.push(name + (detail ? ` — ${detail}` : ''))
    console.log(`  \u2717 ${name}${detail ? ` — ${detail}` : ''}`)
  }
}

function md5Hex(buf) {
  return createHash('md5').update(buf).digest('hex')
}

function sleep(ms) {
  return new Promise((r) => setTimeout(r, ms))
}

let token = ''
async function api(method, urlPath, { body, form } = {}) {
  const headers = {}
  if (token) headers['Authorization'] = `Bearer ${token}`
  let payload
  if (form) {
    payload = form
  } else if (body !== undefined) {
    headers['Content-Type'] = 'application/json'
    payload = JSON.stringify(body)
  }
  const res = await fetch(`${BASE}${urlPath}`, { method, headers, body: payload })
  let json = null
  try {
    json = await res.json()
  } catch {
    /* non-JSON */
  }
  return { status: res.status, json }
}

async function waitForServer(timeoutMs = 15000) {
  const start = Date.now()
  while (Date.now() - start < timeoutMs) {
    try {
      const res = await fetch(`${BASE}/api/login`, { method: 'POST', body: '{}' })
      if (res.status) return true
    } catch {
      /* not up yet */
    }
    await sleep(200)
  }
  return false
}

function buildServer() {
  const out = path.join(tmpdir(), `fw-e2e-server-${process.pid}`)
  // CGO_ENABLED=0 avoids the local dyld "missing LC_UUID" crash on this machine.
  const r = spawnSync('go', ['build', '-o', out, '.'], {
    cwd: SERVER_DIR,
    env: { ...process.env, CGO_ENABLED: '0' },
    encoding: 'utf8',
  })
  if (r.status !== 0) {
    throw new Error(`go build failed:\n${r.stderr || r.stdout}`)
  }
  return out
}

async function main() {
  const sandbox = mkdtempSync(path.join(tmpdir(), 'fw-e2e-'))
  const targetDir = path.join(sandbox, 'test', 'cyc')
  mkdirSync(targetDir, { recursive: true })

  // Seed a self-contained, consistent fixture so the e2e no longer depends on
  // a checked-in test/cyc directory (removed from the dev branch).
  const seedBin = Buffer.from('SEED-FIRMWARE-PAYLOAD')
  const seedMd5 = md5Hex(seedBin)
  writeFileSync(path.join(targetDir, 'seed.bin'), seedBin)
  const seedJson =
    '{\n  "SEED-DEV": {\n    "Normal": {\n' +
    '      "latest": "20240101",\n' +
    '      "url": "seed.bin",\n' +
    `      "md5": "${seedMd5}"\n` +
    '    }\n  }\n}'
  writeFileSync(path.join(targetDir, 'firmware.json'), seedJson)
  writeFileSync(path.join(targetDir, 'firmware.md5'), md5Hex(Buffer.from(seedJson)))

  runInSandbox(sandbox, ['init', '-b', 'main'])
  runInSandbox(sandbox, ['add', 'test/cyc'])
  runInSandbox(sandbox, [
    '-c',
    'user.name=e2e',
    '-c',
    'user.email=e2e@cyc.local',
    'commit',
    '-m',
    'seed e2e firmware data',
  ])

  const fwJsonPath = path.join(targetDir, 'firmware.json')
  const fwMd5Path = path.join(targetDir, 'firmware.md5')

  const bin = buildServer()
  const child = spawn(bin, [], {
    cwd: SERVER_DIR,
    env: {
      ...process.env,
      FW_ADDR: `:${PORT}`,
      FW_REPO_ROOT: sandbox,
      FW_PUBLISH_WORKTREE: sandbox,
      FW_TARGET_DIR: 'test/cyc',
      FW_USERNAME: USER,
      FW_PASSWORD: PASS,
      FW_GIT_TOKEN: 'e2e-token',
      FW_DEFAULT_BRANCH: 'main',
    },
    stdio: ['ignore', 'pipe', 'pipe'],
  })
  let serverLog = ''
  child.stdout.on('data', (d) => (serverLog += d))
  child.stderr.on('data', (d) => (serverLog += d))

  const cleanup = () => {
    try {
      child.kill('SIGKILL')
    } catch {
      /* already dead */
    }
    rmSync(sandbox, { recursive: true, force: true })
    rmSync(bin, { force: true })
  }

  try {
    const up = await waitForServer()
    if (!up) throw new Error(`server did not start:\n${serverLog}`)

    console.log('\n[e2e-login] authentication')
    let r = await api('POST', '/api/login', { body: { username: USER, password: 'wrong' } })
    ok('rejects wrong credentials with 401', r.status === 401, `got ${r.status}`)
    r = await api('POST', '/api/login', { body: { username: USER, password: PASS } })
    ok('accepts correct credentials', r.status === 200 && r.json?.code === 0, `got ${r.status}`)
    ok('returns a token', !!r.json?.data?.token)
    token = r.json?.data?.token || ''

    console.log('\n[e2e-get-firmware] read metadata; on-disk order preserved on write')
    r = await api('GET', '/api/firmware')
    const fwMap = r.json?.data?.firmware
    ok('GET firmware succeeds', r.status === 200 && !!fwMap)
    const apiDevices = Object.keys(fwMap || {}).sort()
    const diskDevicesBefore = Object.keys(JSON.parse(readFileSync(fwJsonPath, 'utf8')))
    ok(
      'API returns the same device set as firmware.json',
      JSON.stringify(apiDevices) === JSON.stringify([...diskDevicesBefore].sort()),
      `api=${apiDevices.length} disk=${diskDevicesBefore.length}`,
    )

    console.log('\n[e2e-upload-md5] upload .bin returns correct md5/url')
    const binBytes = Buffer.from('E2E-FIRMWARE-PAYLOAD-' + Date.now())
    const expectedBinMd5 = md5Hex(binBytes)
    const binName = `e2e-test-${process.pid}.bin`
    const fd = new FormData()
    fd.append('file', new Blob([binBytes]), binName)
    r = await api('POST', '/api/firmware/upload', { form: fd })
    ok('upload succeeds', r.status === 200 && r.json?.code === 0, `got ${r.status}`)
    ok('returned url is the .bin filename', r.json?.data?.url === binName)
    ok('returned md5 equals actual file md5', r.json?.data?.md5 === expectedBinMd5)
    const uploadedMd5 = r.json?.data?.md5 || ''
    const onDiskBin = path.join(targetDir, binName)
    ok('uploaded .bin exists on disk', existsSync(onDiskBin))
    ok(
      'on-disk .bin md5 matches reported md5',
      existsSync(onDiskBin) && md5Hex(readFileSync(onDiskBin)) === uploadedMd5,
    )

    console.log('\n[e2e-invalid-md5-reject] bad md5 rejected (400)')
    r = await api('PUT', '/api/firmware/entry', {
      body: {
        device: 'E2E-DEV',
        variant: 'Normal',
        entry: { latest: '20240101', url: binName, md5: 'NOT-A-VALID-MD5' },
      },
    })
    ok('invalid md5 rejected with 400', r.status === 400, `got ${r.status}`)

    console.log('\n[e2e-upsert-md5sync] write entry; firmware.json valid & firmware.md5 synced')
    const uiFile = `e2e-test-${process.pid}.json`
    r = await api('PUT', '/api/firmware/entry', {
      body: {
        device: 'E2E-DEV',
        variant: 'Normal',
        entry: { latest: '20240101', url: binName, md5: uploadedMd5, updateInfoFile: uiFile },
      },
    })
    ok('upsert succeeds', r.status === 200 && r.json?.code === 0, `got ${r.status}`)

    let fwRaw = readFileSync(fwJsonPath)
    let fwDoc
    let jsonValid = true
    try {
      fwDoc = JSON.parse(fwRaw.toString('utf8'))
    } catch {
      jsonValid = false
    }
    ok('firmware.json is valid JSON', jsonValid)
    ok('new entry present with correct md5', fwDoc?.['E2E-DEV']?.Normal?.md5 === uploadedMd5)

    let md5File = readFileSync(fwMd5Path, 'utf8')
    ok('firmware.md5 equals md5(firmware.json bytes)', md5File === md5Hex(fwRaw), `file=${md5File}`)
    ok('firmware.md5 has no trailing newline', !/\n$/.test(md5File))

    // On-disk order is the production contract (App reads firmware.json from
    // GitHub). Existing devices keep their relative order; the new device is
    // appended — so git diffs stay minimal.
    const diskDevicesAfter = Object.keys(JSON.parse(fwRaw.toString('utf8')))
    const existingSubsequence = diskDevicesAfter.filter((d) => diskDevicesBefore.includes(d))
    ok(
      'existing device order preserved on disk after upsert',
      JSON.stringify(existingSubsequence) === JSON.stringify(diskDevicesBefore),
    )
    ok('newly added device appended at end', diskDevicesAfter[diskDevicesAfter.length - 1] === 'E2E-DEV')

    console.log('\n[e2e-updateinfo-roundtrip] multilingual + "## " content round-trips')
    const content = {
      version: { en_US: '1.2.3', zh_CN: '1.2.3' },
      date: { en_US: '20240101', zh_CN: '20240101' },
      title: { en_US: 'Release', zh_CN: '发布说明' },
      content: {
        en_US: 'Intro line\n## New Features\n- thing one\n- thing two',
        zh_CN: '介绍\n## 新功能\n- 功能一',
      },
    }
    r = await api('PUT', '/api/updateinfo', { body: { file: uiFile, content } })
    ok('putUpdateInfo succeeds', r.status === 200 && r.json?.code === 0, `got ${r.status}`)

    r = await api('GET', `/api/updateinfo?file=${encodeURIComponent(uiFile)}`)
    ok('getUpdateInfo succeeds', r.status === 200 && r.json?.code === 0)
    const got = r.json?.data?.content
    ok(
      'multilingual content round-trips intact',
      got?.title?.zh_CN === '发布说明' &&
        got?.content?.en_US === content.content.en_US &&
        got?.content?.zh_CN === content.content.zh_CN,
    )
    const uiOnDisk = path.join(targetDir, uiFile)
    let uiValid = true
    try {
      JSON.parse(readFileSync(uiOnDisk, 'utf8'))
    } catch {
      uiValid = false
    }
    ok('updateInfoFile is valid JSON on disk', existsSync(uiOnDisk) && uiValid)
    const diskUi = JSON.parse(readFileSync(uiOnDisk, 'utf8'))
    ok(
      'required languages (en_US, zh_CN) present on disk',
      !!diskUi?.title?.en_US && !!diskUi?.title?.zh_CN,
    )

    console.log('\n[e2e-validate-consistency] /api/validate health check is clean')
    r = await api('POST', '/api/validate')
    ok('validate succeeds', r.status === 200 && r.json?.code === 0)
    ok('firmware data reported publishable', r.json?.data?.ok === true)

    console.log('\n[e2e-delete-cascade] cascade delete removes exclusive files, keeps shared')
    // Add a second entry that SHARES the same .bin to prove shared-file protection.
    r = await api('PUT', '/api/firmware/entry', {
      body: {
        device: 'E2E-SHARED',
        variant: 'Normal',
        entry: { latest: '20240101', url: binName, md5: uploadedMd5 },
      },
    })
    ok('shared-bin sibling entry created', r.status === 200)

    r = await api('DELETE', '/api/firmware/entry', {
      body: { device: 'E2E-DEV', variant: 'Normal' },
    })
    ok('delete succeeds', r.status === 200 && r.json?.code === 0, `got ${r.status}`)
    const deletedFiles = r.json?.data?.deletedFiles || []
    ok(
      'updateInfoFile deleted (exclusive to entry)',
      deletedFiles.includes(uiFile) && !existsSync(uiOnDisk),
      JSON.stringify(deletedFiles),
    )
    ok(
      'shared .bin preserved (still referenced by sibling)',
      !deletedFiles.includes(binName) && existsSync(onDiskBin),
    )

    // Now delete the sibling — .bin should finally be removed.
    r = await api('DELETE', '/api/firmware/entry', {
      body: { device: 'E2E-SHARED', variant: 'Normal' },
    })
    const deletedFiles2 = r.json?.data?.deletedFiles || []
    ok(
      'deleting last referrer removes the .bin',
      deletedFiles2.includes(binName) && !existsSync(onDiskBin),
      JSON.stringify(deletedFiles2),
    )

    // Final consistency re-check after all mutations.
    fwRaw = readFileSync(fwJsonPath)
    md5File = readFileSync(fwMd5Path, 'utf8')
    ok('firmware.md5 still synced after deletes', md5File === md5Hex(fwRaw))
    ok('E2E entries fully removed from firmware.json', !/E2E-DEV|E2E-SHARED/.test(fwRaw.toString()))

    console.log('\n[e2e-publish] publish blocked when firmware.md5 is out of sync')
    // Corrupt firmware.md5 on disk so it no longer matches firmware.json. The
    // publish guard must intercept this BEFORE any git operation (409), which
    // protects production from shipping an inconsistent md5. (A real push is not
    // exercised here — that needs a remote + credentials.)
    writeFileSync(fwMd5Path, 'deadbeefdeadbeefdeadbeefdeadbeef')
    r = await api('POST', '/api/publish', { body: { message: 'e2e' } })
    ok('out-of-sync md5 blocks publish with 409', r.status === 409, `got ${r.status}`)
    // Restore so validate stays clean if anything reads it afterwards.
    writeFileSync(fwMd5Path, md5Hex(fwRaw))
  } finally {
    cleanup()
  }

  console.log(`\n${'='.repeat(48)}`)
  console.log(`e2e data-consistency: ${passed} passed, ${failed} failed`)
  if (failed > 0) {
    console.log('FAILURES:')
    for (const f of failures) console.log(`  - ${f}`)
    process.exit(1)
  }
  console.log('ALL E2E CHECKS PASSED')
}

main().catch((err) => {
  console.error('FATAL:', err.message)
  process.exit(1)
})

function runInSandbox(cwd, args) {
  const r = spawnSync('git', args, {
    cwd,
    env: {
      ...process.env,
      GIT_AUTHOR_NAME: 'e2e',
      GIT_AUTHOR_EMAIL: 'e2e@cyc.local',
      GIT_COMMITTER_NAME: 'e2e',
      GIT_COMMITTER_EMAIL: 'e2e@cyc.local',
    },
    encoding: 'utf8',
  })
  if (r.status !== 0) {
    throw new Error(`git ${args.join(' ')} failed:\n${r.stderr || r.stdout}`)
  }
}
