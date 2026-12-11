import { mkdirSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { deflateSync } from "node:zlib";

const root = process.cwd();
const iconDir = join(root, "apps/mobile/ios/Resources/Assets.xcassets/AppIcon.appiconset");
const webDir = join(root, "apps/web/public");

const icons = [
  ["Icon-20@1x.png", 20],
  ["Icon-20@2x.png", 40],
  ["Icon-20@3x.png", 60],
  ["Icon-29@1x.png", 29],
  ["Icon-29@2x.png", 58],
  ["Icon-29@3x.png", 87],
  ["Icon-40@1x.png", 40],
  ["Icon-40@2x.png", 80],
  ["Icon-40@3x.png", 120],
  ["Icon-60@2x.png", 120],
  ["Icon-60@3x.png", 180],
  ["Icon-76@1x.png", 76],
  ["Icon-76@2x.png", 152],
  ["Icon-83.5@2x.png", 167],
  ["Icon-1024.png", 1024],
  ["Icon-watch-48.png", 48],
  ["Icon-watch-55.png", 55],
  ["Icon-watch-58.png", 58],
  ["Icon-watch-87.png", 87],
  ["Icon-watch-80.png", 80],
  ["Icon-watch-88.png", 88],
  ["Icon-watch-100.png", 100],
  ["Icon-watch-172.png", 172],
  ["Icon-watch-196.png", 196],
  ["Icon-watch-216.png", 216]
];

const crcTable = new Uint32Array(256);
for (let n = 0; n < 256; n += 1) {
  let c = n;
  for (let k = 0; k < 8; k += 1) {
    c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
  }
  crcTable[n] = c >>> 0;
}

function crc32(buffer) {
  let c = 0xffffffff;
  for (const byte of buffer) {
    c = crcTable[(c ^ byte) & 0xff] ^ (c >>> 8);
  }
  return (c ^ 0xffffffff) >>> 0;
}

function chunk(type, data) {
  const typeBuffer = Buffer.from(type);
  const length = Buffer.alloc(4);
  const crc = Buffer.alloc(4);
  length.writeUInt32BE(data.length, 0);
  crc.writeUInt32BE(crc32(Buffer.concat([typeBuffer, data])), 0);
  return Buffer.concat([length, typeBuffer, data, crc]);
}

function lerp(a, b, t) {
  return Math.round(a + (b - a) * t);
}

// The monogram is shared by every platform. Keep its silhouette legible at 20px.
const outerPath = "M280 240H539C659 240 732 320 732 418C732 493 691 552 620 577L770 760H630L489 596H396V760H280Z";
const innerPath = "M396 345V493H535C586 493 617 463 617 420C617 376 585 345 535 345Z";
const legPath = "M489 596L620 577L770 760H630Z";
function curve(a,b,c,d) {
  return Array.from({length:33},(_,i)=>{const t=i/32,u=1-t;return [0,1].map(k=>u*u*u*a[k]+3*u*u*t*b[k]+3*u*t*t*c[k]+t*t*t*d[k]);});
}
const outer = [[280,240],[539,240],...curve([539,240],[659,240],[732,320],[732,418]),...curve([732,418],[732,493],[691,552],[620,577]),[770,760],[630,760],[489,596],[396,596],[396,760],[280,760]];
const inner = [[396,345],[396,493],[535,493],...curve([535,493],[586,493],[617,463],[617,420]),...curve([617,420],[617,376],[585,345],[535,345])];
const leg = [[489,596],[620,577],[770,760],[630,760]];
function contains(points,x,y) {
  let inside=false;
  for(let i=0,j=points.length-1;i<points.length;j=i++) {
    const [xi,yi]=points[i],[xj,yj]=points[j];
    if((yi>y)!==(yj>y)&&x<(xj-xi)*(y-yi)/(yj-yi)+xi)inside=!inside;
  }
  return inside;
}
const svg = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024"><rect width="1024" height="1024" fill="#0e192c"/><g transform="translate(-112 -112) scale(1.22)"><path d="${outerPath}${innerPath}" fill="#f2e8d4" fill-rule="evenodd"/><path d="${legPath}" fill="#ffa65b"/></g></svg>`;
function png(width, height) {
  const raw = Buffer.alloc((width * 3 + 1) * height);
  const samples = [[0.25,0.25],[0.75,0.25],[0.25,0.75],[0.75,0.75]];
  for(let y=0;y<height;y++) {
    const row=y*(width*3+1);raw[row]=0;
    for(let x=0;x<width;x++) {
      const rgb=[0,0,0];
      for(const [sx,sy] of samples) {
        const u=((x+sx)/width*1024+112)/1.22,v=((y+sy)/height*1024+112)/1.22;
        const ink=contains(leg,u,v)?[255,166,91]:contains(outer,u,v)&&!contains(inner,u,v)?[242,232,212]:[14,25,44];
        for(let c=0;c<3;c++)rgb[c]+=ink[c]/samples.length;
      }
      for(let c=0;c<3;c++)raw[row+1+x*3+c]=Math.round(rgb[c]);
    }
  }

  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(width, 0);
  ihdr.writeUInt32BE(height, 4);
  ihdr[8] = 8;
  // App Store icons must not contain an alpha channel, even if fully opaque.
  ihdr[9] = 2;
  ihdr[10] = 0;
  ihdr[11] = 0;
  ihdr[12] = 0;

  return Buffer.concat([
    Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
    chunk("IHDR", ihdr),
    chunk("IDAT", deflateSync(raw)),
    chunk("IEND", Buffer.alloc(0))
  ]);
}

function writePng(path, size) {
  mkdirSync(dirname(path), { recursive: true });
  writeFileSync(path, png(size, size));
}

for (const [name, size] of icons) {
  writePng(join(iconDir, name), size);
}

writePng(join(webDir, "favicon.png"), 64);
writePng(join(webDir, "apple-touch-icon.png"), 180);

console.log(`Generated ${icons.length + 2} Robur icons.`);

writeFileSync(join(webDir, "robur-mark.svg"), svg);
writeFileSync(join(root, "infra/keycloak/themes/robur/login/resources/img/robur.svg"), svg);
const markDir=join(root,"apps/mobile/ios/Resources/Assets.xcassets/BrandMark.imageset");
writePng(join(markDir,"BrandMark.png"),256);
writeFileSync(join(markDir,"Contents.json"),JSON.stringify({images:[{filename:"BrandMark.png",idiom:"universal"}],info:{author:"xcode",version:1}},null,2)+"\n");
