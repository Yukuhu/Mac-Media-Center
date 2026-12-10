// German (D12): every string the page shows comes from de.js, and none of English's is left over.
import { expect, GRACE_MS, test } from './fixtures.mjs';

/** The page's own string tables, as the browser loads them. */
async function strings(page) {
  return page.evaluate(async () => {
    const [en, de] = await Promise.all([import('./js/strings/en.js'), import('./js/strings/de.js')]);
    return { en: en.default, de: de.default };
  });
}

/** Expects none of the English strings that German says differently (without their placeholders) on the page. */
async function expectNoEnglish(page) {
  const { en, de } = await strings(page);
  const englishOnly = Object.keys(en)
    .filter((key) => en[key] !== de[key])
    .flatMap((key) => en[key].split(/\{\w+\}/))
    .map((part) => part.trim())
    .filter((part) => part.length > 3);
  expect(englishOnly.length).toBeGreaterThan(20);
  const text = await page.locator('body').innerText();
  for (const part of englishOnly) expect(text, `English left over: “${part}”`).not.toContain(part);
}

test.describe('in German', () => {
  test.use({ simArgs: ['--language', 'de'] });

  test('before pairing', async ({ home, page }) => {
    const { de } = await strings(page);
    await expect(page.locator('html')).toHaveAttribute('lang', 'de');
    await expect(home.nowPlaying).toHaveText(de['nowPlaying.none']);
    await expect(home.statusText).toHaveText(de['status.unpaired']);
    await expect(home.heroTitle).toHaveText(de['pair.title']);
    await expect(home.pairCard.locator('.card-title')).toHaveText('Mit Home Control koppeln');
    await expect(home.tiles.last()).toHaveText('Einstellungen');
    await expectNoEnglish(page);

    await home.press('Enter');
    await expect(home.panelTitle).toHaveText(de['pairHelp.title']);
    await expect(page.locator('#panel-back')).toHaveText('Zurück');
    await expectNoEnglish(page);
  });

  test('the hero, Settings, the unpair dialog and the unreachable notice', async ({ home, page }) => {
    const { de } = await strings(page);
    await home.pauseClock();
    await home.change({ command: 'home', paired: true });
    await expect(home.statusText).toHaveText(de['status.connecting']);
    await home.run(GRACE_MS);
    await expect(home.notice).toContainText('Home Control ist nicht erreichbar');
    await expect(home.notice).toContainText('Die Apps funktionieren weiterhin.');
    await home.press('ArrowRight');
    await home.run(1_000);
    await expect(home.heroLine).toHaveText('Öffnet die Website von YouTube');
    await expectNoEnglish(page);

    await home.press('ArrowRight', 'ArrowRight', 'ArrowRight', 'ArrowRight', 'Enter');
    await expect(home.settingsTitle).toHaveText('Einstellungen');
    await expect(home.settings).toContainText(de['settings.status.unreachable']);
    await expect(home.settings).toContainText('Bildschirm bei Inaktivität ausschalten');
    await expectNoEnglish(page);
    await home.press('Enter');
    await expect(home.dialog).toContainText('Home Control entkoppeln?');
    await expect(home.dialogFocused).toHaveText('Abbrechen');
    await expectNoEnglish(page);
  });
});

test('the language follows mmc-sim while the page is open', async ({ home, sim, page }) => {
  await expect(home.nowPlaying).toHaveText('Nothing playing');
  sim.send({ command: 'home', language: 'de' });
  await expect(home.nowPlaying).toHaveText('Es läuft nichts');
  await expect(page.locator('html')).toHaveAttribute('lang', 'de');
  sim.send({ command: 'home', language: 'en' });
  await expect(home.nowPlaying).toHaveText('Nothing playing');
});
