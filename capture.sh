#!/usr/bin/env bash
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$PROJECT_DIR"
: "${RUNTIME_DIR:?RUNTIME_DIR must point to the OMGithub runtime}"
: "${CAPTURE_URL:?Set CAPTURE_URL to the exact preview URL}"
: "${CAPTURE_DIR:?Set CAPTURE_DIR to the evidence directory}"

run() {
  printf '+ '
  printf '%q ' "$@"
  printf '\n'
  /usr/bin/time -p "$@"
}

run mkdir -p "$CAPTURE_DIR"
if [[ -z "${DISPLAY:-}" && -s "$HOME/.local/share/omgithub-playwright/display" ]]; then
  DISPLAY=":$(<"$HOME/.local/share/omgithub-playwright/display")"
  export DISPLAY
fi
run node --input-type=module - <<'NODE'
import { createRequire } from 'node:module'
import { mkdirSync, readFileSync } from 'node:fs'
import { join } from 'node:path'

const runtime = join(process.env.HOME, '.local/share/omgithub-playwright')
const require = createRequire(join(runtime, 'package.json'))
const { chromium } = require('playwright')
const config = JSON.parse(readFileSync(join(runtime, process.platform === 'darwin' ? 'metal.json' : 'linux.json'), 'utf8'))
const url = process.env.CAPTURE_URL
const output = process.env.CAPTURE_DIR
mkdirSync(output, { recursive: true })
if (!/^https?:\/\//.test(url)) throw new Error('CAPTURE_URL must be an absolute HTTP(S) URL.')

let browser
let exitCode = 1
try {
  try {
    browser = await chromium.launch({ ...config.browser.launchOptions, timeout: 30000 })
  } catch (error) {
    console.error(`Browser infrastructure failure: ${error.message}`)
    exitCode = 75
    throw error
  }
  for (const [name, width, height] of [['desktop', 1440, 900], ['mobile', 390, 844]]) {
    const page = await browser.newPage({ viewport: { width, height }, deviceScaleFactor: 1, isMobile: name === 'mobile', hasTouch: name === 'mobile' })
    page.setDefaultTimeout(30000)
    const pageErrors = []
    page.on('pageerror', error => pageErrors.push(error.message))
    let response
    try {
      response = await page.goto(url, { waitUntil: 'load', timeout: 45000 })
    } catch (error) {
      console.error(`Navigation/browser infrastructure failure (${name}): ${error.message}`)
      exitCode = 75
      throw error
    }
    if (!response?.ok()) {
      const status = response?.status()
      if (!status || status === 408 || status === 429 || status >= 500) exitCode = 75
      throw new Error(`Preview returned HTTP ${status ?? 'no response'} for ${name}.`)
    }
    await page.locator('main.stage[data-game-ready="true"]').waitFor({ state: 'visible', timeout: 10000 })
    await page.evaluate(() => document.fonts.ready)
    await page.waitForFunction(() => {
      const canvas = document.querySelector('#sea')
      if (!canvas || canvas.width < 2 || canvas.height < 2) return false
      const ctx = canvas.getContext('2d')
      if (!ctx) return false
      const pixels = ctx.getImageData(0, 0, canvas.width, canvas.height).data
      let variation = 0
      for (let i = 0; i < pixels.length; i += Math.max(4, Math.floor(pixels.length / 4096 / 4) * 4)) {
        if (pixels[i] > 15 || pixels[i + 1] > 20 || pixels[i + 2] > 25) variation++
        if (variation > 8) return true
      }
      return false
    }, { timeout: 10000 })
    await page.waitForTimeout(1200)
    if (pageErrors.length) throw new Error(`Page runtime error (${name}): ${pageErrors.join('; ')}`)
    const target = join(output, `final-${name}.png`)
    await page.screenshot({ path: target, fullPage: true, animations: 'disabled', timeout: 30000 })
    console.log(`Captured ${name} ${width}x${height}: ${target}`)
    await page.close()
  }
  exitCode = 0
} catch (error) {
  console.error(error)
} finally {
  if (browser) {
    try { await browser.close() }
    catch (error) { console.error(`Could not close capture browser: ${error.message}`); if (!exitCode) exitCode = 75 }
  }
}
process.exitCode = exitCode
NODE
