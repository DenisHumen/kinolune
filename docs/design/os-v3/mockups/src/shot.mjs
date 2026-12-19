import { chromium } from 'index.mjs';
import fs from 'fs';
const root = 'docs/design/os-v3/mockups';
const only = process.argv.slice(2);
let list = [];
for (const f of ['tv.json','os.json']) if (fs.existsSync(`${root}/src/${f}`)) list.push(...JSON.parse(fs.readFileSync(`${root}/src/${f}`)));
if (only.length) list = list.filter(x => only.some(o => x[0].startsWith(o)));
const b = await chromium.launch();
for (const [name,w,h] of list) {
  const p = await b.newPage({ viewport: { width: w, height: h }, deviceScaleFactor: 1 });
  await p.goto(`file://${root}/${name}.html`); await p.waitForTimeout(250);
  await p.screenshot({ path: `${root}/png/${name}.png` }); await p.close();
}
await b.close(); console.log(list.length, 'shots');
