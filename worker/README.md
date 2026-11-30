# Game list votes

The vote service behind the game list page: a Cloudflare Worker with a D1
database, both on Cloudflare's free plan. Voting needs no account. A vote
below Playable must say what goes wrong: the kinds of problem, where in the
game and what happens (Boots: how far and what was seen).

```
npx wrangler d1 create nintendo-ds-game-list      # put the id in wrangler.toml
npx wrangler d1 execute nintendo-ds-game-list --remote --file schema.sql
npx wrangler secret put SALT                      # any long random text
npx wrangler deploy
```

Then check `VOTES` in `docs/compat.js` is the worker's address.
`node tools/compat_page/serve.mjs` serves the page with this worker on an
in-memory database to try it locally first.
