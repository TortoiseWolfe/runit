import { expect, test } from '@playwright/test';

import { open } from './helpers';

/**
 * "No code? Try the demo party" -- the door for a stranger from the website (.TECH No Excuses).
 *
 * `?demo=1` boots `demoSeed`: no event on screen, and an event that only the demo code reaches.
 * That is the cold visitor, so the button has to work from the screen a cold visitor sees.
 *
 * WHAT THESE PROVE AND WHAT THEY CANNOT. They prove the button joins through the ordinary join
 * path and lands on Chat, that the name was not typed by the person, and that the button is
 * not on screen once there is an invitation to answer. They cannot prove what a stranger is
 * allowed to do once inside -- that is the database's rule (`demo_reset`, lane E), and a fixture
 * agreeing with itself is not that.
 */
test.describe('the demo party door', () => {
  test('joins with no code and no typing, and lands on Chat', async ({ page }, testInfo) => {
    const scheme = testInfo.project.name as 'dark' | 'light';
    await open(page, scheme, '/join?demo=1');

    // Nothing typed: the code field and the name field are both empty when the button is used.
    await expect(page.getByTestId('join-code')).toHaveValue('');
    await expect(page.getByTestId('join-nickname')).toHaveValue('');

    await page.getByTestId('join-try-demo').click();
    await expect(page.getByTestId('chat-feed')).toBeVisible();
  });

  test('the name the stranger is given reads Guest and four digits', async ({ page }, testInfo) => {
    const scheme = testInfo.project.name as 'dark' | 'light';
    await open(page, scheme, '/join?demo=1');
    await page.getByTestId('join-try-demo').click();
    await expect(page.getByTestId('chat-feed')).toBeVisible();
    await expect(page.getByText(/Guest \d{4}/).first()).toBeVisible();
  });

  test('is not drawn over an invitation, which has its own way in', async ({ page }, testInfo) => {
    const scheme = testInfo.project.name as 'dark' | 'light';
    await open(page, scheme, '/join?invited=1&code=SR1017');
    await expect(page.getByTestId('join-try-demo')).toHaveCount(0);
  });
});
