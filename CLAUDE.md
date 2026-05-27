# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Behavioural Guidelines
1. Ask, don't assume. If something is unclear, ask before writing a single line. Never make silent assumptions about intent, architecture, or requirements.

2. Simplest solution first. Always implement the simplest thing that could work. Do not add abstractions or flexibility that weren't explicitly requested.

3. Don't touch unrelated code. If a file or function is not directly part of the current task, do not modify it, even if you think it could be improved.

4. Flag uncertainty explicitly. If you are not confident about an approach or technical detail, say so before proceeding. Confidence without certainty causes more damage than admitting a gap.

## Build, test, run

The .NET SDK is pinned in `global.json` (currently `10.0.100`, `rollForward: latestFeature`, prerelease allowed). The MSTest SDK comes from `Directory.Packages.props` via `MSTest.Sdk` in `global.json`.

- **Build the server-side solution**: `dotnet build eShop.Web.slnf`
- **Run all server tests**: `dotnet test --solution eShop.Web.slnf --no-build --no-progress --output detailed`
- **Run a single test project**: `dotnet test tests/Ordering.UnitTests/Ordering.UnitTests.csproj`
- **Filter a single test**: tests use Microsoft.Testing.Platform (`runner` set in `global.json`). Pass MTP filter args after `--`, e.g. `dotnet test tests/Basket.UnitTests/Basket.UnitTests.csproj -- --filter-method "*BasketRepositoryTests*"`
- **Run the app (full Aspire orchestration)**: `dotnet run --project src/eShop.AppHost/eShop.AppHost.csproj`. Requires Docker — AppHost starts Postgres (with pgvector), Redis, and RabbitMQ as containers. Look for `Login to the dashboard at:` in stdout for the Aspire dashboard URL.
- **Playwright e2e**: `npx playwright test`. The config auto-starts AppHost via `webServer` and points at `http://localhost:5045`. In CI, set `ESHOP_USE_HTTP_ENDPOINTS=1` so service endpoints come up over HTTP (the AppHost reads this env var explicitly in `Program.cs`).

**Solution scopes.** `eShop.slnx` is the full solution including the MAUI/Hybrid projects. `eShop.Web.slnf` is a filter that drops `ClientApp` (MAUI), `HybridApp`, and `WebAppComponents` — this is what CI builds/tests, and what you should target unless you're specifically working on MAUI. The MAUI projects have their own pipeline (`.github/workflows/pr-validation-maui.yml`).

**Warnings are errors.** `Directory.Build.props` sets `TreatWarningsAsErrors=true` for the whole repo. A nullable warning will fail the build.

## Architecture

eShop is a services-based reference app orchestrated with **.NET Aspire**. The orchestration is the source of truth for the topology — read it first.

### Start here: `src/eShop.AppHost/Program.cs`

This file wires the entire system: which services exist, what containers they depend on, and how they reference each other. When adding/removing a service or changing a dependency, this is the file that changes. Key topology:

- **Infra containers**: Postgres (`ankane/pgvector` image, four databases: `catalogdb`, `identitydb`, `orderingdb`, `webhooksdb`), Redis, RabbitMQ. RabbitMQ and Postgres use `ContainerLifetime.Persistent` so data survives restarts.
- **Backend services**: `Identity.API`, `Basket.API` (Redis-backed), `Catalog.API` (Postgres + pgvector for semantic search), `Ordering.API`, `OrderProcessor`, `PaymentProcessor`, `Webhooks.API`.
- **Frontends**: `WebApp` (Blazor server), `WebhookClient`, plus MAUI/Hybrid clients (`ClientApp`, `HybridApp`) that are excluded from `eShop.Web.slnf`.
- **Edge**: `mobile-bff` is a YARP reverse proxy aggregating catalog/ordering/identity for the mobile app.
- **Identity has cyclic references** to every other app (callback URLs) — it's wired up at the bottom of `Program.cs` with `WithEnvironment` after all other services are declared.
- `OrderProcessor` explicitly `WaitFor(orderingApi)` because Ordering.API runs the EF migrations the processor depends on.

### Cross-service messaging

Services communicate asynchronously through **integration events on RabbitMQ**, not direct HTTP. The pattern is:

- `src/EventBus` — abstractions (`IIntegrationEventHandler`, `IntegrationEvent`, `IEventBus`).
- `src/EventBusRabbitMQ` — the RabbitMQ implementation, registered by services that opt in.
- `src/IntegrationEventLogEF` — **transactional outbox**. Services that emit events from inside a DB transaction (Ordering, Catalog, Webhooks) persist the event to an `IntegrationEventLog` table in the same transaction, then publish from there. Don't bypass this — emitting events directly from a handler will lose the at-least-once guarantee under failure.

### Ordering follows DDD layering

`Ordering.API` → `Ordering.Domain` (aggregates, value objects, domain events in `AggregatesModel/`, `SeedWork/`) → `Ordering.Infrastructure` (EF Core, repositories). Domain events are separate from integration events: domain events stay in-process within an aggregate's lifecycle; integration events cross service boundaries via RabbitMQ.

The other services (Basket, Catalog, Webhooks) are deliberately flatter — only Ordering uses the layered DDD style.

### `eShop.ServiceDefaults` and Aspire conventions

Every service calls `builder.AddServiceDefaults()` at startup. This project centralizes OpenTelemetry, health checks (`/health`, `/alive`), service discovery, and HTTP client resilience. When adding cross-cutting concerns (a new trace exporter, a default policy), put them here rather than per-service. OpenAI tracing is enabled repo-wide via the `OpenAI.Experimental.EnableOpenTelemetry` runtime config in `Directory.Build.props`.

### Optional AI features

`bool useOpenAI` and `bool useOllama` in `AppHost/Program.cs` are off by default. Flipping `useOpenAI = true` requires an `OpenAi` connection string in `AppHost/appsettings.json` (see README). Catalog uses pgvector for embedding-based product search when enabled.

## Conventions

- **Test runner is Microsoft.Testing.Platform** (set in `global.json`'s `test.runner`), not VSTest. xUnit and MSTest projects both run via MTP — pass `--` before test-runner-native args.
- **Implicit usings are on** repo-wide; per-project `GlobalUsings.cs` files add domain-specific ones (see `EventBus/GlobalUsings.cs`, `Ordering.Domain/GlobalUsings.cs`).
- **Packages are centrally pinned** via `Directory.Packages.props` (Central Package Management). Don't add a `Version` attribute to `<PackageReference>` in `.csproj` files — declare/update the version in `Directory.Packages.props`.
- **Artifacts go to `./artifacts/`** (`UseArtifactsOutput=true` in `Directory.Build.props`), not per-project `bin/`/`obj/`.
- **Functional tests need Docker** — they spin up the Aspire host with real containers. Unit test projects do not.

## Visual verification of WebApp changes

When you change anything that affects the rendered UI (CSS, Razor markup, layout), verify it in a real browser before declaring the task done. The Playwright MCP browser is the standard tool — use `browser_navigate`, `browser_evaluate`, `browser_take_screenshot`. Ask the user to start the app with `dotnet watch run --project src/eShop.AppHost/eShop.AppHost.csproj` if it isn't already running; they'll often have it up already.

**WebApp URLs.** `WebApp` listens on `http://localhost:5045` (HTTP) and `https://localhost:7298` (HTTPS). Most flows redirect through Identity on the HTTPS endpoint — expect `browser_navigate('http://localhost:5045')` to end up at `https://localhost:7298/`. That's not an error.

**Two kinds of CSS, two reload paths.**

- **Plain static CSS** in `src/WebApp/wwwroot/css/*.css` (e.g. `app.css`) is served straight from disk. A page reload picks up edits with no build step.
- **Scoped CSS** in `*.razor.css` files is bundled at build time into `/WebApp.styles.css` with per-component attribute selectors like `[b-6ripnyrulc]`. With `dotnet watch` running, edits to `.razor.css` files trigger a rebuild of the bundle and the new file is served immediately — but the browser's HTTP cache may still hold the previous bundle.

**The cache trap (this is the common failure).** `browser_navigate` to the same URL can serve assets from the browser cache, so `getComputedStyle` reads and screenshots show stale styles even though the server is already serving the new file. If something looks unchanged after an edit, suspect the cache *before* suspecting the edit.

**Verification recipe.**

1. **Confirm the server has the new bytes** — `fetch('/WebApp.styles.css', { cache: 'no-store' })` (or whichever asset you edited) via `browser_evaluate` and grep the response for your change. If the new rule is there, the server side is fine.
2. **Force a cache-bypassing reload** in the browser — `location.reload()` via `browser_evaluate`, then re-navigate or re-read.
3. **Verify the rendered result** — read `getComputedStyle` / `getBoundingClientRect` via `browser_evaluate` for precise checks (positions, colors, margins), or take a screenshot with `browser_take_screenshot` (`fullPage: true` for whole-page layout, viewport-only for header/above-the-fold work).
4. **Read screenshots back** with the `Read` tool (Playwright saves to `./<filename>.png` or `./.playwright-mcp/<filename>.png`) so you can actually see the rendered output, not just trust that the file was written.

A computed-style read is faster and more precise than a screenshot for "did my change apply" questions; reserve screenshots for "does this look right" questions where layout, color, or spacing has to be judged holistically.
