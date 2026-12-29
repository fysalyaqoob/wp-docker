# wpd

**WordPress on Docker, at `https://<name>.test`, with a trusted padlock.** One command to create a blank site, or clone a live one, so you can drop Laragon, XAMPP or MAMP.

A small PowerShell 7 CLI for Windows 11 and macOS, with an optional Claude skill.

```text
$ wpd new acme
Creating acme (https://acme.test, PHP 8.3)...
Waiting for WordPress files...
Installing WordPress...

Site ready: https://acme.test
Admin login: admin / <generated password>
Folder: D:\Sites\acme (credentials in .wpd-credentials.txt)

$ wpd list
Name Url                Running
---- ---                -------
acme https://acme.test     True
```

(Output above is from a real run, shortened. The throwaway run used alternate ports, so its URL ended in `:8443`; a normal install uses plain 80/443.)

## Why

- One command per job: `wpd new` for a blank site, `wpd clone` for a live one.
- Real HTTPS (mkcert) and automatic `.test` DNS. No hosts-file edits or admin prompt per site (unless Windows holds port 53, see setup).
- Cloned sites are made safe: mail is caught locally, cron is off, live URLs are rewritten.
- 1 to 2 sites at once is the design target. Docker keeps everything isolated and removable.

## Status (read this first)

- Windows 11: verified end to end.
- macOS: written to spec but UNTESTED. Expect rough edges; reports welcome.
- `clone --ssh`: verified end to end against an OpenSSH server in a container, not yet against a commercial host.
- `clone --wpress`: verified against a real backup file.

## Prerequisites

- Docker Desktop (running).
- PowerShell 7.3 or newer (`pwsh`). Not Windows PowerShell 5.1.
- mkcert (`winget install FiloSottile.mkcert` on Windows, `brew install mkcert` on macOS). `wpd setup` installs it if missing.
- git.

## Quick start

```powershell
git clone https://github.com/fysalyaqoob/wp-docker.git wpd
cd wpd
pwsh ./wpd.ps1 setup          # once per machine
pwsh ./wpd.ps1 new mysite     # then open https://mysite.test
```

`wpd doctor` checks the whole setup and prints a fix for each failure. Real output from a healthy install (alternate test ports):

```text
$ wpd doctor
[ ok ] Docker running
[ ok ] Port 8080 free for Traefik
[ ok ] Port 8443 free for Traefik
[ ok ] Port 5354 free for DNS
[ ok ] mkcert installed
[ ok ] mkcert CA trusted
[ ok ] .test DNS hook registered
[ ok ] Network wpdshot-net exists
[ ok ] Traefik container (wpdshot-traefik) up
[ ok ] DNS container (wpdshot-dns) up
```

## How it works

```text
browser -> https://acme.test
   |  .test DNS rule (NRPT / resolver) -> dnsmasq container -> 127.0.0.1
   v
Traefik (80/443, mkcert certs)  ->  per-site containers: WordPress + MariaDB + Mailpit
```

Optional: make `wpd` shorter to type. PowerShell profile: `function wpd { pwsh /path/to/wpd/wpd.ps1 @args }`, or put the repo folder on your PATH and add a small `wpd` wrapper script.

## One-time `wpd setup`

It asks before stopping any local web server or disabling anything. It installs mkcert (via winget or brew) without a separate prompt, and adds the `.test` DNS hook (admin or sudo once). What it does:

- Asks where site folders live (sites root) and saves it.
- Installs mkcert if needed and trusts its local CA (`mkcert -install`) so browsers accept `https://*.test`.
- Registers a `.test` DNS hook so `anything.test` resolves to your machine:
  - Windows: an NRPT rule (one admin prompt, once).
  - macOS: `/etc/resolver/test` (sudo, once).
  - Windows with port 53 taken (Internet Connection Sharing, which Hyper-V and WSL keep restarting): set the user env var `WPD_DNS_PORT=5354` and run setup again. The NRPT rule cannot use another port, so each `wpd new` / `wpd clone` then adds `127.0.0.1 <name>.test mail.<name>.test # wpd:<name>` to the hosts file (one admin prompt per site) and `wpd rm` removes only that marked line.
- Starts two shared containers: Traefik (HTTPS routing on 80/443) and dnsmasq (answers `.test`).
- Offers (default no) to install the agent skill to `~/.claude/skills/wpd/SKILL.md` and `~/.agents/skills/wpd/SKILL.md`.

### Port 80/443 conflicts

If another web server holds 80/443, `setup` and `doctor` name it. For a recognized local server (Laragon, XAMPP, MAMP, IIS, nginx, Apache) `setup` offers to stop it, only after an explicit yes. Nothing is stopped otherwise. `wpd resume` restarts what `setup` stopped. Unrecognized holders are reported with the process name and left alone.

## Commands

| Command | What it does | Example |
|--|--|--|
| `wpd setup` | One-time machine setup (above) | `wpd setup` |
| `wpd doctor` | Checks everything, prints a fix for each failure | `wpd doctor` |
| `wpd resume` | Restart a local server that setup stopped | `wpd resume` |
| `wpd new <name> [--php 8.3] [--bind-code]` | New site at `https://<name>.test`, prints admin login once | `wpd new acme` |
| `wpd clone <name> --ssh <user@host\|alias> --path <dir> [--php 8.3] [--no-uploads] [--bind-code]` | Clone a live site over SSH (needs key or agent login and WP-CLI on the server) | `wpd clone acme --ssh deploy@live.example.com --path /var/www/html` |
| `wpd clone <name> --wpress <file> [--old-url <url>] [--php 8.3] [--no-uploads] [--bind-code]` | Clone from an All-in-One WP Migration backup, no plugin or license needed | `wpd clone acme --wpress ~/backups/acme.wpress --old-url https://live.example.com` |
| `wpd up <name>` / `wpd down <name>` | Start or stop a site, data kept | `wpd down acme` |
| `wpd list` | Sites and whether they run | `wpd list` |
| `wpd wp <name> <args>` | Run WP-CLI in a site (add `--yes` to commands that ask) | `wpd wp acme plugin list` |
| `wpd rm <name> [--force]` | Delete containers, volumes, certs and folder; asks first unless `--force` | `wpd rm acme` |
| `wpd help` | Usage | |

## Where sites live

Sites root, first match wins: env `WPD_SITES_ROOT`, then `SitesRoot` in `~/.wpd/config.json`, then the default `~/Sites`. `setup` asks once and writes the config file. Each site is a folder `<sites root>/<name>`.

## Layout and why

WordPress core, uploads and the database live in Docker volumes. Reason: measured on Windows, a full bind mount from a Windows drive was about 15x to 40x slower than a Docker volume (front page about 2 to 4 s versus about 0.07 s). See `docs/spike-notes.md`.

Themes and plugins are the part that is configurable (`CodeMount`):

| Setting | Where themes and plugins live | Use it when |
|--|--|--|
| `volume` (default on Windows and macOS) | A Docker volume. Only `wp-content/mu-plugins` (the mail-routing file) is in the site folder. | You want a fast site. A real Divi + WooCommerce site with 20 plugins took about 15 s per page from a shared folder and about 0.9 s from a volume. |
| `bind` (default on Linux, or `--bind-code` on one site) | The site folder, `wp-content/themes` and `plugins`, so you can edit them in your editor. | You develop theme or plugin code from the host. On Windows and macOS expect a slow site with many plugins. |

Choose per site with `--bind-code` on `new` / `clone`, or for every new site with env `WPD_CODE_MOUNT=bind|volume` or `CodeMount` in `~/.wpd/config.json` (env wins). An existing site keeps the mode in its own `docker-compose.yml`. In `volume` mode, edit code with `docker compose cp` or inside the container (`docker compose exec wordpress ...` from the site folder); plugin and theme installs from wp-admin work as usual.

Tip (optional): Docker Desktop keeps its disk image on C: by default. To move it: Docker Desktop > Settings > Resources > Advanced > Disk image location.

## Clone safety defaults

After a clone, the site is made safe to poke at:

- Outgoing mail goes to Mailpit (a local inbox container), not real recipients.
- WP-Cron is off.
- Known risky plugins (mail, payment, marketing automation) are deactivated, never deleted.
- WP Engine's own must-use plugins (they crash off its servers) are moved to `disabled-mu-plugins` in the site folder, never deleted. The same happens to any other host's must-use plugins when WordPress only loads without them.
- A `.wpress` clone runs on the live site's PHP version (7.4 to 8.5) unless you pass `--php`.
- Search engines discouraged.
- Live URLs are replaced everywhere, including inside serialized data. A final check scans the database for the live host. A warning means a leftover that is probably harmless (typically email addresses on the live domain). A failure means live URLs remain; the message says how to fix them with `wp search-replace`.

## Troubleshooting

Run `wpd doctor`. Each failing line has a `Fix:`:

- "Docker running": start Docker Desktop and wait until it says running.
- "Port 80/443 free for Traefik" / "Port N free for DNS": another program holds the port; the message names it. Re-run `wpd setup` to be offered a stop, or stop it yourself.
- "mkcert installed" / "mkcert CA trusted" / ".test DNS hook registered": run `wpd setup`.
- "Network", "Traefik container", "DNS container": run `wpd setup`.

## Known limits

- Multisite networks are not supported: per-site domains in the network tables are not rewritten.
- Encrypted or compressed `.wpress` backups cannot be read; `wpd` says so and stops.
- Forms and plugins can still call live services over HTTP after a clone. To block that: `wpd wp <name> config set WP_HTTP_BLOCK_EXTERNAL true --raw`.
- Live URL replacement is a plain substring match on the host: replacing `https://live.com` also rewrites inside `https://live.com.au`.
- Double-escaped URLs and unusual encodings are not rewritten; the final live-host check catches them as a failure.
- Creating or removing a site restarts the shared Traefik container (about 1 s blip for other running sites), because Traefik does not see cert files written from the host through Docker Desktop mounts.
- WP-Cron is off, so scheduled posts do not publish by themselves.
- The live-host check scans all tables and can take a while on a large database.

## Contributing and tests

Unit tests (fast, everything mocked):

```
pwsh -NoProfile -Command "Invoke-Pester ./tests -ExcludeTag Integration -Output Normal"
```

Integration tests use real Docker, alternate ports and a throwaway prefix, temp home and temp sites root, and clean up after themselves. They are opt-in and take minutes:

```
$env:WPD_INTEGRATION = 1
pwsh -NoProfile -Command "Invoke-Pester ./tests -Tag Integration -Output Normal"
```

They use `WPD_HTTP_PORT=8080`, `WPD_HTTPS_PORT=8443`, `WPD_DNS_PORT=15354`, `WPD_INFRA_PREFIX=wpdtest` so they do not touch a real install. The `.wpress` integration test also needs `WPD_WPRESS_DIR` pointing at a folder with a real `.wpress` file (otherwise it is skipped). `tests/E2E.Tests.ps1` is the end-to-end smoke test.

## License

MIT, see `LICENSE`.

Note: mail is routed to Mailpit by an mu-plugin hook that runs last. API-based mailers (Brevo, Mailgun API, SES API and similar) bypass it and are covered only by the deactivate list after a clone. WP-Cron is off, so scheduled jobs and scheduled posts do not fire.
