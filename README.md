# 🍺 Tapster: price feeds on tap for gno.land

**Staked, slashable price feeds that any realm can read for free.**

**Live:** [tapster-gno.vercel.app](https://tapster-gno.vercel.app) · [oracle on gnoweb](https://onyx.testnets.gno.land/r/g1wdkzlexhwjvltvzkfmexyrm6jf5syzrrg0ymzy/tapster/v0) · [Last Call](https://onyx.testnets.gno.land/r/g1wdkzlexhwjvltvzkfmexyrm6jf5syzrrg0ymzy/lastcall/v0) · [Tab](https://onyx.testnets.gno.land/r/g1wdkzlexhwjvltvzkfmexyrm6jf5syzrrg0ymzy/tab/v0)

gno.land has a DEX, wallets, DAOs and plenty of escrow apps, but no general price oracle. Anything that wants to charge in dollars, lend against collateral, trigger a stop-loss or settle a bet on a price has to trust one off-chain operator, or not get built. Tapster fills that gap with a small, readable oracle built the Gno way: the rules are the source code, and the realm renders its own dashboard on gnoweb.

| | |
|---|---|
| Oracle realm | `gno.land/r/g1wdkzlexhwjvltvzkfmexyrm6jf5syzrrg0ymzy/tapster/v0` |
| Math package | `gno.land/p/g1wdkzlexhwjvltvzkfmexyrm6jf5syzrrg0ymzy/tapmath/v0` |
| Consumer: Last Call | `gno.land/r/g1wdkzlexhwjvltvzkfmexyrm6jf5syzrrg0ymzy/lastcall/v0` |
| Consumer: Tab | `gno.land/r/g1wdkzlexhwjvltvzkfmexyrm6jf5syzrrg0ymzy/tab/v0` |
| Network | Onyx testnet (`onyx-1`) |
| Feeds | GNOT-USD, BTC-USD, ETH-USD, XAU-USD (gold) |


![Tapster web app](docs/screenshots/web-feeds.png)

## How it works

1. **Stake.** A reporter stakes at least 1 GNOT with `Stake`.
2. **Report.** Each feed runs in fixed rounds (5 minutes by default). Reporters submit one price per round with `Submit`.
3. **Aggregate.** When a round closes, the answer is the **stake-weighted median** of the reports. Moving it requires controlling half of the staked weight, so influence costs stake.
4. **Reward.** Reporters within 1% of the answer are paid from the feed's reward pool. Anyone can top up a pool with `Fund`.
5. **Slash.** Reporters more than 5% away lose 5% of their stake, which goes into the reward pool. Honest reporters are paid by dishonest ones.
6. **Read.** Any realm calls `PriceFresh` or `MustPriceFresh` for free and refuses stale data.

Rounds close lazily: the first report of a new round finalizes the previous one, and anyone can call `Finalize`. There is no keeper to trust and nothing runs off-chain except the reporters themselves.

### Safety properties

- **Payment guard.** Every function that accepts GNOT checks `cur.Previous().IsUserCall()` together with `OriginSend()`, following the Gno security guide, so an intermediate realm or a `maketx run` script cannot fake a payment. Regression tests cover both attack shapes.
- **No escape from a bad report.** Exiting starts an unbonding period, and stake stays slashable during it. `Withdraw` first settles any finished round that holds the reporter's report, and refuses while one is still open.
- **Bounded admin.** The admin can add feeds and tune parameters, but slashing is hard-capped at 20% per report, tolerance must stay below the outlier threshold, and the admin can never move anyone's stake.
- **No pointer leaks.** All exported reads return plain values. State lives in unexported `avl` trees.
- **Deterministic integer math.** `tapmath` has no floats. Unit conversions round in the payer-safe direction and are overflow-checked.
- **Validate before write.** Entry points validate every input before touching state.

### Economic security: what it guarantees today, and what it doesn't

An oracle is only as safe as the stake behind it. Being plain about the current state:

| | Today on the Onyx testnet | What it means |
|---|---|---|
| Who reports | Two cloud reporters run by the author, plus anyone who stakes | Effectively a trusted feed while the reporter set is this small |
| Cost to move a price | Over half the stake reporting that round | Small on testnet; it grows with every reporter who joins |
| Who pays honest reporters | Slashes plus sponsors calling `Fund` | Rewards depend on sponsors until slashes or fees fund them |
| Reporter fees | About 0.01 to 0.03 GNOT of gas per report; the reward is 0.002 GNOT | Reporting runs at a loss on testnet; mainnet needs read fees or larger rewards |
| Admin | The Keeper timelock: 24-hour public delay on every change, instant pause only | A compromised owner key can pause a feed, but cannot change prices, stake or rules without a day's warning |
| Disputes | None: a price is final when its round closes | Consumers limit damage with `MustPriceFresh` and their own bounds |

**Admin behind a timelock.** The oracle's admin is not a personal key but the [Keeper](gno/r/keeper) realm (`./deploy.sh keeper`). The owner can only *propose* a change; it waits 24 hours on the Keeper page, where reporters and consumers can read it, and then anyone can execute it. Unexecuted proposals lapse after 7 days. The only immediate power is an emergency pause of one feed, and reopening it waits the full 24 hours. Ownership, or Tapster's admin rights themselves, can move to a DAO the same way. The admin could never touch stake or rewards in the first place, and slashing is capped at 20%.

What already protects consumers: a price needs `minReports` reports or the round has no answer, stale prices are refused by `PriceFresh`, the bot skips rounds where exchanges disagree by more than 2%, and stake stays slashable for an hour after a reporter leaves. The admin can raise the minimum stake with `SetProtocol` as more GNOT secures the feeds.

What it would take for mainnet, in order: an independent reporter set (stake weight capped per reporter), a minimum stake priced against the value that consumers settle, a challenge window during which any staker can dispute a round, and a small read fee from consumers that keeps the reward pools funded without sponsors.

## Use Tapster from your realm

```go
import (
    "gno.land/r/g1wdkzlexhwjvltvzkfmexyrm6jf5syzrrg0ymzy/tapster/v0"
    "gno.land/p/g1wdkzlexhwjvltvzkfmexyrm6jf5syzrrg0ymzy/tapmath/v0"
)

func init(cur realm) {
    // Optional: list your realm under "Used by" on Tapster's page.
    tapster.RegisterConsumer(cross(cur), "what my realm does")
}

func Checkout(cur realm, usdCents int64) {
    price, dec := tapster.MustPriceFresh("GNOT-USD", 600) // panics if older than 10 min
    due := tapmath.UsdCentsToUgnot(usdCents, price, dec)  // rounds up
    // ... require the -send amount to cover due, then settle
}
```

| Read function | Returns |
|---|---|
| `Latest(pair)` | price, decimals, updatedAt, round, ok |
| `PriceFresh(pair, maxAgeSecs)` | price, decimals, ok (false when stale) |
| `MustPriceFresh(pair, maxAgeSecs)` | price, decimals (panics when stale) |
| `History(pair, n)` | `unix:price` list, oldest first |
| `Pairs()`, `Consumers()`, `MinStake()`, `ReporterStake(addr)` | plain values |

Off-chain clients can read JSON from `Render`: `:json`, `:json/<PAIR>` and `:json/reporters`.

## Last Call: a prediction game on Tapster prices

`r/lastcall` asks one question per feed: **will the price be higher or lower in about 15 minutes?**

- Every new Tapster answer opens a game. While that answer is the latest one, anyone can bet GNOT on UP or DOWN (0.1–100 GNOT).
- The game settles on a Tapster answer at least 3 oracle rounds later. Anyone can call `Settle` and earns 0.5% of the pot (max 1 GNOT), so no keeper is needed.
- Winners split the whole pot in proportion to their stakes. There is no house edge.
- Ties, one-sided games and games left unsettled for 12 rounds are refunded in full.
- Payout math is bounded (100 GNOT per bet, 10,000 GNOT per pot) so it can never overflow. Bets check `IsUserCall` together with `OriginSend`, and validation happens before any write.
- The gnoweb page shows open games with live payout multipliers, one-click bet links, games ready to settle, recent results and a profit leaderboard. `:player/<address>` lists a player's bets with claim links.

On a live chain, three players bet 3 UP and 1 UP against 2 DOWN. GNOT moved $0.050172 → $0.050054, DOWN won, the settler earned 0.03 GNOT and the DOWN bettor claimed 5.97 GNOT. Claims on the losing bets were refused.

![Last Call on gnoweb](docs/screenshots/lastcall.png)

## Tab: priced in dollars, paid in GNOT

`r/tab` is a bar tab priced in US dollars and paid in GNOT. A bartender opens a tab and adds items in cents. When a customer pays, the realm:

1. reads GNOT-USD from Tapster and refuses a price older than 10 minutes,
2. converts the bill with `tapmath.UsdCentsToUgnot` (rounding up),
3. pays the bartender exactly the amount due, and
4. refunds any extra GNOT the customer sent.

On a live chain, a $22.00 tab at $0.0603/GNOT paid the bartender exactly 364.842455 GNOT, and the 2% buffer came back to the payer. Tab registers itself as a Tapster consumer in its `init`, so the oracle's page shows it under "Used by".

## gnoweb pages (rendered by the realm)

| Path | Shows |
|---|---|
| `tapster/v0` | every feed, price, age, spread, reward pool, SVG trend line |
| `tapster/v0:feed/GNOT-USD` | price chart, open round, last round's reports with outcomes, recent slashes, parameters |
| `tapster/v0:reporters` | leaderboard by stake: accuracy, slashes, earnings |
| `tapster/v0:activity` | joins, slashes, funding, new consumers |
| `tapster/v0:integrate` | copy-paste integration guide |
| `tab/v0`, `tab/v0:tab/1` | tabs, live GNOT quote, one-click pay link |

Every action has a transaction link, so the whole protocol can be used from gnoweb with Adena and no other frontend.

| Feed page on gnoweb | Reporter leaderboard | Tab paid in GNOT |
|---|---|---|
| ![feed](docs/screenshots/feed.png) | ![reporters](docs/screenshots/reporters.png) | ![tab](docs/screenshots/tab-paid.png) |

## Repository

```
gno/p/tapmath/   pure math: weighted median, deviation, USD<->ugnot, formatting (+10 tests)
gno/r/tapster/   the oracle realm: staking, rounds, slashing, rewards, reads, gnoweb UI (+14 tests)
gno/r/tab/       consumer: bar tabs in USD paid in GNOT (+4 tests, incl. exact coin balances)
gno/r/lastcall/  consumer: UP/DOWN prediction game settled by Tapster (+6 tests)
gno/r/keeper/    holds the oracle's admin rights behind a 24-hour timelock (+2 tests)
bot/             reporter bot (Node 18+, no dependencies)
web/index.html   web app: live feeds, charts, staking and Tab flows via Adena
deploy.sh        one-command deploy to onyx-1
```

## Run it

### Deploy (about 5 minutes)

```sh
./deploy.sh              # downloads gnokey, creates key tapster-admin, deploys all three packages
./deploy.sh reporters    # optional: 2 more reporter keys, funded and staked
./deploy.sh status       # check whether onyx's approver has enabled the packages
./deploy.sh boost        # raise reporter stake and fund every reward pool
./deploy.sh slash-demo   # one reporter posts GNOT-USD 8% high and is slashed on-chain
./deploy.sh keeper       # move the oracle's admin rights behind the 24-hour timelock
```

The script asks you to fund the new address from [faucet.gno.land](https://faucet.gno.land) (about 40 GNOT). It rewrites the package paths to your address's namespace, writes your address as admin, submits the packages in dependency order, and waits for the testnet approver. Onyx stores new packages as inert until the approver enables them.

### Report prices

```sh
cd bot
cp .env.example .env     # deploy.sh already did this for you
node reporter.mjs --dry-run   # show prices from the exchanges, submit nothing
node reporter.mjs             # report every round
```

The bot takes the median of CoinGecko, Kraken, Coinbase, OKX and KuCoin (whichever list the pair). It skips a round when sources disagree by more than 2%, so an honest reporter is never slashed for a bad exchange. XAU-USD uses PAX Gold (1 token = 1 troy ounce). For a live slashing demo, run `./deploy.sh slash-demo`: a throwaway reporter posts GNOT-USD 8% high for two rounds and loses 5% of its stake each time.

### Web app

Open `dist/index.html` (written by `deploy.sh`), or host `web/index.html` anywhere and add `?ns=<deployer address>`. It reads the chain directly over RPC and signs with Adena. If the realm can't be reached, it shows clearly labeled demo data.

### Tests

```sh
gno test ./gno/p/tapmath ./gno/r/tapster ./gno/r/tab ./gno/r/lastcall ./gno/r/keeper
```

The 36 tests cover the median and weighted median, the conversions, the staking rules and the code-realm payment bypass. They also cover rewards and slashing, stake weight beating cheap liars, quorum, lazy finalization, freshness, the unbonding and open-round escape, admin bounds, rendering, Tab payments with exact balances, and every Last Call path: pari-mutuel payouts, settler tips, tie, one-sided and expiry refunds, stale-price blocking and overflow bounds, plus the Keeper timelock: owner-only proposals, the 24-hour wait, execution by anyone, cancel, lapse, instant pause and ownership hand-over.

## Roadmap

- Mainnet deployment once the hackathon closes, then monthly releases.
- More pairs (SOL, USDC peg monitor, NGN-USD) and per-feed heartbeat updates.
- A `p/` client package with TWAP helpers over `History`.
- ~~Timelocked admin~~ done: [Keeper](gno/r/keeper).
- A challenge window and per-reporter stake caps (see Economic security above).
- Reporter reputation that decays, using the cross-realm reputation work in the ecosystem.

## License

MIT.
