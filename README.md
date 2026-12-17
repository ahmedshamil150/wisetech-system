# Ultrasound Inventory

Inventory and movement tracking for ultrasound machines, probes, printers and
parts. Flutter (Android + Web) with a Supabase (PostgreSQL) backend.

The repair app is a separate repository: **wts-repairing**. Both apps share the
same Supabase project, so accounts and data stay in sync. The database schema,
row-level security and RPCs live in `supabase/migrations/` here.

> This repository also holds the original **Flask + SQLite prototype** under
> `app/` (see `README.legacy-flask.md`).

## Features

- **Dashboard** - live counts: in stock, with workshop, branch, dealer and customer; sales, sends and returns for the chosen period.
- **Inventory** - machines, probes, printers and parts; searchable, filterable, with full per-item history.
- **Movements** - send items to Workshop / Dealer / Customer. Picking a machine takes its probes and printer along; receiving works the same way.
- **Sales** - one list for imported and recorded sales, with sold sends.
- **Records** - admin-managed reference data: products, brands, customers, dealers, batches, boxes and flags.
- **Reports** - admin PDF reports for stock, movements, sales and boxes.
- **Roles** - Administrators manage reference data and stock; Viewers read everything and can still record movements.

## Tech

- Flutter 3.x, Riverpod for state, Supabase Flutter client.
- PostgreSQL schema + row-level security + RPCs in `supabase/migrations/`.
- `scripts/` - Python helpers that run SQL and maintenance tasks (`python scripts/run_sql.py <file.sql>`).

## Setup

```powershell
flutter pub get
flutter run            # Android / device
flutter build web      # web bundle in build/web
flutter build apk      # Android APK
```

Backend settings live in `lib/core/config.dart` (Supabase URL + publishable
anon key, safe to ship). `.env` holds the service-role key and database
password for the maintenance scripts - it is git-ignored.

## Deploy

- Android: `build/app/outputs/flutter-apk/app-release.apk`.
- Web: `web-dist/` is the committed web build and `vercel.json` points Vercel
  at it, so the repo imports with **no build settings**:
  1. In Vercel: *Add New... -> Project -> Import Git Repository* -> pick `wisetech-system`.
  2. Leave every setting as-is (Framework: Other, no build command, output `web-dist`) -> **Deploy**.

After any code change, refresh the committed web build before pushing:

```powershell
flutter build web --release --no-wasm-dry-run
Remove-Item web-dist -Recurse -Force
Copy-Item build\web web-dist -Recurse
Remove-Item web-dist\flutter_service_worker.js -Force
git add -A; git commit -m "Update web build"; git push
```
