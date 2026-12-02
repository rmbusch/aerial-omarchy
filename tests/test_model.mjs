import assert from "node:assert/strict"
import fs from "node:fs"
import path from "node:path"
import vm from "node:vm"
import { fileURLToPath } from "node:url"

const __dirname = path.dirname(fileURLToPath(import.meta.url))
const src = fs.readFileSync(path.join(__dirname, "..", "AerialModel.js"), "utf8")
  .replace(/^\.pragma library\s*\n/, "")

const sandbox = { Math, Date, Number, String, Array, Object, isFinite }
vm.createContext(sandbox)
vm.runInContext(src, sandbox)

// 1. Default settings & normalization
const norm = sandbox.normalizeSettings({
  enabled: false,
  quality: "invalid",
  timeOfDay: "night",
  categories: ["space", "bogus", "space"],
  cacheLimitGb: 999,
  cacheOnlyMode: "invalid-mode",
  localVideoDir: "  <b>/tmp/vids</b>\n"
})
assert.equal(norm.enabled, false)
assert.equal(norm.quality, "auto")
assert.equal(norm.timeOfDay, "night")
assert.deepEqual([...norm.categories], ["space"])
assert.equal(norm.cacheLimitGb, 5)
assert.equal(norm.cacheOnlyMode, "battery")
assert.equal(norm.multiMonitor, "same")
assert.equal(norm.localVideoDir, "/tmp/vids")

// 1b. Cache-only mode resolution
assert.equal(sandbox.isCacheOnlyActive({ cacheOnlyMode: "always" }, false), true)
assert.equal(sandbox.isCacheOnlyActive({ cacheOnlyMode: "always" }, true), true)
assert.equal(sandbox.isCacheOnlyActive({ cacheOnlyMode: "battery" }, false), false)
assert.equal(sandbox.isCacheOnlyActive({ cacheOnlyMode: "battery" }, true), true)
assert.equal(sandbox.isCacheOnlyActive({ cacheOnlyMode: "never" }, true), false)

// 2. URL normalization & host safety
assert.equal(
  sandbox.normalizeAppleUrl("https://sylvan.apple.com/Aerials/2x/Videos/test.mov"),
  "http://sylvan.apple.com/Aerials/2x/Videos/test.mov"
)
assert.equal(sandbox.normalizeAppleUrl("https://evil.example/video.mov"), "")
assert.equal(sandbox.normalizeAppleUrl("javascript:alert(1)"), "")

// 3. Quality auto-selection
assert.equal(sandbox.resolveQualityKey("auto", 5120, false), "H2654k")
assert.equal(sandbox.resolveQualityKey("auto", 5120, true), "H2651080p")
assert.equal(sandbox.resolveQualityKey("auto", 1920, false), "H2651080p")
assert.equal(sandbox.resolveQualityKey("4k", 1920, true), "H2654k")

// 4. Time-of-day & category filtering + markup sanitization in captions
const catalog = [
  {
    id: "1",
    name: "<b>Mountains</b>",
    accessibilityLabel: "China",
    type: "landscape",
    timeOfDay: "day",
    src: { H2654k: "https://sylvan.apple.com/Aerials/2x/Videos/china_4k.mov" }
  },
  {
    id: "2",
    name: "Downtown",
    accessibilityLabel: "Los Angeles",
    type: "cityscape",
    timeOfDay: "night",
    src: { H2651080p: "https://sylvan.apple.com/Aerials/2x/Videos/la_1080.mov" }
  }
]

const dayDate = new Date("2026-12-01T12:00:00")
const nightDate = new Date("2026-12-01T22:00:00")
assert.equal(sandbox.filterCatalog(catalog, { timeOfDay: "auto", categories: ["landscape", "cityscape"] }, dayDate).length, 1)
assert.equal(sandbox.filterCatalog(catalog, { timeOfDay: "auto", categories: ["landscape", "cityscape"] }, dayDate)[0].id, "1")
assert.equal(sandbox.filterCatalog(catalog, { timeOfDay: "auto", categories: ["landscape", "cityscape"] }, nightDate)[0].id, "2")
assert.equal(sandbox.clipCaption(catalog[0]), "Mountains — China")

// 5. Prefer cached clips when requested (including cross-resolution cached variants on battery)
const pick = sandbox.pickNextClip(
  catalog,
  { "la_1080.mov": "/tmp/la_1080.mov" },
  {},
  "H2651080p",
  true,
  () => 0
)
assert.equal(pick.id, "2")
assert.equal(pick.isCached, true)
assert.equal(pick.cachedPath, "/tmp/la_1080.mov")

const crossResPick = sandbox.pickNextClip(
  catalog,
  { "china_4k.mov": "/tmp/china_4k.mov" },
  {},
  "H2651080p",
  true,
  () => 0
)
assert.equal(crossResPick.id, "1")
assert.equal(crossResPick.isCached, true)
assert.equal(crossResPick.cachedPath, "/tmp/china_4k.mov")

console.log("test_model.mjs: all assertions passed")
