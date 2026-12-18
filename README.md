# Tern Usage Meters

A small [Tern](https://stencil.so/tern) plugin that shows how much quota each AI subscription has left, as one meter per subscription at the far end of the **widget bar**. Each meter is filled by the subscription's tightest window (the 5-hour or weekly limit, whichever is lower), turns amber at 25% or less and red at 10% or less. Hovering or clicking a meter opens a card with every window, its reset countdown and a Refresh button.

![Widget bar meters for Claude, Codex, Go, Grok and Antigravity's Gemini and Claude/GPT pools, with the AG · Gemini card open](docs/preview.png)

The numbers come from [omp](https://github.com/can1357/oh-my-pi)'s `omp usage --json --redact`, the same source as the meters on the [Samsung TV dashboard](https://github.com/jorgoose/samsung-tv), and from the Antigravity CLI's `agy usage --json`. The plugin makes no network requests of its own and adds no panes or keybindings.

## Requirements

- omp installed at `~/.local/share/tern/omp/bin/omp` (where Tern installs it) or `~/.local/bin/omp`, signed in to the subscriptions you want to see. Supported: Claude (`anthropic`), Codex (`openai-codex`), OpenCode Go (`opencode-go`) and SuperGrok (`xai-oauth`).
- For Antigravity: agy 1.5.22 or later at `~/.local/bin/agy`, signed in (run `agy` once and pick a login method). Without agy, its meters take no room.

## Install

```sh
tern plugin install github.com/jorgoose/tern-usage-meters
```

A plugin only offers widgets; you place them. Open palette › **Edit widgets…** and add **Claude quota**, **Codex quota**, **OpenCode Go quota**, **SuperGrok quota**, **AG · Gemini quota** and **AG · Claude/GPT quota**, or set the bar from a shell:

```sh
tern ctl widgets set usage-meters/claude usage-meters/codex usage-meters/go usage-meters/grok \
  usage-meters/ag-gemini usage-meters/ag-claude
```

That command replaces whatever the bar holds, so list your other widgets in it too. Widgets placed before the meters stay on the left; the meters and anything after them sit at the right end.

To update an installed copy:

```sh
tern plugin install github.com/jorgoose/tern-usage-meters --force
```

## Styles

Each meter offers three styles, picked in the widget editor or with `@style` in `tern ctl widgets set` (`usage-meters/claude@ring`):

| Style | Shows |
| --- | --- |
| `bar` (default) | A 40 × 6 px bar and the label, e.g. `Claude 75%` |
| `ring` | A small ring and the label |
| `text` | The label only |

Bars are the default because equal-length bars compare at a glance. Any value above 0 draws at least a round 6 px cap, so 1–15% all look the same; the label carries the exact number in that range.

## Behavior

- **Percent:** the remaining fraction of the tightest general window, rounded; `<1%` and `>99%` cover the edges. Claude's model-only caps (such as the weekly Fable limit) are left out. When a subscription has two caps on one window (Grok's credits and product limits), the lower one counts.
- **Antigravity:** agy has two separate pools, each with its own 5-hour and weekly limit: Gemini models (bucket ids `gemini-…`) and Claude and GPT models (`3p-…`). Spending one doesn't touch the other, so each gets its own meter, `AG Gemini` and `AG Claude`, as on the Samsung TV dashboard. A window agy hasn't started yet has no reset time and shows no countdown; an unused 5-hour window always reads `resets in 5h 0m`.
- **Color:** neutral above 25%, amber at 25% or less, red at 10% or less. The label and fill change color together; the empty track stays neutral so an empty meter looks empty.
- **Card:** one row per window, e.g. `5h  75% left · resets in 3h 59m`, then `Updated  Just now  [Refresh]`. A failed poll adds an `Error` row (`agy: not signed in` when agy's sign-in lapsed) and keeps the last good numbers on screen. Refresh re-runs only that meter's source.
- **Stale data:** a report older than 30 minutes, or one whose window has already reset, shows `Claude –` in muted text and `Awaiting refresh` in the card.
- **Missing subscriptions:** before the first report a meter shows `Claude …`. Once a report arrives, a subscription it doesn't include takes no room in the bar.
- **Polling:** the host half (the session daemon) runs `omp usage` and `agy usage` at load and every 2 minutes, so one poll feeds every window. Countdowns and "Nm ago" update every minute. A poll that runs longer than 30 seconds is stopped.

## Compatibility

Verified in the native Linux desktop app on **Tern 0.9.58 (c20453c)** with **omp 19.7.0** and **agy 1.6.0**, dark appearance. Other versions and platforms have not been verified.

The widgets use the documented [`tern.chrome.widget` host API](https://docs.stencil.so/tern/print.html#ternchromewidget) and the documented widget parts `.wg-bar`, `.wg-fill`, `.wg-arc` and `.wg-track`. The bar fill also reads `--v`, the value Tern sets on each widget, and replaces Tern's `clip-path` on `.wg-fill`. Those two are **internal** and can change in a Tern release. If the fill stops tracking the value after an update, delete the `.wg-fill` rule in `usage-meters.css` to fall back to Tern's own bar.

The meters depend on the shape of `omp usage --json` (`reports[].limits[].window.id`, `amount.remainingFraction`, `window.resetsAt`) and of `agy usage --json` (`command.data.groups[].buckets[]` with `window`, `remaining_fraction` and a UTC `reset_time`). A window with an id other than those in `WINDOW_LABELS` in `host.luau` is left out until that table names it.

## Disable or uninstall

Disable **Usage Meters** in Settings → Plugins, or remove an installed copy:

```sh
tern plugin remove usage-meters
```

For a development link, use `tern plugin unlink usage-meters` instead. Placed widgets whose plugin is gone draw nothing, and the widget editor offers to remove them.

## Development

```sh
git clone https://github.com/jorgoose/tern-usage-meters.git
cd tern-usage-meters
tern plugin link .
# After an edit:
tern plugin reload usage-meters
```

`plugin.toml` is the manifest. `host.luau` polls omp and agy, parses their reports and offers the six widgets with their cards and the Refresh action. `usage-meters.css` places the meters at the bar's far end and draws the bars and rings.

### Verification

Version 0.1.0 was checked in a live Tern window:

1. `tern plugin reload usage-meters` exited 0 and the plugin showed as `ready`, with no widget failure toast.
2. Each meter's percentage matched a `jq` reduction of live `omp usage --json` output taken in the same minute (Claude 75%, Codex 5%, Go 39%, Grok 0%).
3. Screenshots of the bar and of the Claude, Codex and Go cards showed every row untruncated, red tone on Codex and Grok, and the meters at the bar's right end.
4. Measured fills in the layout dump: 75% drew 30 of 40 px, 39% drew 15.6 px, 5% drew the 6 px cap and 0% drew nothing.
5. Clicking Refresh on a card started `omp usage` at once. A minute later the reset countdown had dropped by a minute and the data had re-polled.

Version 0.2.0 adds Antigravity, checked the same way:

1. The `Agy` meter read `>99%`, matching agy's tightest bucket (Gemini weekly, 0.999). The card's countdowns matched agy's `reset_time` against the clock (5h 0m and 22h 14m), and the Claude/GPT windows agy hadn't started showed no countdown.
2. The other four meters still matched omp (Claude 56%, Codex 5%, Go 37%, Grok 80%), and Grok's two weekly caps showed as one `Week` row.
3. With agy swapped for a script that prints agy's sign-in error and exits 1, the meter showed `Agy –` and its card `Error  agy: not signed in`.
4. Clicking Refresh on the Antigravity card started `agy usage --json` at once.

Version 0.3.0 splits Antigravity into its two pools. Each meter matched its pool's tightest bucket in `agy usage --json`, and each card listed only that pool's 5h and Week windows.

No headless test suite is bundled: what matters is Tern's actual rendering of the bar and cards. Recheck these after changing the CSS or after a Tern update.

## License

MIT. Independent community plugin; not affiliated with Stencil.
