# Challenge landing page

Static, zero-server page that decodes a Challenge Code v1 from `?c=` (spec: `shared/spec/WEEKLY_CHALLENGES.md` §6).

## Deploy to GitHub Pages
1. Push this folder, then open the repo's **Settings → Pages**.
2. Choose **Deploy from a branch**, branch `main`, folder `/docs`.
3. Serve at `https://<user>.github.io/<repo>/challenge-landing/` (identical copy in both app repos — publish either).

## Link format
`https://<user>.github.io/<repo>/challenge-landing/?c=TJ1-20RG-TWQ0-610N-8JHZ-KHJT-C5S6-JVK1-1D8Z`

Replace `APP_STORE_URL`, `GOOGLE_PLAY_URL`, `RUSTORE_URL` placeholders at the top of the inline script before publishing.
(Optional: copy `index.html` into any static host — no build step, no server.)
