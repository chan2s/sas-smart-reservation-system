import fs from 'node:fs'

const HOST = 'http://127.0.0.1:5173/'
const CDP = 'http://127.0.0.1:9222'
let id = 0

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms))

async function runPage({ name, width, height, disableWebgl = false, reducedMotion = false, screenshot, afterLoad, fullPage = false }) {
  const tab = await (await fetch(`${CDP}/json/new?about:blank`, { method: 'PUT' })).json()
  const ws = new WebSocket(tab.webSocketDebuggerUrl)
  const pending = new Map()
  const issues = []

  const send = (method, params = {}) =>
    new Promise((resolve) => {
      const message = { id: ++id, method, params }
      pending.set(message.id, resolve)
      ws.send(JSON.stringify(message))
    })

  await new Promise((resolve) => {
    ws.onopen = resolve
  })

  ws.onmessage = (event) => {
    const m = JSON.parse(event.data)
    if (m.id && pending.has(m.id)) {
      pending.get(m.id)(m)
      pending.delete(m.id)
    }
    if (m.method === 'Runtime.consoleAPICalled' && ['error', 'warning'].includes(m.params.type)) {
      issues.push(
        `${m.params.type}: ${m.params.args.map((a) => a.value ?? a.description ?? '').join(' ')}`,
      )
    }
    if (m.method === 'Runtime.exceptionThrown') {
      issues.push(`exception: ${m.params.exceptionDetails.text}`)
    }
    if (m.method === 'Log.entryAdded' && m.params.entry.level === 'error') {
      issues.push(`log: ${m.params.entry.text}`)
    }
  }

  await send('Page.enable')
  await send('Runtime.enable')
  await send('Log.enable')
  await send('Network.enable')
  await send('Emulation.setDeviceMetricsOverride', {
    width,
    height,
    deviceScaleFactor: 1,
    mobile: width < 600,
  })
  if (reducedMotion) {
    await send('Emulation.setEmulatedMedia', {
      features: [{ name: 'prefers-reduced-motion', value: 'reduce' }],
    })
  }
  if (disableWebgl) {
    await send('Page.addScriptToEvaluateOnNewDocument', {
      source: `(() => {
        const original = HTMLCanvasElement.prototype.getContext;
        HTMLCanvasElement.prototype.getContext = function (type, ...args) {
          if (type === 'webgl2') return null;
          return original.call(this, type, ...args);
        };
      })();`,
    })
  }

  const evaluate = async (expression) => {
    const r = await send('Runtime.evaluate', {
      expression,
      returnByValue: true,
      awaitPromise: true,
    })
    if (r.result?.exceptionDetails) {
      throw new Error(`page error: ${JSON.stringify(r.result.exceptionDetails.exception)}`)
    }
    return r.result.result.value
  }

  const waitFor = async (expression, timeout = 30000, interval = 100) => {
    const deadline = Date.now() + timeout
    for (;;) {
      if (await evaluate(expression)) return true
      if (Date.now() > deadline) return false
      await sleep(interval)
    }
  }

  await send('Page.navigate', { url: HOST })
  await waitFor(`Boolean(document.querySelector('.landing-hero h1')) && document.fonts.status === 'loaded'`)
  await sleep(2200)

  const snapshot = () =>
    evaluate(`(() => {
      const hero = document.querySelector('.landing-hero');
      const h1 = hero?.querySelector('h1');
      const heroStyle = hero ? getComputedStyle(hero) : null;
      const canvas = hero?.querySelector('.swarm-cursor-canvas');
      let gl = null;
      let glVersion = null;
      if (canvas) {
        try {
          gl = canvas.getContext('webgl2');
          glVersion = gl ? gl.getParameter(gl.VERSION) : null;
        } catch (error) {
          glVersion = String(error);
        }
      }
      const rect = (el) => {
        if (!el) return null;
        const b = el.getBoundingClientRect();
        return { x: Math.round(b.x), y: Math.round(b.y), w: Math.round(b.width), h: Math.round(b.height), right: Math.round(b.right), bottom: Math.round(b.bottom) };
      };
      const nav = document.querySelector('header nav');
      const heroLinks = hero ? [...hero.querySelectorAll('a')] : [];
      const lineSpan = h1?.querySelector('.landing-hero-line > span');
      return {
        title: document.title,
        hero: hero ? {
          ...rect(hero),
          backgroundImage: heroStyle.backgroundImage,
          backgroundSize: heroStyle.backgroundSize,
          backgroundPosition: heroStyle.backgroundPosition,
          borderRadius: heroStyle.borderRadius,
        } : null,
        heroBackgroundLoaded: performance.getEntriesByType('resource').filter((e) => e.name.includes('hero-contours')).map((e) => ({ name: e.name, duration: Math.round(e.duration), transferSize: e.transferSize })),
        heading: h1 ? {
          text: h1.textContent.replace(/\\s+/g, ' ').trim(),
          ...rect(h1),
          fontSize: getComputedStyle(h1).fontSize,
          color: getComputedStyle(h1).color,
          lineAnimation: lineSpan ? getComputedStyle(lineSpan).animationName : null,
          clipped: h1.scrollWidth > h1.clientWidth + 1,
        } : null,
        swarm: canvas ? {
          width: canvas.width,
          height: canvas.height,
          ...rect(canvas),
          pointerEvents: getComputedStyle(canvas).pointerEvents,
          hasWebgl2: Boolean(gl),
          glVersion,
        } : null,
        nav: nav ? {
          ...rect(nav),
          links: [...nav.querySelectorAll('a')].map((a) => ({ text: a.textContent.replace(/\\s+/g, ' ').trim(), href: a.getAttribute('href'), ...rect(a) })),
        } : null,
        heroCta: heroLinks.map((a) => ({ text: a.textContent.replace(/\\s+/g, ' ').trim(), href: a.getAttribute('href'), ...rect(a) })),
        sections: ['overview', 'facilities', 'equipment', 'process', 'about'].map((id) => ({ id, present: Boolean(document.getElementById(id)) })),
        menuButton: Boolean(document.querySelector('button[aria-label="Open menu"]')),
        menuDialogOpen: Boolean(document.querySelector('[role="dialog"][aria-label="Menu"]')),
        overflowX: document.documentElement.scrollWidth - document.documentElement.clientWidth,
        bodyOverflowX: document.body.scrollWidth - document.body.clientWidth,
        heroOverflowX: hero ? hero.scrollWidth - hero.clientWidth : null,
        bodyBackground: document.querySelector('.landing-page') ? getComputedStyle(document.querySelector('.landing-page')).backgroundColor : null,
        rootClass: document.querySelector('.landing-page')?.className ?? document.body.firstElementChild?.className ?? null,
      };
    })()`)

  const initial = await snapshot()
  const result = { name, width, height, initial, issues }

  const mouseX = Math.round(width * 0.72)
  const mouseY = Math.round(height * 0.4)
  await send('Input.dispatchMouseEvent', { type: 'mouseMoved', x: mouseX, y: mouseY, button: 'none' })
  await sleep(700)
  await send('Input.dispatchMouseEvent', { type: 'mousePressed', x: mouseX, y: mouseY, button: 'left', clickCount: 1 })
  await send('Input.dispatchMouseEvent', { type: 'mouseReleased', x: mouseX, y: mouseY, button: 'left', clickCount: 1 })
  await sleep(140)

  const saveScreenshot = async (file, extra = {}) => {
    const shot = await send('Page.captureScreenshot', {
      format: 'jpeg',
      quality: 82,
      captureBeyondViewport: false,
      ...extra,
    })
    fs.writeFileSync(file, Buffer.from(shot.result.data, 'base64'))
  }

  if (screenshot) {
    await saveScreenshot(screenshot)
  }

  if (afterLoad) {
    result.afterLoad = await afterLoad({ send, evaluate, sleep, saveScreenshot, snapshot })
  }

  if (fullPage) {
    const docHeight = await evaluate(`document.documentElement.scrollHeight`)
    for (let y = 0; y < docHeight; y += Math.round(height * 0.7)) {
      await evaluate(`window.scrollTo({ top: ${y}, behavior: 'instant' })`)
      await sleep(280)
    }
    await evaluate(`window.scrollTo({ top: 0, behavior: 'instant' })`)
    await sleep(400)
    const shot = await send('Page.captureScreenshot', {
      format: 'jpeg',
      quality: 78,
      captureBeyondViewport: true,
      clip: { x: 0, y: 0, width, height: docHeight, scale: 0.5 },
    })
    fs.writeFileSync('frontend/landing-desktop-full-tmp.jpg', Buffer.from(shot.result.data, 'base64'))
    result.docHeight = docHeight
  }

  await fetch(`${CDP}/json/close/${tab.id}`)
  return result
}

const results = []

results.push(
  await runPage({
    name: 'desktop',
    width: 1440,
    height: 1000,
    screenshot: 'frontend/landing-desktop-hero-tmp.jpg',
    fullPage: true,
    afterLoad: async ({ send, evaluate, sleep, saveScreenshot }) => {
      const clicked = await evaluate(`(() => {
        const cta = [...document.querySelectorAll('.landing-hero a')].find((a) => a.textContent.includes('Create Reservation'));
        const r = cta?.getBoundingClientRect();
        return r ? { x: Math.round(r.x + r.width / 2), y: Math.round(r.y + r.height / 2), href: cta.getAttribute('href') } : null;
      })()`)
      return { ctaInHero: clicked }
    },
  }),
)

results.push(
  await runPage({
    name: 'tablet',
    width: 820,
    height: 1180,
  }),
)

results.push(
  await runPage({
    name: 'mobile',
    width: 390,
    height: 844,
    screenshot: 'frontend/landing-mobile-hero-tmp.jpg',
    afterLoad: async ({ send, evaluate, sleep, saveScreenshot }) => {
      const button = await evaluate(`(() => {
        const b = document.querySelector('button[aria-label="Open menu"]')?.getBoundingClientRect();
        return b ? { x: Math.round(b.x + b.width / 2), y: Math.round(b.y + b.height / 2) } : null;
      })()`)
      if (!button) return { menuOpened: false }
      await send('Input.dispatchMouseEvent', { type: 'mousePressed', x: button.x, y: button.y, button: 'left', clickCount: 1 })
      await send('Input.dispatchMouseEvent', { type: 'mouseReleased', x: button.x, y: button.y, button: 'left', clickCount: 1 })
      await sleep(350)
      const openState = await snapshot()
      await saveScreenshot('frontend/landing-mobile-menu-tmp.jpg')
      await send('Input.dispatchKeyEvent', { type: 'keyDown', key: 'Escape', code: 'Escape', windowsVirtualKeyCode: 27 })
      await send('Input.dispatchKeyEvent', { type: 'keyUp', key: 'Escape', code: 'Escape', windowsVirtualKeyCode: 27 })
      await sleep(250)
      const closed = await evaluate(`!document.querySelector('[role="dialog"][aria-label="Menu"]')`)
      return { menuOpened: openState.menuDialogOpen, menuLinks: openState.nav?.links ?? [], menuClosed: closed }
    },
  }),
)

results.push(
  await runPage({
    name: 'no-webgl2-fallback',
    width: 1280,
    height: 900,
    disableWebgl: true,
  }),
)

results.push(
  await runPage({
    name: 'reduced-motion',
    width: 1280,
    height: 900,
    reducedMotion: true,
  }),
)

fs.writeFileSync('frontend/landing-verify-tmp.json', JSON.stringify(results, null, 2))
console.log(JSON.stringify(results, null, 2))
