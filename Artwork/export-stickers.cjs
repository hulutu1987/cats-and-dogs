// Generate shareable transparent PNGs. The apps use the smaller renders from render.cjs.
const fs=require("node:fs");
const path=require("node:path");
const sharp=require("sharp");
const {labels,sticker}=require("./mascots.cjs");
async function write(dir) {
  for (const [pet,cat] of [["猫猫",true],["狗狗",false]]) {
    fs.mkdirSync(path.join(dir,pet),{recursive:true});
    for (let i=0;i<labels.length;i++) {
      const name=String(i+1).padStart(2,"0")+"-"+pet+labels[i]+".png";
      await sharp(Buffer.from(sticker(cat,i+1))).png({compressionLevel:9}).toFile(path.join(dir,pet,name));
    }
  }
}
if(!process.argv[2]) throw new Error("Specify the destination directory");
write(process.argv[2]).catch(error=>{console.error(error);process.exitCode=1});
