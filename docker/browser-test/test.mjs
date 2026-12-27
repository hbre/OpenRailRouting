// Tests that the web frontends work and do not request anything from other hosts.
// Requires Google Chrome. Usage: node test.mjs URL
//
// Without a background map: requests to other hosts and violations of the Content-Security-Policy,
// which are attempts of such requests, are errors.
// With --basemap ORIGIN: only this origin is allowed, and has to be requested.
import { chromium } from 'playwright-core'

const url = process.argv[2]
const basemap = process.argv[3] === '--basemap' ? process.argv[4] : null
const pixel = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==', 'base64')
let failed = false

const check = (ok, description, details = '') => {
    console.log(`${ok ? 'ok' : 'FAILED'}: ${description}${ok ? '' : ` ${details}`}`)
    failed ||= !ok
}

const browser = await chromium.launch({ channel: 'chrome' })

async function test(name, path, action) {
    const page = await browser.newPage({ viewport: { width: 1200, height: 800 } })
    const external = new Set()
    const errors = []
    const own = []
    page.on('pageerror', error => errors.push(error.message))
    page.on('console', message => {
        if (/Content Security Policy/i.test(message.text())) errors.push(message.text())
    })
    await page.route('**', route => {
        const requested = new URL(route.request().url())
        if (!requested.protocol.startsWith('http')) return route.continue()
        if (requested.origin === new URL(url).origin) {
            own.push(requested.pathname)
            return route.continue()
        }
        external.add(requested.origin)
        return route.fulfill({ contentType: 'image/png', body: pixel, headers: { 'access-control-allow-origin': '*' } })
    })
    await page.goto(url + path)
    await action(page, own)
    // Allow the map to load all resources
    await page.waitForTimeout(3000)
    check(errors.length === 0, `${name}: no errors`, errors.join('\n'))
    const expected = basemap ? [basemap] : []
    check(
        JSON.stringify([...external]) === JSON.stringify(expected),
        `${name}: external requests: ${expected.join() || 'none'}`,
        [...external].join(),
    )
    if (process.env.SCREENSHOT_DIR) await page.screenshot({ path: `${process.env.SCREENSHOT_DIR}/${name}.png` })
    await page.close()
}

await test('maps', '/maps/?point=50.8513932,6.9088983&point=50.9419637,6.9600105&profile=any+track', async (page, own) => {
    await page.getByText(/^1\d([.,]\d+)? km$/).first().waitFor({ timeout: 15000 })
    check(true, 'maps: shows a route of this server')
    const profiles = await page.locator('select option').allTextContents()
    check(profiles.includes('any track'), 'maps: shows the profiles of this server', profiles.join())
    if (!basemap) {
        await page.waitForTimeout(1000)
        check(own.some(path => path.startsWith('/mvt/')), 'maps: shows the railways without a background map')
    }
})

await test('map-matching', '/map-matching/#osm.org/12/50.9/6.93', async page => {
    await page.locator('#vehicle option').first().waitFor({ state: 'attached', timeout: 15000 })
    check(true, 'map-matching: shows the profiles of this server')
    await page.setInputFiles('#files', new URL('../../files/cologne-train-test.gpx', import.meta.url).pathname)
    await page.locator('#vehicle').selectOption('all_tracks')
    await page.locator('#upload').click()
    await page.waitForFunction(() => /km/.test(document.getElementById('trackLength').innerText), null, { timeout: 20000 })
    check(true, 'map-matching: matches a track')
})

await browser.close()
process.exit(failed ? 1 : 0)
