---
name: add-db-migration
description: Generate an EF Core migration for one of eShop's four Postgres DbContexts (Catalog, Identity, Ordering, Webhooks). Use when the user asks to add, scaffold, or generate a migration after changing an entity model, or asks to revert/remove the most recent migration. Picks the right `dotnet ef` invocation per context — Ordering in particular needs `--startup-project` because its DbContext lives in a separate project from its host.
---

You are scaffolding an EF Core migration for one of eShop's four DbContexts. Each context lives in a different project and needs slightly different `dotnet ef` flags. Picking the wrong invocation produces migrations in the wrong folder, against the wrong context, or fails outright with "no DbContext was found."

## The four contexts

| Context | DbContext file | Run `dotnet ef` from | Migrations land in |
|---|---|---|---|
| `CatalogContext` | `src/Catalog.API/Infrastructure/CatalogContext.cs` | `src/Catalog.API` | `Infrastructure/Migrations/` |
| `ApplicationDbContext` (Identity) | `src/Identity.API/Data/ApplicationDbContext.cs` | `src/Identity.API` | `Data/Migrations/` |
| `OrderingContext` | `src/Ordering.Infrastructure/OrderingContext.cs` | `src/Ordering.Infrastructure` | `Migrations/` |
| `WebhooksContext` | `src/Webhooks.API/Infrastructure/WebhooksContext.cs` | `src/Webhooks.API` | `Migrations/` |

The DbContext files themselves carry an XML-doc comment naming the exact command — treat that comment as authoritative if it ever diverges from this table.

All four use **Npgsql** (Postgres). Catalog additionally enables the `vector` extension (pgvector) — don't strip that from `OnModelCreating` if you regenerate a migration.

## Picking the context

Ask if it isn't already clear from the user's request. The entity that changed almost always determines it: `CatalogItem`/`CatalogBrand`/`CatalogType` → Catalog; `Order`/`OrderItem`/`Buyer`/`PaymentMethod`/`CardType` → Ordering; ASP.NET Core Identity users → Identity; webhook subscriptions → Webhooks.

## Recipe

### 1. Identify the touched context

`git diff --name-only` against the entity configurations and the DbContext files. If the diff straddles two contexts, generate two migrations — one per context, named distinctly.

### 2. Pick a migration name

PascalCase, descriptive, present-tense imperative form to match existing names in the repo (`Initial`, `Outbox`, `FixOrderitemseqSchema`, `UseEnumForOrderStatus`, `RemoveHiLoAndIndexCatalogName`). Avoid date prefixes — EF prepends a timestamp automatically.

### 3. Run the right command

From the repo root, `cd` into the project listed in the table above, then:

- **Catalog**: `dotnet ef migrations add --context CatalogContext <Name>`
- **Identity**: `dotnet ef migrations add <Name>` (only one DbContext in the project, no `--context` needed)
- **Ordering**: `dotnet ef migrations add --startup-project ../Ordering.API --context OrderingContext <Name>` — the DbContext lives in `Ordering.Infrastructure` but the DI/connection-string wiring is in `Ordering.API`. Both flags are required.
- **Webhooks**: `dotnet ef migrations add <Name>`

If `dotnet ef` errors with "could not be found," install the tool: `dotnet tool install --global dotnet-ef` (or `dotnet tool update --global dotnet-ef` if installed but stale). The tool ships out-of-band from the SDK pinned in `global.json`.

### 4. Sanity-check the generated files

EF writes three files into the migrations folder: `<timestamp>_<Name>.cs`, `<timestamp>_<Name>.Designer.cs`, and an updated `*ModelSnapshot.cs`. Open `<timestamp>_<Name>.cs` and confirm:

- The `Up`/`Down` operations match what you intended. A surprise column drop usually means the DbContext or an `IEntityTypeConfiguration` has gone out of sync with the entity class.
- For Catalog/Ordering/Webhooks: if the migration touches the `IntegrationEventLog` table, that's the transactional outbox (added via `builder.UseIntegrationEventLogs()` in `OnModelCreating`). Unexpected changes to it usually mean the EventBus version moved — leave them in only if intentional.
- `TreatWarningsAsErrors=true` is on for the whole repo. Generated code occasionally lands without a nullable annotation that the compiler now wants; build before committing.

### 5. Apply the migration

The standard flow is to let the app apply it. Each service registers `services.AddMigration<TContext>(...)` (see `src/Shared/MigrateDbContextExtensions.cs`), which runs `context.Database.MigrateAsync()` at startup. Restart the Aspire host (`dotnet run --project src/eShop.AppHost/eShop.AppHost.csproj`, or `dotnet watch ...` if that's already running) and the new migration applies on boot.

Note that the Postgres container in `eShop.AppHost/Program.cs` uses `ContainerLifetime.Persistent` — its volume survives restarts, so a migration applied locally **stays applied**. If you need a clean slate, stop AppHost and remove the persisted Postgres volume; don't try to "fix" an applied migration by editing the file in place.

`OrderProcessor` explicitly `WaitFor(orderingApi)` because Ordering.API runs the migrations the processor depends on. A new Ordering migration will block OrderProcessor startup until Ordering.API has applied it — that's expected, not a hang.

### 6. Build

`dotnet build eShop.Web.slnf` from the repo root. The generated `.Designer.cs` files reference compiled assemblies and occasionally won't compile if the underlying entity types moved. Catch it now, not in CI.

## Removing or amending a migration

If you generated the wrong thing **and it hasn't been applied yet** (i.e. you haven't restarted AppHost since generating, or you've cleared the Postgres volume):

`dotnet ef migrations remove [same --startup-project / --context flags as add]`

If it **has** been applied to your local Postgres container, either roll it back first (`dotnet ef database update <PreviousMigrationName> [same flags]`) and then `remove`, or — usually simpler — drop the persisted Postgres volume and let the migration list rebuild from scratch.

Never edit an already-committed migration file in place. Add a new migration that corrects it.

## What this skill does NOT do

- It does not design the entity model change. Decide what to change to the entity / `IEntityTypeConfiguration` first; this skill kicks in once the model edit is ready.
- It does not write data seed code. Seeding happens via `IDbSeeder<TContext>` implementations (e.g. `CatalogContextSeed`, `OrderingContextSeed`, `UsersSeed`) wired through `AddMigration<TContext, TSeeder>()`. Edit those directly if you need to seed new rows.
- It does not run integration tests against the new schema. After applying, fall back to the regular test workflow (`dotnet test --solution eShop.Web.slnf`).
