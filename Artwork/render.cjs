// Editable original paper-cut illustrations. Render with Node and the sharp package.
const fs = require("node:fs");
const path = require("node:path");
const sharp = require("sharp");

const project = path.join(__dirname, "..");
const ios = path.join(project, "iOS/CatsAndDogs/Assets.xcassets");
const android = path.join(project, "Android/app/src/main/res/drawable-nodpi");
fs.mkdirSync(android, {recursive: true});
const layers = new Map();
const svg = (w, h, body) => `<svg xmlns="http://www.w3.org/2000/svg" width="${w}" height="${h}" viewBox="0 0 ${w} ${h}">${body}</svg>`;
const shape = (d, fill, extra = "") => `<path d="${d}" fill="${fill}" ${extra}/>`;
const line = (d, color, width = 2.8) => shape(d, "none", `stroke="${color}" stroke-width="${width}" stroke-linecap="round" stroke-linejoin="round"`);
const circle = (x,y,r,color) => `<circle cx="${x}" cy="${y}" r="${r}" fill="${color}"/>`;
const rect = (x,y,w,h,color,r=0) => `<rect x="${x}" y="${y}" width="${w}" height="${h}" rx="${r}" fill="${color}"/>`;

// Three original prints used by the optional development fixture.
function poster(name, ...pieces) {layers.set(name,svg(720,440,pieces.join("")));}
poster("art_coast",rect(0,0,720,440,"#F1CEA6"),circle(506,119,68,"#E27F58"),
  shape("M0 215 Q90 105 151 148 Q199 167 243 151 Q295 131 348 187 L462 260 0 270Z","#B0BC98"),
  shape("M0 214 Q63 152 109 157 Q151 160 206 198 Q248 229 307 228 L396 269 0 285Z","#5C8880"),
  shape("M0 239 Q181 216 335 229 Q524 241 720 210 L720 440 0 440Z","#88B1A2"),
  shape("M0 310 Q157 266 293 287 Q460 314 720 248 L720 440 0 440Z","#63918C"),
  shape("M0 247 Q93 258 175 287 Q240 313 335 316 Q295 333 203 333 Q117 331 84 363 L0 385Z","#E8C29D"),
  shape("M0 272 Q83 276 134 307 Q88 306 38 327 L0 345Z","#BF8E6E"),
  shape("M0 394 Q91 339 207 354 Q272 362 341 352 Q280 380 227 386 Q125 397 99 440 L0 440Z","#416F69"),
  line("M360 249 Q411 252 446 245 M456 268 Q505 270 558 257 M293 277 Q321 280 344 277 M524 303 Q583 294 620 277 M198 341 Q232 345 269 338","#D1D9BC",3),
  shape("M587 258 L587 188 558 256Z","#FAE6BA"),shape("M591 211 L607 255 591 255Z","#BC7051"),shape("M551 260 L612 258 602 268 565 271Z","#345853"),
  line("M73 98 Q79 92 86 98 Q92 90 100 93 M318 83 Q324 78 330 83 Q336 77 343 79","#5B7162",3));
const branch = (x,y,a,s) => `<g transform="translate(${x} ${y}) rotate(${a}) scale(${s})">`+
  line("M0 30 Q1 -8 15 -45","#455B41",4)+shape("M5 -15 Q-26 -18 -29 -41 Q-8 -41 5 -15Z","#53714E")+
  shape("M11 -31 Q33 -57 49 -50 Q38 -31 11 -31Z","#77905C")+circle(3,8,19,"#E48A52")+
  shape("M-14 10 Q-18 -3 -5 -7 Q-9 0 -10 8Z","#F4BB70")+line("M-2 -11 L3 -7 9 -12","#506B46",2.5)+"</g>";
poster("art_orchard",rect(0,0,720,440,"#F3DEB7"),circle(555,84,80,"#F4CB91"),
  shape("M0 280 Q155 139 302 200 Q434 248 552 199 Q651 161 720 168 L720 440 0 440Z","#B5BA8C"),
  shape("M0 321 Q156 222 300 260 Q454 311 720 221 L720 440 0 440Z","#829774"),
  shape("M0 374 Q212 280 444 323 Q586 345 720 288 L720 440 0 440Z","#69876A"),
  line("M-42 44 Q122 70 218 134 Q299 183 383 228 M62 62 Q102 121 110 187 M185 115 Q226 118 275 101","#4F6244",14),
  branch(84,101,22,1.3),branch(120,188,-25,1.12),branch(194,137,45,1.32),
  branch(273,113,60,.95),branch(296,201,-30,1.15),branch(368,229,42,1.18),
  shape("M-18 30 Q42 3 96 24 Q53 52 -18 40Z","#627F56"),shape("M29 49 Q81 37 110 57 Q66 75 29 49Z","#46644C"),
  line("M29 402 Q146 353 258 350 M319 375 Q394 366 451 376 M525 390 Q648 375 733 336","#B2BC91",3));
poster("art_rain",rect(0,0,720,440,"#A8C1B9"),circle(548,73,53,"#DAD2A5"),
  shape("M0 210 Q138 121 252 169 Q364 218 475 166 Q603 106 720 152 L720 440 0 440Z","#839E94"),
  shape("M0 251 Q117 202 213 222 Q367 258 449 225 Q614 159 720 191 L720 440 0 440Z","#597D76"),
  shape("M0 294 Q153 254 307 283 Q523 327 720 244 L720 440 0 440Z","#94A99A"),
  shape("M0 391 Q109 319 214 323 Q322 327 383 302 Q332 346 232 359 Q125 375 95 440 L0 440Z","#D8C6A0"),
  shape("M403 231 L416 229 416 302 402 303Z","#52634E"),shape("M458 224 L469 222 469 298 457 299Z","#52634E"),
  shape("M374 229 Q424 143 490 218 Q477 216 467 230 Q455 220 441 231 Q430 222 417 235 Q402 224 374 229Z","#DB9358"),
  shape("M425 188 Q448 195 467 230 Q454 220 441 231 Q437 204 425 188Z","#E9AD70"),line("M435 231 L435 260 Q434 266 429 262","#425C54",3),
  line("M257 357 Q285 354 309 357 M434 321 Q471 316 507 320 M521 371 Q575 366 617 368","#C9CFB3",3),
  ...[[64,52],[117,122],[223,81],[308,46],[367,107],[488,54],[573,126],[641,69],[687,168],[46,180],[211,235],[335,185],[531,205],[674,303],[359,321],[577,275],[138,276]].map(([x,y])=>line(`M${x} ${y} l-8 17`,"#DBDECB",2.4)));
function writeAsset(name,png) {
  fs.writeFileSync(path.join(android, name+".png"),png);
  const folder=path.join(ios,name+".imageset");
  fs.mkdirSync(folder,{recursive:true});
  fs.writeFileSync(path.join(folder,name+".png"),png);
  fs.writeFileSync(path.join(folder,"Contents.json"),JSON.stringify({images:[{filename:name+".png",idiom:"universal"}],info:{author:"xcode",version:1}},null,2)+"\n");
}
async function write() {
  if (process.argv.includes("--mascots")) return require("./mascots.cjs").render(writeAsset);
  for(const [name, source] of layers){
    writeAsset(name, await sharp(Buffer.from(source), {density:72}).png().toBuffer());
  }
  await require("./mascots.cjs").render(writeAsset);

}
write().catch(error=>{console.error(error);process.exitCode=1});
