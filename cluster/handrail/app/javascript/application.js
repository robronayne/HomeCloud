import "@hotwired/turbo-rails"

// ---------------------------------------------------------------------------
// What changes by itself: [data-poll] is an address, and [data-every] how often in seconds. It stops
// once the answer has [data-final]
// ---------------------------------------------------------------------------
const next = new WeakMap()
const failures = new WeakMap()

async function poll(element) {
  if (element.classList.contains("inbox-live") && (document.querySelector("#find-alert input")?.value || element.contains(document.activeElement))) return
  next.set(element, Infinity)
  try {
    const response = await fetch(element.dataset.poll, { headers: { "X-Poll": "1" }, signal: AbortSignal.timeout(15000) })
    if (response.redirected) return location.reload() // Signed out
    if (response.status === 404) element.dataset.final = ""
    else if (!response.ok) throw new Error(response.status)
    const html = await response.text()
    // A click counts only if what was pressed is still there at the end of it
    if (pressed && element.contains(pressed)) { next.delete(element); return }
    if (element.querySelector("dialog[open]") || element.classList.contains("inbox-live") && document.querySelector("#find-alert input")?.value) { next.delete(element); return }
    replace(element, html.replace(/<\/?turbo-frame[^>]*>/g, ""))
    failures.delete(element)
    element.classList.remove("offline")
    if (element.querySelector("[data-final]")) element.dataset.final = ""
  } catch {
    // The Pi that Handrail runs on may be the one that restarts
    failures.set(element, (failures.get(element) || 0) + 1)
    if (failures.get(element) > 1) element.classList.add("offline")
  }
  next.set(element, Date.now() + element.dataset.every * 1000)
}

// Keeps what you opened open, and the end of the output in sight
function replace(element, html) {
  const open = new Map([...element.querySelectorAll("details[id]")].map(details => [details.id, details.open]))
  const scroll = element.querySelector("[data-tail]")
  const top = scroll && scroll.scrollTop + scroll.clientHeight < scroll.scrollHeight - 20 ? scroll.scrollTop : null
  const current = [...element.querySelectorAll("[data-recommendation]")]
  if (current.length) {
    const template = document.createElement("template")
    template.innerHTML = html
    const updates = new Map([...template.content.querySelectorAll("[data-recommendation]")]
      .map(node => [node.dataset.recommendation, node]))
    // Preserve input only while the same action, occurrence and target remain valid.
    const unchanged = current.length === updates.size && current.every(node => updates.has(node.dataset.recommendation))
    if (unchanged && current.some(node => node.contains(document.activeElement))) return
    for (const node of current) updates.get(node.dataset.recommendation)?.replaceWith(node)
    element.replaceChildren(template.content)
  } else element.innerHTML = html
  element.querySelectorAll("details[id]").forEach(details => { if (open.has(details.id)) details.open = open.get(details.id) || details.open && details.querySelector("[data-tail]") !== null })
  const tail = element.querySelector("[data-tail]")
  if (tail) tail.scrollTop = top ?? tail.scrollHeight
  if (pointer) readGraph(document.elementFromPoint(pointer.x, pointer.y), pointer.x)
}

setInterval(() => {
  if (document.hidden) return
  document.querySelectorAll("[data-poll]:not([data-final])").forEach(element => {
    if ((next.get(element) || 0) <= Date.now()) poll(element)
  })
}, 250)

// ---------------------------------------------------------------------------
// Keep polling from replacing a button between pointerdown and click
// ---------------------------------------------------------------------------
let pressed = null
document.addEventListener("pointerdown", event => { pressed = event.target }, true)
// The click comes right after this
for (const name of ["pointerup", "pointercancel"]) document.addEventListener(name, () => setTimeout(() => { pressed = null }), true)

document.addEventListener("click", event => {
  if (event.target.closest("[data-close]")) document.getElementById("tray").replaceChildren()
  const copy = event.target.closest("[data-copy]")
  if (copy) navigator.clipboard.writeText(copy.parentElement.querySelector("code").innerText).then(() => { copy.textContent = "Copied" })
})

// ---------------------------------------------------------------------------
// Graphs: the time and the value under the finger or the mouse, below the line. The number above it is always the
// last one. New numbers replace the graph every few seconds, so this is read again after that
// ---------------------------------------------------------------------------
let pointer = null

function readGraph(target, clientX) {
  const svg = target?.closest?.(".graph svg")
  const shown = svg?.closest(".graph").querySelector("output")
  document.querySelectorAll(".graph output").forEach(output => { if (output !== shown) output.textContent = "" })
  if (!svg) return false
  const box = svg.getBoundingClientRect()
  const x = 300 * (clientX - box.left) / box.width
  const near = JSON.parse(svg.dataset.points).reduce((a, b) => Math.abs(b[0] - x) < Math.abs(a[0] - x) ? b : a)
  shown.textContent = `${near[2]} at ${near[1]}`
  return true
}
document.addEventListener("pointermove", event => { pointer = readGraph(event.target, event.clientX) ? { x: event.clientX, y: event.clientY } : null })
for (const name of ["pointercancel", "pointerleave"]) document.documentElement.addEventListener(name, () => { pointer = null; readGraph(null) })
document.addEventListener("pointerup", event => { if (event.pointerType !== "mouse") { pointer = null; readGraph(null) } })

// ---------------------------------------------------------------------------
// Pages
// ---------------------------------------------------------------------------
// Signed out, or Handrail restarted: show that page instead of an empty tray
document.addEventListener("turbo:frame-missing", event => {
  event.preventDefault()
  event.detail.visit(event.detail.response.url)
})

// Incident search stays local. Service map links point at the exact probe.
document.addEventListener("click", event => {
  const toggle = event.target.closest("[data-search]")
  if (toggle) {
    const field = document.getElementById("find-alert")
    field.hidden = !field.hidden
    toggle.setAttribute("aria-expanded", String(!field.hidden))
    const input = field.querySelector("input")
    if (field.hidden) { input.value = ""; input.dispatchEvent(new Event("input", { bubbles: true })) }
    else input.focus()
  }
})
document.addEventListener("input", event => {
  if (!event.target.matches("#find-alert input")) return
  const term = event.target.value.toLowerCase().trim()
  const alerts = [...document.querySelectorAll(".inbox-row")]
  alerts.forEach(item => { item.hidden = !item.dataset.searchText.toLowerCase().includes(term) })
  document.querySelector(".empty").hidden = alerts.some(item => !item.hidden)
})

// Scrub the same hourly samples by touch, mouse or keyboard.
document.addEventListener("input", event => {
  const slider = event.target.closest("[data-activity]")
  if (!slider) return
  const band = slider.closest(".activity-band")
  const i = Number(slider.value)
  const count = JSON.parse(slider.dataset.activity)[i]
  const when = i === 23 ? "Last hour" : (24-i) + "h ago"
  band.querySelectorAll(".time-point").forEach((point, j) => point.classList.toggle("chosen", j === i))
  band.querySelector(".activity-count strong").textContent = count
  band.querySelector(".activity-title small").textContent = when
  slider.setAttribute("aria-valuetext", when + ", " + count + " triggered")
})

document.addEventListener("click", event => {
  const trigger = event.target.closest("[aria-haspopup=dialog][aria-controls]")
  if (trigger) document.getElementById(trigger.getAttribute("aria-controls")).showModal()
  if (event.target.matches("dialog.snooze-dialog")) {
    const box = event.target.getBoundingClientRect()
    if (event.clientX < box.left || event.clientX > box.right || event.clientY < box.top || event.clientY > box.bottom) event.target.close()
  }
})
document.addEventListener("turbo:before-cache", () => {
  document.querySelectorAll("dialog[open]").forEach(dialog => dialog.close())
})
