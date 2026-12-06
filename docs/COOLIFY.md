# Coolify-Deployment (Alpiplan / ogama)

Coolify orchestriert Docker-Compose-Stacks. Dieses Repository liefert [`docker-compose.yml`](../docker-compose.yml) als Referenz für **lokale Entwicklung** und als Vorlage für **Staging/Production**.

## Services

| Service | Zweck |
|---------|--------|
| `postgres` | Primärdatenbank (Prisma / PostgreSQL 16) |
| `redis` | Sessions, Rate-Limits, Queues (MVP minimal) |
| `web` | Nuxt 4 + Nitro (SSR, `/api/v1/*`, Cookie-Session `/api/auth/*`) — siehe `apps/web` |
| `worker` | Optional: Hintergrundjobs (`docker compose --profile worker up`) |
| `backup-alpiplan` | Täglicher `pg_dump` in den S3-Backup-Bucket (`backup.sh`, `cron.Dockerfile`) |

## Coolify: empfohlene Schritte

1. **Neues Projekt** in Coolify anlegen (z. B. `alpiplan-production`).
2. **PostgreSQL** und **Redis** entweder als verwaltete Coolify-Services **oder** wie hier als Compose-Services betreiben.
3. **Secrets** in Coolify setzen (nicht im Git):
   - `POSTGRES_PASSWORD` (stark)
   - `DATABASE_URL` für die **Web-/Nitro-App** (zeigt auf den Postgres-Service)
   - `REDIS_URL`
   - JWT / OIDC Secrets für Auth
   - Push (FCM): `FIREBASE_SERVICE_ACCOUNT` = kompletter Inhalt der Dienstkonto-JSON (eine Zeile / Multiline-Secret). Nicht die `google-services.json`.
   - **`DATABASE_URL` muss gesetzt sein**: Beim Start des **web**-Containers führt [`apps/web/docker-entrypoint.sh`](../apps/web/docker-entrypoint.sh) automatisch `prisma migrate deploy` aus (Stand in Postgres-Tabelle `_prisma_migrations`). Abschalten: `RUN_DB_MIGRATIONS=0`. Die 15-Minuten-Erinnerung und das Vortags-Briefing (Standard 20:00, pro Benutzer einstellbar) sendet der **web**-Prozess, kein extra Worker.
4. **Persistent Volumes** für Postgres-Daten mounten; lokale Kopien der Backups liegen am Server unter `/root/backups/alpiplan`.
5. **Reverse Proxy / TLS**: Coolify vergibt automatisch Zertifikate; öffentliche Domain für die **Web-/API-App** ist **`app.alpiplan.com`** (`web`, Port 3000 im Compose-Beispiel).
6. **Worker & Backup**: In Coolify als zusätzliche Services deployen oder dieselben Compose-Profile nutzen, sofern unterstützt.

## Web-Image (Nuxt + Nitro-API)

- Build: Repository-Root, Dockerfile `apps/web/Dockerfile` (siehe [docker-compose.yml](../docker-compose.yml))
- Port im Container: **3000** (an Proxy weiterreichen)
- Healthcheck: `GET /api/health`
- DB-Migrationen: automatisch beim Container-Start (siehe Entrypoint oben); lokal manuell: `pnpm db:deploy`

### Deploy (globales Deploy-Script)

Alpiplan läuft wie die anderen Projekte über das globale Deploy-Script (`$DEPLOY_SCRIPT_HOME`, Repo `hantha/globaldeployscript`): [`deploy.js`](../deploy.js) ist nur der Verweis darauf, die Einstellungen stehen in [`deploy.config.json`](../deploy.config.json). Im VS-Code-Deploy-Panel erscheinen damit Deploy, Rollback und der Tab „Backups“.

- Branches: Alltag auf **`develop`**, live ist **`master`**. Ein Deploy ist immer ein Release: Version in `package.json` +1 (Tag `vX.Y.Z`), `develop` → `master`, Push.
- Gebaut wird lokal (Docker Desktop), nicht am Server: Image aus `apps/web/Dockerfile` vom Repo-Root, Upload über SSH, Neustart von `web-alpiplan`, Health-Check auf `/api/health`, bei Fehler Rückfrage zum Rollback.
- Migrationen: Gibt es ausstehende Prisma-Migrationen, sichert das Script zuerst die Datenbank (Backup-Container, Ordner `<datum>_pre-migrate` im Backup-Bucket) und führt sie dann vor dem Neustart aus. Schlägt eines davon fehl, läuft die alte Version weiter.
- In Coolify muss für `web-alpiplan` „Auto Deploy“ aus sein, sonst baut der Push auf `master` zusätzlich am Server.

```bash
pnpm run deploy              # interaktiv (pnpm deploy ist ein eigener pnpm-Befehl)
node deploy.js --master      # Release mit Patch-Version
node deploy.js --dry-run     # nur lokal bauen und prüfen
node deploy.js --rollback    # zurück auf die vorige Version am Server (Datenbank bleibt, wie sie ist)
node deploy.js --help        # alle Optionen
```

Die Version der Handy-App (`nativeAppVersion` in [`apps/mobile-shell/capacitor.config.ts`](../apps/mobile-shell/capacitor.config.ts)) ist davon getrennt und wird beim App-Build von Hand erhöht.

### Backup

Der Dienst `backup-alpiplan` in [`docker-compose-base.yml`](../docker-compose-base.yml) (Coolify-Ressource **database-alpiplan**) sichert täglich um 3 Uhr die Datenbank mit [`backup.sh`](../backup.sh) in den S3-Backup-Bucket (`db/<YYYY-MM-DD_HH-MM>[_tag]/`). Aufbewahrung: alles der letzten 21 Tage, davor das erste Backup jedes Monats. Variablen in Coolify bei database-alpiplan: `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_ENDPOINT`, `AWS_REGION`, `AWS_BACKUP_BUCKET` (`AWS_BUCKET` nur, wenn es einen Datei-Bucket gibt). Einspielen über den Tab „Backups“ im Deploy-Panel (vorher wird automatisch gesichert).

## Capacitor (Mobile Shell)

- Web-Build läuft als SSR-Container oder statisch; Capacitor-Build ergänzt native Shells.
- Capacitor-Build: CI erzeugt `android/` / `ios/` Artefakte; Store-Upload außerhalb von Coolify oder über eigene Pipeline.

## Restore-Drill

- Quartalsweise Test-Restore aus dem Backup-Bucket durchführen (Deploy-Panel → Backups → „Probelauf“) und dokumentieren.
