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

// One heartbeat plotted as a signal: shared geometry for all native/web sizes.
const pulse = [[0.17,0.54],[0.32,0.54],[0.39,0.42],[0.46,0.70],[0.56,0.29],[0.65,0.54],[0.82,0.54]];
const grid = [[[0.17,0.26],[0.17,0.79]],[[0.17,0.79],[0.84,0.79]],[[0.34,0.27],[0.34,0.79]],[[0.51,0.27],[0.51,0.79]],[[0.68,0.27],[0.68,0.79]]];
const points = pulse.map(([x,y])=>`${x*1024},${y*1024}`).join(" ");
const accent = pulse.slice(2,6).map(([x,y])=>`${x*1024},${y*1024}`).join(" ");
const gridPath = grid.map(([a,b])=>`M${a[0]*1024} ${a[1]*1024}L${b[0]*1024} ${b[1]*1024}`).join("");
const svg = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024"><rect width="1024" height="1024" fill="#0e192c"/><path d="${gridPath}" stroke="#29483f" stroke-width="3" fill="none"/><polyline points="${points}" stroke="#f2e8d4" stroke-width="48" fill="none" stroke-linecap="round" stroke-linejoin="round"/><polyline points="${accent}" stroke="#ffa65b" stroke-width="48" fill="none" stroke-linecap="round" stroke-linejoin="round"/><circle cx="839.68" cy="552.96" r="29" fill="#ffa65b"/></svg>`;
function distance(x,y,a,b) {
  const dx=b[0]-a[0],dy=b[1]-a[1];
  const t=Math.max(0,Math.min(1,((x-a[0])*dx+(y-a[1])*dy)/(dx*dx+dy*dy)));
  return Math.hypot(x-a[0]-t*dx,y-a[1]-t*dy);
}
function png(width, height) {
  const raw = Buffer.alloc((width * 3 + 1) * height);
  const samples = [[0.25,0.25],[0.75,0.25],[0.25,0.75],[0.75,0.75]];
  for(let y=0;y<height;y++) {
    const row=y*(width*3+1);raw[row]=0;
    for(let x=0;x<width;x++) {
      const rgb=[0,0,0];
      for(const [sx,sy] of samples) {
        const u=(x+sx)/width,v=(y+sy)/height;
        let ink=[14,25,44];
        if(grid.some(([a,b])=>distance(u,v,a,b)<=1.5/1024))ink=[41,72,63];
        let base=false,highlight=false;
        for(let i=0;i<pulse.length-1;i++) {
          if(distance(u,v,pulse[i],pulse[i+1])<=24/1024) {base=true;if(i>=2&&i<=4)highlight=true;}
        }
        if(base)ink=highlight?[255,166,91]:[242,232,212];
        if(Math.hypot(u-0.82,v-0.54)<=29/1024)ink=[255,166,91];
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
