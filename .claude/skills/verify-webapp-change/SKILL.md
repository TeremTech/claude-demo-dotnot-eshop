---
name: verify-webapp-change
description: Verify a WebApp CSS/Razor edit actually reached the rendered page. Use immediately after editing src/WebApp/**/*.css or src/WebApp/**/*.razor.css when you need to confirm the change applied — defeats the browser cache trap that makes stale styles look like a broken edit. Not a design review (use the design-reviewer agent for that); this is the narrow "did my bytes land" check.
---

You are confirming that a just-made edit to WebApp styles or markup is reflected in what the browser actually renders — nothing more. The failure mode this skill exists to catch: the source file changed, the server is serving the new bytes, but `browser_navigate` returns cached assets and the rendered page still shows the old styles. People then "fix" their already-correct edit and make things worse.

## Preconditions

- `dotnet watch run --project src/eShop.AppHost/eShop.AppHost.csproj` must be running. Confirm with `curl -k -s -o /dev/null -w "%{http_code}" https://localhost:7298 --max-time 5` → expect `200`. If not, stop and ask the user to start it. Do not start it yourself — Aspire orchestration is slow and noisy.
- The caller should name **what they edited** and **what change to look for** (a selector, a property, a value). Without that, you can verify the asset was updated but not that the *intended* change is present.

## Arguments

The skill is invoked as `/verify-webapp-change <hint>`. The hint can be a file path, a CSS selector, or a free-text description of the change. If omitted, fall back to `git diff --name-only` on the WebApp tree to figure out which file was edited.

## Recipe

Run these in order. Stop at the first step that fails and report — later steps measure stale state if earlier ones aren't green.

### 1. Identify the on-the-wire asset

- Edit to `src/WebApp/wwwroot/css/*.css` → served at `/css/<filename>.css` directly from disk. No build step.
- Edit to any `*.razor.css` anywhere in the WebApp tree → bundled into `/WebApp.styles.css` at build time. Scoped under a per-component attribute selector like `[b-6ripnyrulc]`. Only updates if `dotnet watch` rebuilt the bundle.
- Edit to `.razor` markup → served as part of the SignalR-rendered page. No separate asset; force a reload and re-snapshot.

### 2. Confirm the new bytes are on the server

Use `mcp__playwright__browser_evaluate` to fetch the asset with `cache: 'no-store'` and grep for a string that uniquely identifies the change (a new selector, a new value, a comment you added). Example:

```js
const r = await fetch('/WebApp.styles.css', { cache: 'no-store' });
const t = await r.text();
return { len: t.length, hasChange: t.includes('YOUR-UNIQUE-STRING') };
```

If `hasChange` is false:
- For `.razor.css`: `dotnet watch` did not rebuild. Ask the user to confirm the watcher is running and that the file actually saved. Do not proceed.
- For plain CSS in `wwwroot/css/`: the file on disk doesn't have the change either. Re-check the edit.

If `hasChange` is true, the server side is fine — move on.

### 3. Force a cache-bypass on the browser

Two reloads-worth of paranoia is the right amount here:

```js
location.reload();
```

Then `mcp__playwright__browser_navigate` to the page that exercises the change. If you stay on the same URL, `browser_navigate` may still serve from cache; the `location.reload()` is what evicts it. As an extra-belt-and-suspenders move when working with `/WebApp.styles.css`, append a query string when navigating: `?v=<timestamp>` on a CSS link is not possible from the outside, so rely on `cache: 'no-store'` fetches plus `location.reload()`.

### 4. Measure, don't squint

For "did the property change" questions, read computed style — it's faster and exact:

```js
const el = document.querySelector('YOUR-SELECTOR');
const cs = getComputedStyle(el);
return {
  rect: el.getBoundingClientRect(),
  color: cs.color,
  background: cs.backgroundColor,
  padding: cs.padding,
  // ...whichever properties the edit touched
};
```

For "does the layout look right" questions, take a screenshot with `mcp__playwright__browser_take_screenshot` (use `fullPage: true` only when you need below-the-fold; viewport-only otherwise — it's faster and the file is smaller). Then **read the screenshot back** with the `Read` tool. Writing the file is not the same as seeing it.

### 5. Compare to the hint

State the measurement next to what the caller said they wanted. Examples of useful output:

- "Edited `.product-card { background: #fff }` → `getComputedStyle(.product-card).backgroundColor` is `rgb(255, 255, 255)`. Matches."
- "Edited `.hero { padding-top: 2rem }` → on-wire bundle has the rule, computed `padding-top` is `0px`. A more specific selector elsewhere is winning; check the cascade."
- "Edited `HeaderBar.razor.css` → `/WebApp.styles.css` still serves the old rule. `dotnet watch` is not picking up the change."

## What this skill is NOT

- Not a design review. Don't comment on whether the color is tasteful or the spacing balanced — use the `design-reviewer` agent for that.
- Not a regression sweep. Verify only what the caller said they changed.
- Not a place to suggest other edits. If the change applied correctly but looks wrong, say so and stop — the next decision is the caller's.

## Output

Two-line summary, followed by the measurements if asked for detail:

1. **Did it apply?** Yes / No / Partial (with the specific property that didn't take).
2. **What you measured** — the values that justify the yes/no, with units. If you took a screenshot, mention the file path so the caller can open it.
