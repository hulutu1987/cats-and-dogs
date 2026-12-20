// One set of native vector drawings for both launchers and all message sizes.
// Coordinates are expressed in a 256-unit artboard. Every emotion has a face
// and a distinct silhouette, so it is recognizable even at inline text size.
const fs = require("node:fs");
const path = require("node:path");
const sharp = require("sharp");
const root = path.join(__dirname, "..");
const icon = path.join(root, "iOS/CatsAndDogs/AppIcon.icon");
const android = path.join(root, "Android/app/src/main/res");
const ink="#211D2C", fur="#302B3F", ivory="#FFF9E9", milk="#FFFFFF", blush="#FF807B";
const bubble="#6ACAF7", gold="#FFB528", rose="#F64162", amber="#FFD65A";
const labels=["开心","大笑","比心","害羞","得意","委屈","生气","震惊","疑问","困了","加油","再见"];
const pathD=(d,c,stroke="none",w=0)=>`<path d="${d}" fill="${c}" stroke="${stroke}" stroke-width="${w}" stroke-linejoin="round" stroke-linecap="round"/>`;
const line=(d,c,w)=>pathD(d,"none",c,w);
const oval=(x,y,rx,ry,c,stroke="none",w=0)=>`<ellipse cx="${x}" cy="${y}" rx="${rx}" ry="${ry}" fill="${c}" stroke="${stroke}" stroke-width="${w}"/>`;
const dot=(x,y,r,c)=>oval(x,y,r,r,c);
const group=(t,...items)=>`<g transform="${t}">${items.join("")}</g>`;
const place=(x,y,s,art,angle=0)=>group(`translate(${x} ${y}) rotate(${angle}) scale(${s})`,art);
const pair=(art)=>art+group("translate(256 0) scale(-1 1)",art);
const svg=(content,size=1024)=>`<svg xmlns="http://www.w3.org/2000/svg" width="${size}" height="${size}" viewBox="0 0 256 256">\n${content}\n</svg>\n`;
const heartD="M0 23 C-9 16 -27 6 -26 -9 C-25 -24 -9 -26 0 -14 C9 -26 25 -24 26 -9 C27 6 9 16 0 23Z";
const starD="M-3 -21 Q0 -30 3 -21 C7 -7 9 -6 20 -3 Q28 0 20 3 C9 6 7 7 3 21 Q0 30 -3 21 C-7 7 -9 6 -20 3 Q-28 0 -20 -3 C-9 -6 -7 -7 -3 -21Z";
const heart=(x,y,s,a=0,c=rose)=>place(x,y,s,pathD(heartD,c)+line("M-18 -8 Q-17 -14 -12 -14","#FFBCC6",4),a);
const star=(x,y,s,c=gold)=>place(x,y,s,pathD(starD,c));
const catShape="M27 111 C26 85 31 36 43 34 Q51 31 86 63 C111 56 145 56 170 63 Q205 31 213 34 C225 36 230 85 229 111 C239 127 243 149 237 167 C227 200 184 218 128 218 C72 218 29 200 19 167 C13 149 17 127 27 111Z";
const dogShape="M29 132 C28 82 62 49 128 49 C194 49 228 82 227 132 Q235 150 228 171 C217 202 175 218 128 218 C81 218 39 202 28 171 Q21 150 29 132Z";
const dogEar="M70 60 C48 40 27 57 17 92 C11 112 8 149 24 155 Q46 163 55 127 Q65 91 77 78 C82 71 78 65 70 60Z";
const catEar="M43 91 Q43 63 48 55 Q58 60 73 76 Q51 80 43 91Z";
const whiskers="M35 156 L53 158 M37 172 L54 167";
const nose="M-19 -3 C-19 -18 19 -18 19 -3 C19 5 8 14 0 14 C-8 14 -19 5 -19 -3Z";
const upSmile="M-23 0 C-22 11 -9 15 0 4 C9 15 22 11 23 0";
function heads(cat,wide=false) {
  if(cat) return pathD(catShape,fur,ink,8)+
    pathD("M21 153 C35 186 77 201 128 201 C179 201 221 186 235 153 C234 192 188 214 128 214 C68 214 22 192 21 153Z","#252231")+
    pair(pathD(catEar,"#FF9B93"))+
    (!wide ? line("M93 75 Q99 72 107 72 M117 71 L123 71","#575168",6) : "")+
    pair(line(whiskers,ivory,wide?6:4.5));
  return pathD(dogShape,ivory,ink,8)+
    pathD("M28 154 C43 209 214 209 228 154 C225 195 180 214 128 214 C76 214 31 195 28 154Z","#F6DCA9")+
    pair(pathD(dogEar,fur,ink,7)+line("M30 93 Q36 75 44 73","#575168",6));
}
const ovalEye=(x,y,cat,dx=0)=>oval(x,y,17,24,cat?ivory:ink)+dot(x+dx,y-8,5.4,cat?fur:milk);
function snout(cat) {
  return cat ? place(128,150,.54,pathD(nose,"#FFA69E")) :
    place(128,151,1,pathD(nose,ink)+oval(-6,-6,5,2.8,"#716879"));
}
function laugh(cat) {
  const c=cat?ivory:ink;
  return pathD("M101 161 Q128 172 155 161 Q152 198 128 198 Q104 198 101 161Z",ink,c,5.5)
    +pathD("M111 184 Q128 175 145 184 Q129 203 111 184Z","#FF7287");
}
function cheeks(cat,strong=false) {
  return pair(oval(cat?69:67,160,strong?22:13,strong?13:7,cat?"#F07C8B":"#FF9A89")+
    (strong?line("M57 164 L62 156 M67 164 L72 156 M77 164 L82 156","#FFDDD1",3):""));
}
function paw(cat,x,y,a=0,raised=false) {
  const fill=cat?fur:ivory, ridge=cat?"#786E83":"#CCA672";
  const p=raised?
    pathD("M-25 24 Q-31 20 -29 4 C-36 -4 -31 -17 -22 -17 C-25 -29 -10 -36 -4 -25 C1 -38 16 -33 16 -22 C27 -31 39 -15 29 -5 Q35 11 21 24Z",fill,ink,6)
    +pathD("M-11 4 Q-3 -10 7 -2 Q22 13 10 15 Q1 12 -8 15 Q-19 13 -11 4","#FF958A")
    +oval(-17,-9,4.7,6,"#FF958A")+oval(-3,-16,5,6.5,"#FF958A")+oval(12,-14,5,6.5,"#FF958A") :
    pathD("M-28 2 Q-29 -19 -9 -22 Q18 -28 26 -7 Q33 14 18 20 Q2 26 -18 20 Q-29 18 -28 2Z",fill,ink,6)+
    line("M-10 10 L-10 19 M6 10 L6 19",ridge,4);
  return place(x,y,1,p,a);
}

// Logo eyes, cheeks and paws share the same baseline. The gaze converges at x=128.
function logoFace(cat) {
  const c=cat?ivory:ink;
  const wink = line("M69 130 Q88 99 106 130",c,12);
  const eyes = cat ? wink + ovalEye(168,126,cat,5) :
    group("translate(256 0) scale(-1 1)",wink) + ovalEye(88,126,cat,-5);
  const mouth=cat?place(128,164,1.08,line(upSmile,ivory,8)):
    pathD("M111 170 Q128 180 145 170 Q145 199 128 199 Q111 199 111 170Z","#FF6D7B",ink,6)+
    place(128,163,1.18,line(upSmile,ink,7));
  return heads(cat,true)+eyes+cheeks(cat)+snout(cat)+mouth+
    paw(cat,72,213,-7)+paw(cat,184,213,7);
}
const paired=place(69,154,.485,group("translate(-128 -133)",logoFace(true)))+
             place(187,154,.485,group("translate(-128 -133)",logoFace(false)))+
             heart(128,69,1.04);

// A true one-ink version for iOS tinted / clear and the Android themed launcher.
// The negative spaces are paths, not a flattened monochrome bitmap.
const originals = [
  [69,154,.485,[
    [catShape+" M43 91 Q43 63 48 55 Q58 60 73 76 Q51 80 43 91Z M213 91 Q213 63 208 55 Q198 60 183 76 Q205 80 213 91Z"+
      " M64 127 Q88 88 112 127 C115 134 106 141 100 134 Q88 114 76 134 C71 141 60 134 64 127Z"+
      " M151 126 A17 24 0 1 0 185 126 A17 24 0 1 0 151 126Z"+
      " M117 149 C116 138 140 138 139 149 Q128 166 117 149Z"+
      " M98 165 C98 158 107 156 109 164 Q115 176 124 166 Q128 162 132 166 Q141 176 147 164 C149 156 158 158 158 165 Q152 190 128 178 Q104 190 98 165Z"+
      " M32 153 L55 155 L55 162 L32 160Z M34 170 L55 164 L56 171 L35 177Z M224 153 L201 155 L201 162 L224 160Z M222 170 L201 164 L200 171 L221 177Z"],
    ["M168 119 A5 5 0 1 0 178 119 A5 5 0 1 0 168 119Z"],
    ["M48 218 Q43 192 68 190 Q97 188 99 218 Q97 235 74 235 Q51 235 48 218Z M208 218 Q213 192 188 190 Q159 188 157 218 Q159 235 182 235 Q205 235 208 218Z"]
  ]],
  [187,154,.485,[
    [dogShape,9],[dogEar],["M186 60 C208 40 229 57 239 92 C245 112 248 149 232 155 Q210 163 201 127 Q191 91 179 78 C174 71 178 65 186 60Z"],
    ["M150 130 Q168 99 187 130",12],
    ["M71 126 A17 24 0 1 0 105 126 A17 24 0 1 0 71 126Z M78 119 A5 5 0 1 0 88 119 A5 5 0 1 0 78 119Z"],
    ["M109 148 C109 133 147 133 147 148 C147 156 136 165 128 165 C120 165 109 156 109 148Z M111 172 Q128 180 145 172 Q145 200 128 200 Q111 200 111 172Z"],
    ["M101 163 C103 176 118 179 128 166 C138 179 153 176 155 163",8],
    ["M46 216 Q40 193 69 190 Q98 190 99 216 Q97 235 74 235 Q49 235 46 216Z M210 216 Q216 193 187 190 Q158 190 157 216 Q159 235 182 235 Q207 235 210 216Z"]
  ]],
  [128,69,1.04,[[heartD]],true]
];
function monochrome() {
  const apple=[],robot=[];
  for(const [x,y,s,paths,center] of originals){
    const ox=+(x-(center?0:128)*s).toFixed(3),oy=+(y-(center?0:133)*s).toFixed(3);
    apple.push(group(`translate(${ox} ${oy}) scale(${s})`, paths.map(([d,w])=>
      w?line(d,milk,w):`<path d="${d}" fill="#FFFFFF" fill-rule="evenodd"/>`).join("")));
    robot.push(`    <group android:translateX="${ox}" android:translateY="${oy}" android:scaleX="${s}" android:scaleY="${s}">`+
      paths.map(([d,w])=>`\n      <path android:pathData="${d}" ${w?`android:strokeColor="#FF000000" android:strokeWidth="${w}" android:strokeLineJoin="round" android:strokeLineCap="round"`:'android:fillType="evenOdd" android:fillColor="#FF000000"'}/>`).join("")+"\n    </group>");
  }
  const xml=`<?xml version="1.0" encoding="utf-8"?>
<vector xmlns:android="http://schemas.android.com/apk/res/android" android:width="108dp" android:height="108dp"
    android:viewportWidth="256" android:viewportHeight="256">
  <group android:pivotX="128" android:pivotY="128" android:scaleX="0.665" android:scaleY="0.665">
${robot.join("\n")}
  </group>
</vector>\n`;
  fs.writeFileSync(path.join(android,"drawable/catsdogs_mono.xml"),xml);
  fs.writeFileSync(path.join(icon,"Assets/Theme.svg"),svg(apple.join("\n")));
}

function face(cat,n) {
  const c=cat ? ivory:ink;
  const happy = pair(line("M68 131 Q85 102 103 131",c,10));
  const closed = pair(line("M67 122 Q84 141 103 124",c,9));
  const smile = place(128,164,1,line(upSmile,c,7));
  const tongue = cat ? "" : pathD("M113 171 Q128 178 143 171 Q143 195 128 195 Q113 195 113 171Z","#F47486",ink,5);
  const dots = pair(ovalEye(86,126,cat,1));
  const sparkleEyes = pair(oval(86,124,20,25,c)+star(83,119,.48,cat?fur:milk)+dot(94,133,3.8,cat?fur:milk));
  const tremble=line("M104 181 Q110 170 118 176 Q127 163 137 176 Q147 171 152 181",c,6);
  const teary=pair(oval(88,129,21,25,cat?ivory:ink)+oval(88,130,16,21,cat?ink:"#402F3E")+
      dot(82,120,7.5,milk)+dot(94,129,3,milk)+pathD("M68 143 Q85 135 107 143 Q90 161 68 143Z",bubble));
  const forefeet = paw(cat,78,211,-6)+paw(cat,178,211,6);
  const muzzle=snout(cat);
  const red=cat?"#FF8E97":"#F64162";
  switch(n) {
    case 1: return happy+cheeks(cat)+muzzle+tongue+smile+forefeet;
    case 2: return pair(line("M64 111 L100 125 L67 137",c,10))+
      pair(pathD("M60 133 Q28 142 36 158 C42 171 59 157 60 133Z",bubble,ink,3)+dot(44,151,3.5,milk))+
      muzzle+laugh(cat)+paw(cat,62,192,-28)+paw(cat,194,192,28);
    case 3: return pair(heart(86,124,.92,-9,red))+cheeks(cat)+muzzle+smile+
      heart(128,205,1.21,0,rose)+paw(cat,85,207,22)+paw(cat,171,207,-22);
    case 4: return pair(line("M71 118 Q89 136 102 119",c,9))+
      cheeks(cat,true)+muzzle+place(128,166,.73,line(upSmile,c,8))+
      paw(cat,73,182,28)+paw(cat,183,182,-28);
    case 5: return line("M66 110 L102 117 M161 117 L193 106",c,7)+
      pair(pathD("M66 123 L105 126 Q94 153 75 141 Q67 136 66 123Z",c)+dot(91,130,7,cat?ink:milk))+
      muzzle+line("M107 173 Q132 191 155 163",c,8)+cheeks(cat)+paw(cat,158,202,-19);
    case 6: return pair(line("M63 98 Q84 99 96 88",c,8))+teary+muzzle+
      pair(pathD("M71 142 Q51 167 61 175 C73 185 82 165 71 142Z",bubble)+dot(65,167,3,milk))+
      tremble+paw(cat,103,211,14)+paw(cat,153,211,-14);
    case 7: return pair(line("M62 103 L105 122",c,11)+oval(88,131,10,14,c))+
      cheeks(cat,true)+muzzle+line("M107 181 Q128 164 149 181",c,9)+
      paw(cat,64,205,19)+paw(cat,192,205,-19);
    case 8: return pair(oval(88,124,22,26,cat?ivory:milk,cat?ivory:ink,5)+dot(90,125,8,ink))+
      muzzle+oval(128,183,13,15,ink,c,5)+oval(126,190,6,3.5,blush)+
      paw(cat,56,172,56)+paw(cat,200,172,-56);
    case 9: return ovalEye(87,128,cat,6)+line("M148 127 Q166 106 186 126 M152 97 Q162 86 178 89",c,9)+
      muzzle+line("M112 172 Q121 180 129 172 Q138 165 146 172",c,6.5)+paw(cat,153,198,-22);
    case 10: return closed+cheeks(cat)+muzzle+oval(128,180,10,9,ink,c,5)+
      paw(cat,98,212,-8)+paw(cat,145,214,6)+
      pathD("M143 164 Q161 126 185 142 C210 158 184 187 143 164Z",bubble,"#4783CD",4)+oval(177,151,7,4,milk);
    case 11: return sparkleEyes+muzzle+laugh(cat)+cheeks(cat)+
      paw(cat,55,175,-23)+paw(cat,201,175,23);
    case 12: return line("M67 132 Q84 104 103 132",c,10)+ovalEye(166,126,cat,-5)+muzzle+cheeks(cat)+
      tongue+smile+paw(cat,81,211,-7)+paw(cat,203,174,20,true);
    default: throw new RangeError("Unknown sticker index");
  }
}
function accents(n) {
  switch(n) {
    case 1: return star(120,31,.68)+star(153,38,.35,"#FF8360");
    case 2: return line("M97 37 L87 22 M126 31 L125 12 M154 36 L165 19",gold,9);
    case 3: return heart(110,30,.8,-15)+heart(153,24,.48,14,"#FE8394");
    case 4: return heart(120,34,.59,-12,"#FF7F9A")+line("M87 44 L82 37 M151 40 L158 32","#EC7E8D",6);
    case 5: return star(23,64,.74)+star(44,30,.43,"#FF7D46");
    case 6: return pathD("M96 40 C75 39 77 20 92 20 Q104 2 118 18 C144 11 151 36 132 40Z","#8195D6")+
      line("M93 48 L90 54 M112 47 L109 53 M131 48 L128 54","#5FB6F4",5);
    case 7: return group("translate(177 48) rotate(8)",line("M-21 -6 Q-6 -6 -6 -21 M6 -21 Q6 -6 21 -6 M21 6 Q6 6 6 21 M-6 21 Q-6 6 -21 6",rose,8));
    case 8: return group("translate(135 34) rotate(9)",pathD("M-8 -24 Q0 -28 8 -24 L5 5 Q0 8 -5 5Z",rose)+dot(0,19,6.5,rose))+
      pathD("M81 48 L62 31 83 33 80 13 105 46Z",gold);
    case 9: return group("translate(176 36) rotate(15)",line("M-16 -11 C-13 -35 24 -31 18 -9 Q16 -3 5 2 Q0 5 0 10","#557BEB",10)+dot(0,25,6,"#557BEB"));
    case 10: return line("M126 25 L143 25 126 42 144 42 M165 12 L188 12 165 34 189 34","#657ADD",6);
    case 11: return pair(star(23,87,.68)+star(51,38,.55,"#FF884D"))+
      pathD("M110 47 L120 17 133 17 129 30 146 30 124 56 127 42Z",gold);
    case 12: return line("M197 116 Q215 115 223 132 M198 98 Q227 97 238 123","#FF963F",7)+
      heart(102,32,.57,-13);
  }
}
function sticker(cat,n) {
  const angle=[0,-5,0,4,-6,0,2,-3,10,5,0,-6][n-1]*(cat?1:-1);
  // Keep ears and action marks inside a die-cut silhouette on either theme.
  const character=group(`rotate(${angle} 128 144)`,heads(cat)+face(cat,n));
  return svg(dieCut(character+accents(n)),512);
}

// White keyline belongs to the drawing. The sticker is transparent outside it.
function dieCut(mark) {
  const border = mark.replace(/<(path|ellipse) [^>]*\/>/g, p => {
    const width = Number((p.match(/stroke-width="([^"]+)"/) || [0,0])[1]);
    return p.replace(/ (fill|stroke|stroke-width|stroke-linecap|stroke-linejoin)="[^"]*"/g,"").replace("/>",
      ` fill="none" stroke="#FFFFFF" stroke-width="${width+7}" stroke-linecap="round" stroke-linejoin="round"/>`);
  });
  return group("translate(6.4 6.4) scale(.95)",border,mark);
}
async function render(writeAsset) {
  const bg = "#FFE343";
  monochrome();
  const fg = Buffer.from(svg(paired));
  fs.writeFileSync(path.join(icon,"Assets/Neighbors.png"),await sharp(fg).png().toBuffer());
  const mark = await sharp(fg).resize(384).flatten({background:bg}).png().toBuffer();
  writeAsset("catsdogs_mark",mark);
  const fore = await sharp(fg).resize(288).extend({top:72,bottom:72,left:72,right:72,background:"#00000000"}).png().toBuffer();
  fs.writeFileSync(path.join(android, "drawable-nodpi/catsdogs_foreground.png"),fore);
  for (const species of ["cat","dog"]) {
    for (let i=0; i<labels.length; i++) {
      const art=sticker(species==="cat",i+1);
      const png=await sharp(Buffer.from(art)).resize(384).png({compressionLevel:9}).toBuffer();
      writeAsset("sticker_"+species+"_"+String(i+1).padStart(2,"0"),png);
    }
  }
}
module.exports = {render,paired,svg,sticker,labels};
