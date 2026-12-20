// Rebuild with node Artwork/affinity-icons.cjs on a Mac with Xcode and Icon Composer.
// The checked-in AppIcon.icon is the source of the shared artwork from mascots.cjs.
// Only the background differs. Keep the native layer, tint mask and platform settings
// together so all three icons get the same system-rendered glass and clear variants.
"use strict";

const fs = require("node:fs");
const path = require("node:path");
const { execFileSync } = require("node:child_process");
const app = path.join(__dirname, "../iOS/CatsAndDogs");
const primary = path.join(app, "AppIcon.icon");
const developer = process.env.DEVELOPER_DIR || execFileSync("xcode-select", ["-p"], { encoding: "utf8" }).trim();
const ictool = path.join(developer, "../Applications/Icon Composer.app/Contents/Executables/ictool");
fs.accessSync(ictool, fs.constants.X_OK);

const themes = {
  Balanced: null,
  Cat: { light: "#AE8CFF", dark: "#9965ED" },
  Dog: { light: "#FFD410", dark: "#EAC008" },
};

function solid(hex) {
  const components = hex.slice(1).match(/../g).map(pair => (parseInt(pair, 16) / 255).toFixed(5));
  return { solid: "srgb:" + components.join(",") + ",1.00000" };
}
function writeJSON(file, data) {
  fs.writeFileSync(file, JSON.stringify(data, null, 2) + "\n");
}

for (const [name, palette] of Object.entries(themes)) {
  const icon = palette ? path.join(app, "AppIcon" + name + ".icon") : primary;
  if (palette) {
    const document = JSON.parse(fs.readFileSync(path.join(primary, "icon.json"), "utf8"));
    for (const fill of document["fill-specializations"]) {
      if (!fill.appearance) fill.value = solid(palette.light);
      if (fill.appearance === "dark") fill.value = solid(palette.dark);
    }
    fs.cpSync(path.join(primary, "Assets"), path.join(icon, "Assets"), { recursive: true });
    writeJSON(path.join(icon, "icon.json"), document);
  }

  // Previews are regular image assets for SwiftUI. Use the same renderer as
  // the launcher instead of trying to access the installed icon by filename.
  const asset = "AffinityIcon" + name;
  const folder = path.join(app, "Assets.xcassets", asset + ".imageset");
  fs.mkdirSync(folder, { recursive: true });
  const images = ["Default", "Dark"].map(rendition => {
    const filename = asset + rendition + ".png";
    execFileSync(ictool, [
      icon, "--export-image", "--output-file", path.join(folder, filename),
      "--platform", "iOS", "--rendition", rendition, "--width", "240", "--height", "240", "--scale", "1",
    ]);
    const image = { filename, idiom: "universal" };
    if (rendition === "Dark") image.appearances = [{ appearance: "luminosity", value: "dark" }];
    return image;
  });
  writeJSON(path.join(folder, "Contents.json"), { images, info: { author: "xcode", version: 1 } });
}
