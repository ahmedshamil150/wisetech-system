# Ultrasound — Inventory & Repairs

Two Flutter apps (Android + Web) sharing one Supabase (PostgreSQL) backend:

| Folder | App | What it does |
| --- | --- | --- |
| `inventory management app/` | **WTS Inventory** | Dashboard, inventory, movements, sales, records and PDF reports. |
| `repair management app/` | **WTS Repairs** | Repair jobs: new job, edit, send back, money, flags and filters. |

Both apps sign in with the same team accounts and read/write the same live
database. The database schema, row-level security and RPCs live in
`supabase/migrations/` at the repository root and are **not** duplicated per app.

> The original **Flask + SQLite prototype** stays under `app/` (see
> `README.legacy-flask.md`). The repository root is the shared workspace:
> `.git`, `supabase/`, `scripts/` and the legacy files live here.

## Features

**Inventory app**

- **Dashboard** - live counts: in stock, with workshop, branch, dealer and customer; sales, sends and returns for the chosen period.
- **Inventory** - machines, probes, printers and parts; searchable, filterable, with full per-item history.
- **Movements** - send items to Workshop / Dealer / Customer. Picking a machine takes its probes and printer along; receiving works the same way.
- **Sales** - one list for imported and recorded sales, with sold sends.
- **Records** - admin-managed reference data: products, brands, customers, dealers, batches, boxes and flags.
- **Reports** - admin PDF reports for stock, movements, sales and boxes.
- **Roles** - Administrators manage reference data and stock; Viewers read everything and can still record movements.

**Repair app**

- **Repair jobs** - who sent it, received date, items (from stock or typed in), problem and status.
- **Send back** - return date, who collected it, notes and money received.
- **Flags** - colour + note on a job, from the shared flag library.
- **Filters** - state, item type, money, date range and flagged-only.

## Tech

- Flutter 3.x, Riverpod for state, Supabase Flutter client.
- PostgreSQL schema + row-level security + RPCs in `supabase/migrations/`.
- `scripts/` - Python helpers that run SQL and maintenance tasks (`python scripts/run_sql.py <file.sql>`).

## Setup

Run commands inside the app folder you are working on:

```powershell
cd "inventory management app"
flutter pub get
flutter run            # Android / device

cd "..\repair management app"
flutter pub get
flutter run
```

Backend settings live in each app's `lib/core/config.dart` (Supabase URL +
publishable anon key, safe to ship). Each app's `.env` holds the service-role
key, database password and R2 credentials for maintenance scripts - it is
git-ignored.

## Deploy

**Inventory app**

- Android: `inventory management app/build/app/outputs/flutter-apk/app-release.apk`.
- Web: `inventory management app/web-dist/` is the committed web build, and
  `inventory management app/vercel.json` points Vercel at it.

**Repair app**

- Android: `repair management app/build/app/outputs/flutter-apk/app-release.apk`.
- Web: build output goes to `repair management app/build/web` (not committed yet).

After any code change, refresh the committed inventory web build before pushing:

```powershell
cd "inventory management app"
flutter build web --release --no-wasm-dry-run
Remove-Item web-dist -Recurse -Force
Copy-Item build\web web-dist -Recurse
Remove-Item web-dist\flutter_service_worker.js -Force
git add -A; git commit -m "Update web build"; git push
```
