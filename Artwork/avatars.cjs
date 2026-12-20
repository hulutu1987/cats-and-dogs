// Original portraits for the two mobile clients. Portrait IDs are permanent,
// independent of a user's affinity. Render once so the shipped bytes match.
const fs = require('node:fs'), path = require('node:path'), sharp = require('sharp');
const root = path.resolve(__dirname, '..');
const ink='#29233A', cream='#FFF8E7', dark='#39334B', pink='#FF948B', white='#fff', red='#F45855', blue='#476CE4', mint='#21B395', gold='#FFBD32';
const pathD=(d,f='none',w=0,c=ink)=>`<path d="${d}" fill="${f}" stroke="${c}" stroke-width="${w}"/>`;
const line=(d,w=5,c=ink)=>pathD(d,'none',w,c);
const oval=(x,y,a,b,f,w=0,c=ink)=>`<ellipse cx="${x}" cy="${y}" rx="${a}" ry="${b}" fill="${f}" stroke="${c}" stroke-width="${w}"/>`;
const dot=(x,y,r,c,w=0)=>oval(x,y,r,r,c,w);
const at=(x,y,a,s,art)=>`<g transform="translate(${x} ${y}) rotate(${a}) scale(${s})">${art}</g>`;
const flip=a=>`<g transform="translate(256 0) scale(-1 1)">${a}</g>`;
const pair=a=>a+flip(a);
const glint=(x,y,s,c=cream)=>at(x,y,0,s,pathD('M0 -15 Q2 -2 13 0 Q2 2 0 15 Q-2 2 -13 0 Q-2 -2 0 -15',c));
const star=(x,y,s,c=gold)=>at(x,y,-10,s,pathD('M0 -17 L6 -7 17 -5 9 4 10 16 0 11 -11 16 -9 4 -17 -5 -6 -7Z',c,3.6));
const flower=(x,y,s,c)=>at(x,y,10,s,Array.from({length:5},(_,i)=>at(0,0,i*72,1,oval(0,-12,10,13,c,3.5))).join('')+dot(0,0,8,gold,3));
const accents={
  leaf: line('M125 64 Q130 40 143 34',5)+pathD('M129 51 Q97 58 92 28 Q125 25 129 51Z','#9CE565',4)+pathD('M132 47 Q133 14 168 21 Q164 48 132 47Z','#43CD87',4),
  bloom: flower(193,74,1.05,'#FFFDF3')+flower(166,67,.63,'#FF8DA6'),
  bow: at(176,64,17,1,pathD('M0 0 Q-27 -30 -32 -13 Q-41 22 -26 19 L0 6 Q30 30 32 12 Q39 -25 22 -18Z','#FF5276',5)+dot(0,0,10,'#FF90A2',4)),
  crown: at(125,48,-8,1,pathD('M-29 18 L-39 -17 -16 -5 0 -27 16 -5 38 -17 29 18Z','#FFD945',5)+line('M-27 10 H28',5,'#E99723')+dot(0,-2,6,'#FF5875',2.5)),
  cap: at(115,53,-11,1,line('M-2 -17 Q-9 -27 1 -31',6)+pathD('M-60 9 Q-73 -7 -35 -22 Q5 -37 43 -17 Q78 2 48 17 Q-7 27 -60 9Z',red,5)+pathD('M-54 10 Q7 4 50 16 L47 24 Q-8 17 -55 20Z','#BA394C',4)+line('M-42 -9 L-30 -13',5,'#FFA278')),
  specs: pair(oval(89,127,31,30,'none',5)+line('M57 121 L45 116',5)+line('M67 115 L73 108',4,white))+line('M120 124 Q128 117 136 124',5),
  phones: line('M38 145 C-2 -6 249 -6 218 145',17)+line('M38 145 C-2 -6 249 -6 218 145',7,'#8361FF')+pair(at(33,135,-6,1,pathD('M-4 -30 Q11 -33 13 -21 L13 21 Q12 34 -4 30 C-26 25 -25 -26 -4 -30Z','#8064E9',5)+line('M4 -21 L4 21',6,'#B999FF'))),
  sailor: at(126,47,5,.91,pathD('M-43 22 L-59 -11 Q0 -36 59 -11 L43 22Z',cream,5)+pathD('M-46 10 H46 L43 23 H-43Z',blue,4)+star(0,-4,.7)),
  shades: pair(pathD('M48 109 Q81 104 120 110 L116 129 C111 155 66 155 58 130Z','#393652',5)+line('M72 128 L83 116 M83 133 L95 120',4,'#8AE0ED'))+line('M118 116 Q128 111 138 116',6),
  orange: dot(131,47,22,'#FF9027',4)+line('M118 43 Q119 38 124 37',5,'#FFE594')+pathD('M133 27 Q140 6 162 15 Q158 32 133 27Z','#62D48C',4),
  heart: at(190,71,15,1,pathD('M0 19 C-40 -1 -11 -25 0 -10 C13 -26 39 -2 0 19Z','#FF4F67',4)),
  none:''
};
// Background, fur, second fur, pattern, headwear, expression, collar, tilt, ear type.
const cats=[
 ['#FFD450',dark,dark,'plain','none','wink',red,-5],
 ['#8BDCCF','#FFA345','#CE6329','tabby','leaf','laugh',blue,4],
 ['#FFABBC',cream,'#F38F3C','calico','bloom','happy','#EE5576',-6],
 ['#B8ACFE','#999FC8','#616689','tabby','specs','open','#FFD251',0],
 ['#87CEFE',cream,cream,'plain','cap','wink',red,6],
 ['#FFB987','#FFE4C7','#725144','mask','bow','open','#E94574',-4],
 ['#A6DBFF',dark,cream,'tux','sailor','laugh',blue,1],
 ['#B4E586','#E58043','#A13C23','tabby','shades','grin',mint,-5],
 ['#FFADC7','#7F6DB7','#564783','tux','phones','sleep','#7956D4',4],
 ['#8ADBE7',cream,'#F4AD52','patch','crown','open','#F96A5C',-3]
];
const dogs=[
 ['#FFC750',cream,dark,'plain','none','reverse',blue,4,'flop'],
 ['#86DCC6','#F79B45','#BE6328','shiba','none','laugh',red,-5,'point'],
 ['#BDB1FD','#B26A44','#80432D','poodle','bloom','happy','#FFBC37',-4,'curly'],
 ['#FFABC6',cream,dark,'patch','heart','open',mint,5,'flop'],
 ['#A9DDFD','#8595B1','#576283','husky','none','grin','#FF6461',0,'point'],
 ['#B5E496','#FFC567','#DE8534','plain','phones','sleep','#7676EC',-5,'flop'],
 ['#FFAD79',dark,'#BB7245','tan','specs','open','#FFB43E',3,'point'],
 ['#FFE38D',cream,'#F1E9D8','poodle','orange','happy',mint,4,'curly'],
 ['#97D8FF','#D58042','#854327','tux','sailor','wink',blue,-6,'flop'],
 ['#FEA2AA','#FFE5B6','#825141','mask','shades','grin','#F0545E',5,'flop']
];
function portrait(cat, cfg){
 const [bg,fur,patch,pattern,extra,mood,collar,tilt,ear]=cfg;
 const outline=cat?'M36 107 Q31 64 46 30 Q53 21 93 61 Q128 52 163 61 Q203 21 210 30 Q225 64 220 107 C252 183 193 213 128 213 C63 213 4 183 36 107Z':
 ear==='point'?'M35 118 Q29 58 50 29 Q61 19 94 61 Q128 54 162 61 Q195 19 206 29 Q227 58 221 118 C239 186 187 213 128 213 C69 213 17 186 35 118Z':
 'M34 139 C34 77 68 47 128 47 C188 47 222 77 222 139 C232 197 169 213 128 213 C87 213 24 197 34 139Z';
 const chest=pathD('M49 265 Q58 186 128 186 Q198 186 207 265',fur,6)+oval(128,268,45,60,cream);
 const bib=pathD('M64 187 L74 222 Q95 232 128 248 Q161 232 182 222 L192 187Z',collar,5)+star(128,224,.74);
 const inner=pair(pathD('M48 87 Q47 63 54 48 Q62 50 80 71 Q62 76 48 87Z',pink,2.8));
 const patterns={
  plain:'',tabby:pair(pathD('M85 39 Q94 105 105 68 L106 38Z',patch)+pathD('M22 131 Q75 137 40 144 L16 145 M24 158 Q82 156 36 172 L25 175',patch))+pathD('M115 44 Q128 127 141 44Z',patch),
  calico:pathD('M0 20 L115 22 Q119 116 27 129Z',patch)+pathD('M149 26 Q126 102 240 124 L229 16Z',dark),
  tux:pathD('M32 188 Q44 157 83 151 C120 146 100 92 128 91 C156 92 136 146 173 151 Q212 157 224 188 L224 233 H32Z',cream),
  patch:oval(85,86,44,65,patch),
  mask:pathD('M78 87 Q94 78 128 91 Q162 78 178 87 Q207 99 188 144 Q166 192 128 193 Q90 192 68 144 Q49 99 78 87Z',patch),
  shiba:pathD('M18 155 C58 122 88 177 111 147 Q128 126 145 147 C168 177 198 122 238 155 L236 239 H20Z',cream)+pair(oval(89,94,12,7,cream)),
  husky:pathD('M18 149 C43 151 50 68 87 89 Q110 95 128 127 Q146 95 169 89 C206 68 213 151 238 149 V239 H17Z',cream)+pair(pathD('M40 105 L72 81 L43 37Z',patch)),
  tan:pair(oval(85,94,15,9,patch)+oval(64,165,25,23,patch)),
  poodle:''
 };
 const flap=ear==='flop'?pathD('M75 63 C38 33 5 91 13 145 C17 163 43 167 50 137 Q59 99 75 83 Q83 74 75 63Z',patch,5.7)+line('M30 97 Q35 79 47 76',5,'#FFFFFF55'):
 ear==='curly'?pathD('M66 63 Q33 47 29 82 Q5 88 19 112 Q2 135 27 144 Q25 168 53 158 Q60 121 75 81Z',patch,5.7):'';
 const curls=ear==='curly'?pathD('M54 91 C35 74 59 49 73 54 C79 27 105 35 112 41 Q128 19 149 40 Q182 30 184 57 C213 54 216 90 195 93 Q172 108 161 89 Q134 110 113 92 Q93 107 81 91 Q62 99 54 91Z',fur,5):'';
 const bibbed=['tux','tan','mask','shiba','husky'].includes(pattern);
 const face=pathD(outline,fur)+`<g clip-path="url(#head)">`+patterns[pattern]+pathD('M18 147 C47 218 207 219 238 147 V225 H18Z','#4328381A')+'</g>'+pathD(outline,'none',6)+((cat||ear==='point')?inner:'')+pair(flap)+curls;
 const eyes=[0,1].map(i=>{
   const x=i?167:89, light=fur===dark && !['husky'].includes(pattern)||pattern==='mask'||(pattern==='patch'&&!i&&patch===dark)||fur==='#7F6DB7',c=light?cream:ink;
   if(mood==='sleep')return at(x,125,0,1,line('M-14 0 Q0 17 14 0',7,c));
   if(mood==='wink'&&!i||mood==='reverse'&&i||['happy','laugh'].includes(mood))return at(x,126,0,1,line('M-14 4 Q0 -16 14 4',8,c));
   return oval(x,126,12.5,18,c)+dot(x-3.5,120,4.1,light?dark:white);
 }).join('');
 const muzzleColor=cat?cream:(pattern==='tan'?'#F9BD78':cream);
 const muzzle=cat?'':oval(128,162,37,30,muzzleColor);
 const lip=cat&&fur===dark&&!bibbed?cream:ink;
 const tongue=!cat||['laugh','grin'].includes(mood)?pathD('M113 166 Q128 171 143 166 C146 201 110 201 113 166Z','#FF7884',4.5,lip):'';
 const mouth=tongue+line('M107 163 Q113 176 128 164 Q143 176 149 163 M128 154 V164',5.2,lip)+
  (cat?pathD('M120 151 Q116 145 128 145 Q140 145 136 151 L128 157Z',pink,3,lip):pathD('M112 149 Q111 139 128 139 Q145 139 144 149 Q142 158 128 161 Q114 158 112 149Z',ink)+oval(123,145,5,2.5,'#857D88'));
 const cheeks=pair(oval(68,151,13,7,'#FF8C8D')+(cat?line('M25 152 L48 157 M29 174 L50 169',4.7,fur===dark?cream:ink):''));
 const body=chest+bib+at(128,132,tilt,1,at(-128,-132,0,1,face+eyes+cheeks+muzzle+mouth+accents[extra]));
 return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 256 256" width="512" height="512" stroke-linecap="round" stroke-linejoin="round"><defs><clipPath id="head">${pathD(outline,'#fff')}</clipPath></defs><rect width="256" height="256" fill="${bg}"/>${oval(128,265,174,122,'#FFFFFF38')+glint(28,35,.7)+glint(224,194,.9)+glint(231,49,.5)+dot(28,208,4,cream)+body}</svg>`;
}
async function generate(){
 const out=path.join(root,'Android/app/src/main/res/drawable-nodpi');
 fs.mkdirSync(out,{recursive:true});
 const sheet=[];
 for(const [i,cfg] of [...cats,...dogs].entries()){
   const id='avatar_'+(i<10?'cat_':'dog_')+String(i%10+1).padStart(2,'0');
   const art=await sharp(Buffer.from(portrait(i<10,cfg))).resize(320,320).flatten().png({compressionLevel:9}).toBuffer();
   fs.writeFileSync(path.join(out,id+'.png'),art);
   const set=path.join(root,'iOS/CatsAndDogs/Assets.xcassets',id+'.imageset');
   fs.mkdirSync(set,{recursive:true});
   fs.writeFileSync(path.join(set,id+'.png'),art);
   fs.writeFileSync(path.join(set,'Contents.json'),JSON.stringify({images:[{filename:id+'.png',idiom:'universal'}],info:{author:'xcode',version:1}},null,2)+'\n');
   const thumb=await sharp(art).resize(194).ensureAlpha().composite([{input:Buffer.from('<svg width="194" height="194"><rect width="194" height="194" rx="41" fill="white"/></svg>'),blend:'dest-in'}]).png().toBuffer();
   sheet.push({input:thumb,left:24+(i%5)*212,top:24+Math.floor(i/5)*212+(i>=10?16:0)});
 }
 const qa=path.join(root,'build','avatars');fs.mkdirSync(qa,{recursive:true});
 await sharp({create:{width:1090,height:894,channels:3,background:'#F6F5FC'}}).composite(sheet).png().toFile(path.join(qa,'portraits.png'));
}
generate().catch(error=>{console.error(error);process.exitCode=1;});
