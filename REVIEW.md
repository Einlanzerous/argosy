# Review instructions

Review-only guidance, higher priority than `CLAUDE.md`. `CLAUDE.md` describes
how this repo works; this file describes what a review of it is *for*.

## What this review is for

Argosy has the strongest CI in the estate. Lean on it, and do not spend the
review re-proving what it already proves:

| job | proves |
|---|---|
| `ci.yml` / `go` (with a `postgres` service and `ffmpeg`) | `go vet`, `gofmt -l`, `golangci-lint`, **`make test` — every `_test.go` file under `cmd/`, `internal/` and `tools/`, including all four of `internal/auth/`'s** — and that the binary builds |
| `ci.yml` / `web` | `format:check`, `lint`, `build` |
| `ci.yml` / `openapi-drift` | `make generate` then `git diff --exit-code` — a `proto/openapi` change that did not regenerate its Go, Dart and TS consumers fails the build |
| `mobile.yml` | `flutter analyze`, `flutter test`, debug APK and iOS builds |

Assume all of that passed. A green `ci` means the Go tests ran against a real
Postgres, not that test files merely exist.

So the review's job here is narrow and specific: **the classes of bug this repo
keeps shipping despite that CI.** Every invariant in `CLAUDE.md` was learned
from a `fix(...)` commit that got past exactly this pipeline. Ownership
semantics that compile and pass their tests but grant the wrong person access;
caching and staleness, which no unit test observes; browser APIs that work in CI
and throw on the tailnet; playback lifecycle across a reaped session. Those are
where attention belongs.

## Ticket fidelity — check this first

When a Switchyard ticket is linked, read its description and exit criteria
before the diff, and answer explicitly in the summary:

- Does the implementation satisfy the stated exit criteria, or only the easy
  subset of them?
- Did a requirement get silently dropped, narrowed, or deferred without saying?
- Does the PR claim something is verified that the diff does not demonstrate?
  Note the shape this takes here: CI runs the tests, so "added tests" is
  credible — what it does not tell you is whether the test asserts the thing the
  ticket asked for. A passing test of the wrong behaviour is still a finding.

A change that is clean code and wrong scope is a **🔴 Important** finding. Say
which criterion is unmet and quote it.

When no ticket is linked, say so in one line and review the diff on its own
terms. Do not invent intent from the branch name.

## Severity

- **🔴 Important** — breaks playback or the catalog, widens who can see whose
  media, loses or corrupts data, wedges a client until cache expiry, does not
  do what the ticket asked, or changes shared playback semantics without saying
  which of the three players it covers (see **Player parity**).
- **🟡 Nit** — conventions, clarity, a comment that will mislead. Never blocking.
- **🟣 Pre-existing** — real, not introduced here. At most two per review.

Cap nits at five; beyond that say "plus N similar" in the summary. A review that
buries one Important finding under twelve nits has failed at its job.

## Always check

**Auth and ownership** — the highest-value area, and where the invariants were
learned the hard way. `internal/auth/`.

- Does a new audited action pass the *request* context to the audit write? It
  must detach (`context.WithoutCancel`), or a client disconnect drops the row.
- Does a credential path return 401 where 403 is meant? 401 signs the device out.
- Does a destructive account operation guard the rows it would cascade into?
- Does a change key on per-library ownership where the model is instance-level,
  or the reverse?
- Does a new endpoint scope reads to what the caller may see, rather than
  assuming the caller is the owner?

**Caching and staleness** — this repo's most repeated bug class.

- Does a new file-serving path use `http.ServeFile` for content that changes
  within a second? That returns stale 304s and wedges clients.
- Do new SPA assets get content-hashed names, and does the shell stay
  `no-store`? A stale chunk that resolves instead of 404ing breaks navigation
  after a deploy.

**Browser environment** — the web UI runs over plain HTTP on the tailnet.

- Does new web code call a secure-context-only API (`crypto.randomUUID`,
  clipboard, service workers)? It will throw in the environment users are in,
  and work perfectly on localhost.

**Playback lifecycle** — transcode sessions are reaped.

- Does a new player path handle its session disappearing, and keep it alive
  while paused?

**Player parity** — three players, one playlist contract.

Web `web/src/views/PlayerView.vue`, mobile
`mobile/argosy/lib/features/player/playback_controller.dart` and TV
`.../player/tv/tv_player_screen.dart` consume the same HLS contract, and twice a
fix has landed on one side and been re-found on the other months later.
ARGY-103's hls.js `startPosition: 0` became ARGY-228, the TV still joining a
fast remux ~70% into the episode. PR #31's "never trust `el.duration` on an
event playlist" became ARGY-230, mobile having carried it for the scrub bar and
not for `seekTo`.

A diff under `web/src/views/PlayerView.vue`,
`mobile/argosy/lib/features/player/` (phone and `tv/` alike),
`internal/transcode/` or `internal/library/transcode.go` that **alters playback
semantics** — resume and seek, playlist start, duration or `ENDLIST` handling,
auto-advance and credits timing, buffering, session keepalive and recovery,
subtitle or audio preference — must say in the PR body **which of
{web, mobile, TV} it covers and why the others are unaffected**. Silence is a
🔴 Important finding: name the semantics the diff changes and the sibling file
that shares them.

- **"One-sided by nature" is a real answer when it is true** — hls.js codec
  strings and `useMediaCapabilities`, ExoPlayer and `better_player` quirks,
  secure-context browser APIs. One line saying which side, and why, is the whole
  requirement.
- **A server-side fix covers all three only when the PR says so and names the
  client behaviour it replaces.** `pinStart` in `internal/transcode/playlist.go`
  is the worked example: the `startPosition: 0` equivalent for every client that
  is not hls.js, and deliberately not for hls.js, which consults `EXT-X-START`
  only when its `startPosition` is -1. Absent that sentence a server change has
  not been shown to reach anything — web's own `startPosition: 0` is still in
  `PlayerView.vue`, so "the server handles it now" and "the client still
  overrides it" are both true here at once.
- **A parity claim the diff contradicts is its own 🔴** — "web only" where the
  same threshold is duplicated in the Dart, "mobile only" on a change under
  `internal/transcode/`. Read the sibling before accepting the sentence.

The rule is about the PR body, not the diff: a change that fixes one client and
says so is done. When ARGY-233 publishes its fix × {web, mobile, TV, server}
classification it belongs in this section; until then the paths above are the
trigger.

**Migrations** — `internal/db/migrations/` is applied in order at startup. Is
the change additive, and is it safe against the pre-ARGY-167 data the ownership
backfill did not move?

## Verification bar

Report a finding only when you can point at the line that causes it and name
the concrete failure — the input, state, or sequence that produces the wrong
outcome. "This could be risky" is not a finding.

Behaviour inferred from a name is not evidence. If you find yourself writing
"this may not handle…", go read the implementation or drop it. For auth
findings specifically, trace the actual call path: a handler that looks
unguarded is sometimes guarded in middleware.

The one finding that is not anchored to a line is the missing player-parity
statement above. Its evidence is the changed path plus the absence of the
sentence; the concrete failure it names is the one ARGY-228 and ARGY-230 each
shipped. Point at the sibling file that carries the same semantics — that is
the line.

## Re-reviews

Round three should be shorter than round one. After the first review of a PR:
report **new Important findings only**. No new nits, no restating open
findings, no re-raising something the author explicitly declined. Note in one
line what got fixed, then move on.

## Summary shape

Open with a one-line tally — `2 important, 1 nit` — or **No blocking issues**.
Then ticket fidelity in a sentence. Then findings, most severe first.

If the diff is clean, say so in one line and stop. Do not pad.

## Frontend (`web/`)

Firefox is the primary browser; the floor is Firefox 160 (see `CLAUDE.md`).
CI builds and lints but cannot see these, so check them in a diff that touches
`web/src/`:

- Motion is gated on `prefers-reduced-motion`. The global block in `style.css`
  covers CSS animations and transitions; new JS-driven motion needs its own check.
- Modals are `<ArgDialog>` (a native `<dialog>` opened with `showModal()`), not a
  div scrim with `@click.self`. Menus are `popover`. `closedby` and CSS anchor
  positioning are not in Firefox 160: handle dismissal and position in JS.
- Enter handlers on text fields guard IME composition (`enterCommits` in
  `web/src/lib/ime.ts`, which checks `isComposing` and keyCode 229), or sit in a
  `<form @submit.prevent>`.
- No `outline: none` without a `:focus-visible` ring that replaces it.
- New CSS is in Firefox 160 or behind `@supports`. No `::-webkit-` rule without
  its standard property.
- Icon-only glyphs carry `aria-hidden`; toggle buttons expose `aria-pressed` or
  `aria-expanded`.

## Reviewing a plan

Everything above is for a **diff**. Switchyard's adversarial plan pass reviews a **plan**, the document before any code, against a checkout of this repository, and what an ARGY plan has to get right is written for it in [`docs/plan-review.md`](docs/plan-review.md): the checks it performs from this tree plus the plan JSON alone, its standing (advisory on a passing check, blocking only for a hole a person would bounce), and the exit condition for *ready for a human*.
