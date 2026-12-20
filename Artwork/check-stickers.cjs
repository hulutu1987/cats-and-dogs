// Check the complete pack on disk, including the mappings used by each native client.
const assert = require("node:assert/strict");
const {createHash} = require("node:crypto");
const fs = require("node:fs");
const path = require("node:path");
const sharp = require("sharp");
const {labels} = require("./mascots.cjs");
const root = path.resolve(__dirname, "..");
const read = file => fs.readFileSync(path.join(root, file));

async function check() {
  const swift = read("iOS/CatsAndDogs/Stickers.swift").toString();
  const kotlin = read("Android/app/src/shared/java/com/example/catsdogs/StickerCodes.kt").toString();
  assert.equal(labels.length, 12);
  assert.equal(new Set(labels).size, labels.length);
  for (const source of [swift, kotlin]) {
    const moods = source.match(/\bmoods\s*=\s*(?:listOf)?[\[(]([^\])]+)[\])]/);
    assert.ok(moods, "Missing native mood list");
    assert.deepEqual(JSON.parse("[" + moods[1] + "]"), labels, "Sticker order differs");
  }
  const ids = ["cat", "dog"].flatMap(pet =>
    labels.map((_, i) => "sticker_" + pet + "_" + String(i + 1).padStart(2, "0")));
  assert.deepEqual(kotlin.match(/sticker_(?:cat|dog)_\d+/g), ids);
  const hashes = new Set();
  for (const id of ids) {
    const ios = "iOS/CatsAndDogs/Assets.xcassets/" + id + ".imageset/";
    const file = JSON.parse(read(ios + "Contents.json")).images[0].filename;
    const bytes = read(ios + file);
    assert.ok(bytes.equals(read("Android/app/src/main/res/drawable-nodpi/" + id + ".png")), id);
    const {data, info} = await sharp(bytes).extractChannel("alpha").raw().toBuffer({resolveWithObject: true});
    assert.deepEqual([info.width, info.height], [384, 384], id);
    assert.ok(data.includes(255), id + " is empty");
    for (let i = 0; i < info.width; i++) {
      const row = i * info.width;
      assert.equal(data[i] | data[data.length - 1 - i] | data[row] | data[row + info.width - 1], 0, id + " clips");
    }
    hashes.add(createHash("sha256").update(bytes).digest("hex"));
  }
  assert.equal(hashes.size, ids.length, "Duplicate sticker artwork");
  const avatars = new Set();
  for (const pet of ["cat", "dog"]) {
    for (let index = 1; index <= 10; index++) {
      const id = "avatar_" + pet + "_" + String(index).padStart(2, "0");
      const base = "iOS/CatsAndDogs/Assets.xcassets/" + id + ".imageset/";
      const file = JSON.parse(read(base + "Contents.json")).images[0].filename;
      assert.equal(file, id + ".png");
      const png = read(base + file);
      assert.ok(png.equals(read("Android/app/src/main/res/drawable-nodpi/" + file)), id);
      const {width, height} = await sharp(png).metadata();
      assert.deepEqual([width, height], [320, 320], id);
      avatars.add(createHash("sha256").update(png).digest("hex"));
    }
  }
  assert.equal(avatars.size, 20, "Duplicate avatar artwork");
  console.log(ids.length + " stickers and " + avatars.size + " avatars verified across iOS and Android.");
}

check().catch(error => { console.error(error); process.exitCode = 1; });
