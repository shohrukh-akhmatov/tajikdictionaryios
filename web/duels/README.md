# Zabonomuz duel board

Open [public/index.html](public/index.html) directly for an offline preview. Sample calls, aliases and medals are fictional and held in memory. Changing the interface language leaves gameplay in English. Use the Champions tab for recent weekly results. Run `node test.cjs` to exercise the page logic with test data. This test does not render a browser.

## Hosting and live data

The page is self-contained. The Firebase Hosting configuration is scoped to a dedicated target named `word-duels`. Only `public/` is web content. Neither a production project nor a live data source is configured. Preserve the existing weekly challenge decoder and other app routes on any shared host.

For a live build, set the HTML root's `data-source` to `live` only after the following two endpoints work over HTTPS. A failed live request never creates a fictional player. The preview can be opened explicitly with `?demo`.

- `GET /api/duels/calls` must be a same-origin authenticated handler. Add its hosting rewrite after the Firebase service exists. Validate the session, age eligibility, blocks in both directions, game compatibility, consent and server expiry before returning any rows. Allow up to 100 currently open calls in a bounded snapshot. Return 401 or 403 for ineligible visitors and send `Cache-Control: private, no-store`. Never put credentials, invite codes or player IDs into the URL or response. Each row carries a short-lived opaque call reference, an approved alias, a coarse public level band and a relative sorting bucket. Times are UTC epoch milliseconds. The example is a schema fixture, with timestamps to replace.
- `GET /champions.json` is a public, cacheable snapshot with up to 104 recent weeks. Generate it from finalized, consented awards once per weekly event. Use the Monday UTC date and one to three approved aliases in medal order. Keep identities, individual words and match records out of the file. Publish an empty weeks array before the first event. No direct database reads from the webpage are required for medals.

```json
{"calls":[{"id":"call_f4Kr59","alias":"Snow Fox","language":"en","level":"B1","format":"classic","turnSeconds":30,"status":"open","created":1797793200000,"expires":1797795000000,"distance":1}]}
```

```json
{"weeks":[{"week":"2026-12-14","winners":["Golden Eagle","Arctic Wolf","Green Finch"]}]}
```

The live page reads a snapshot on load or explicit refresh. It hides expired calls locally and clears the remaining list after one minute until refreshed. It does not subscribe to all players or maintain presence. The app button opens `zabonomuz://duels` in a compatible iOS build, without joining or starting a match. Public challenge references must never be sent to the existing private-invite URL. Posting, reserving a specific live call and the two-player ready check still require an authenticated app and backend implementation. No demonstration action writes to the network.
