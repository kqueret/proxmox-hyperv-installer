// Screenshots of the PVE web UI + VM/CT consoles. env: PVE_URL, PVE_PW, PVE_NODE
const { chromium } = require('playwright');
const U = process.env.PVE_URL, PW = process.env.PVE_PW, N = process.env.PVE_NODE || 'proxmox';
(async () => {
  const b = await chromium.launch();
  const p = await b.newPage({ ignoreHTTPSErrors: true, viewport: { width: 1600, height: 900 } });
  await p.goto(U + '/');
  await p.waitForSelector('input[name=username]', { timeout: 60000 });
  await p.fill('input[name=username]', 'root'); await p.fill('input[name=password]', PW);
  await p.keyboard.press('Enter'); await p.waitForTimeout(6000);
  const ok = p.locator('.x-window .x-btn:has-text("OK")'); if (await ok.count()) await ok.first().click();
  await p.waitForTimeout(1000);
  const n = p.locator(`.x-tree-node-text:has-text("${N}")`); if (await n.count()) await n.first().click();
  await p.waitForTimeout(5000);
  await p.screenshot({ path: '/out/ui.png' });
  for (const [name, q] of [['vm', `?console=kvm&novnc=1&vmid=200&vmname=vm&node=${N}&resize=off`],
                           ['ct', `?console=lxc&xtermjs=1&vmid=100&vmname=ct&node=${N}`]]) {
    await p.setViewportSize({ width: 1100, height: 700 });
    await p.goto(U + '/' + q); await p.waitForTimeout(8000);
    if (name === 'ct') { await p.keyboard.press('Enter'); await p.waitForTimeout(3000); }
    await p.screenshot({ path: `/out/console-${name}.png` });
  }
  await b.close();
})().catch(e => { console.error(e); process.exit(1); });
