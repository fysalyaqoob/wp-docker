---
name: wpd
description: Create, copy, or clone local WordPress sites in Docker at https://<name>.test with the wpd CLI. Use when the user wants a new or blank local WordPress site, wants to clone or copy a live WordPress site locally (over SSH or by importing an All-in-One WP Migration .wpress backup) for development or testing, or wants to start, stop, list, run WP-CLI in, or remove those local WP Docker sites.
---

# wpd: local WordPress sites in Docker

`wpd` is a **PowerShell 7.3+ (`pwsh`)** CLI. It does not run in Windows PowerShell 5.1. Sites run at `https://<name>.test` (and Mailpit at `https://mail.<name>.test`) with trusted HTTPS. Works on Windows 11 and macOS (macOS is untested).

## How to invoke `wpd`

Check if `wpd` is available in `pwsh` (`pwsh -Command "Get-Command wpd -ErrorAction SilentlyContinue"`). If not (for example in a `-NoProfile` shell where the user's alias is not loaded), run `pwsh -File <wpd-repo>/wpd.ps1 <command>` instead.

## When to run `wpd doctor`

Run `wpd doctor` before `new`, `clone`, `up`, and whenever troubleshooting. You do **not** need `doctor` before `list`, `down`, `rm`, or `resume`. `doctor` prints `[ ok ]` or `[FAIL]` per check with a `Fix:` line. Relay the fix text to the user as written. Do not improvise other fixes.

## Commands

| Command | Use |
|--|--|
| `wpd new <name> [--php 8.3] [--bind-code]` | New blank site. Prints the admin login once. |
| `wpd clone <name> --ssh <user@host\|alias> --path </remote/wordpress/folder> [--php 8.3] [--no-uploads] [--bind-code]` | Clone a live site over SSH (key or agent login, WP-CLI needed on the server). Tested against a containerized SSH server, not yet a commercial host. |
| `wpd clone <name> --wpress <file> [--old-url https://live.example.com] [--php 8.3] [--no-uploads] [--bind-code]` | Clone from a `.wpress` backup. No plugin or license needed. |
| `wpd up <name>` / `wpd down <name>` | Start or stop a site. Data is kept. |
| `wpd list` | Sites and whether they run. |
| `wpd wp <name> <args>` | Run WP-CLI in a site, from any folder. |
| `wpd rm <name> [--force]` | Delete a site: containers, volumes, certs, hosts entry, and folder. |
| `wpd setup`, `wpd resume` | One-time setup; restart a local server that setup stopped. |

## Rules (hard)

- **Deleting sites (`wpd rm`):** Never run `wpd rm` without asking the user first and getting a clear yes for that specific site. Once the user explicitly confirms in chat, pass `--force` (`wpd rm <name> --force`), because interactive `Read-Host` prompts cancel or hang in non-interactive agent shells.
- **Setup (`wpd setup`):** `wpd setup` asks interactive questions (stop a local web server on port 80/443, install the skill, sites root). Never answer those for the user: tell them to run `wpd setup` themselves. Never stop a local web server (Laragon, XAMPP, MAMP, IIS, nginx, Apache), disable Internet Connection Sharing, or change any system setting without the user's explicit yes in chat.
- **Credentials:** Never print credentials beyond what `wpd new` and `wpd clone` print once. Do not `cat` `.wpd-credentials.txt` or `wp-config.php`. Never commit or push credentials, `.wpd-credentials.txt`, or site folders to git.
- **Site names:** Do not guess a site name when cloning; ask. Names must be `1-42` lowercase letters, digits, or hyphens, starting and ending with a letter or digit, and not a Windows reserved device name (`con`, `prn`, `aux`, `nul`, `com1` to `com9`, `lpt1` to `lpt9`). Normalize or confirm before running.

## New site

1. Run `wpd doctor`; if anything fails, relay the `Fix:` lines.
2. If Windows is using a non-53 `WPD_DNS_PORT`, warn the user that a UAC prompt will pop up to add the hosts entry.
3. Run `wpd new <name>` (add `--php <version>` if requested). Tell the user the site URL, Mailpit URL (`https://mail.<name>.test`), and the admin login it printed.
4. **Code mount mode:** By default (Windows and macOS) the site folder holds only `wp-content/mu-plugins`; core, uploads, themes, plugins, and the database live in Docker volumes, which keeps pages fast (a shared themes/plugins folder made a 20-plugin site take ~15 s per page). `--bind-code` (or `WPD_CODE_MOUNT=bind`) puts `wp-content/themes` and `plugins` in the site folder so the user can edit them from the host, at the cost of speed on Docker Desktop. If a site is slow (seconds per page, PHP time spent loading plugins), check `docker-compose.yml`: themes and plugins mounted from `./wp-content/...` is the cause.

## Clone

1. Run `wpd doctor`. Ask for:
   - the local site name,
   - the source: SSH target + remote WordPress path, or a `.wpress` file (and `--old-url` if auto-detection fails),
   - for `--ssh`, the live PHP version (`--php <version>`) if it is not 8.3 (cloning an older site onto 8.3 is a common cause of fatal errors). A `.wpress` clone reads it from the backup; pass `--php` only to override.
   Multisite networks and encrypted or compressed `.wpress` backups are not supported.
2. Warn about the UAC prompt if Windows `WPD_DNS_PORT` is non-53. Run the matching `wpd clone`. Large sites take minutes; use `--no-uploads` when media is not needed. Note that `wpd clone` creates or updates a local `admin` user and prints a fresh local password (other cloned users remain in the DB).
3. **Partial-failure behavior:** If `wpd clone` fails *before* database import finishes, it cleans up automatically. If it fails *after* import (for example, leftover live URLs), it **keeps** the site (risky plugins and indexing are switched off before URLs are replaced) and prints `"the clone was created but needs attention"`. Do not assume it was rolled back or re-run `wpd clone` with the same name.
4. **Verify the rendered page (not just status code):** Use the exact URL printed by `wpd` (it may include a custom port like `:8443`), follow redirects (`-L`), and check both HTTP status and HTML `<title>`:
   - Windows: `curl.exe --ssl-no-revoke -sL -w "\nHTTP %{http_code}\n" <url>/`
   - macOS: `curl -sL -w "\nHTTP %{http_code}\n" <url>/`
   A 200 with an empty body or a 500 is a broken clone. For `.wpress` clones, `"Restored the theme ..."` and `"Restored N active plugins ..."` are printed whenever the dump left them blank (they will not print if the dump already had them set). If the page is blank or 500, inspect `/var/www/html/wp-content/debug.log` in the `wordpress` container and check `wp theme list` / `wp plugin list` via WP-CLI.
5. Report the URL, Mailpit URL, admin login, and any warnings.

## Working with a site

Run `docker compose` commands from the site folder (`<SitesRoot>/<name>`); `wpd wp` works from anywhere.

- **WP-CLI:** `wpd wp <name> <args>`, for example `wpd wp acme option get home`. The exit code is WP-CLI's. Stdin is empty, so add `--yes` to commands that ask for confirmation, and get the user's yes first for destructive ones (`db reset`, `site empty`).
- **Mailpit inbox:** `https://mail.<name>.test` (or with the custom `WPD_HTTPS_PORT` if set).
- **PHP debug log:** `WP_DEBUG_LOG` is enabled by default. Inspect with `docker compose exec -T wordpress tail -n 100 /var/www/html/wp-content/debug.log`.
- **Editing code in `volume` mode:** Use `docker compose cp` or `docker compose exec wordpress ...` (or create the site with `--bind-code` / `WPD_CODE_MOUNT=bind` if host editing is needed).

## Safety defaults after a clone

- **Mail:** Outgoing PHP/SMTP mail is routed to Mailpit (`https://mail.<name>.test`) by a `wpd-mail.php` mu-plugin. **Caveat:** API-based mailers (Brevo, Mailgun API, SES API, etc.) bypass PHP mail hooks and are only blocked if listed in `templates/risky-plugins.txt`. Double-check active plugins if the site uses a custom or unlisted API mailer.
- **HTTP calls are not blocked:** a theme or form plugin can still post to a live webhook or CRM. If the site has forms or integrations, tell the user and offer `wpd wp <name> config set WP_HTTP_BLOCK_EXTERNAL true --raw` (undo with `config delete WP_HTTP_BLOCK_EXTERNAL`).
- **Host mu-plugins** that stop WordPress from loading are moved to `disabled-mu-plugins` in the site folder, with a warning. Tell the user which ones.
- **WP-Cron** is off (`DISABLE_WP_CRON`), so scheduled posts and jobs do not fire.
- **Risky plugins** (mail, payment, marketing automation) are deactivated, never deleted.
- **Search engines** are discouraged (`blog_public` = `0`).
- **Live URL replacement:** Plain-text substring replacement (so replacing `https://live.com` also rewrites inside `https://live.com.au`), followed by a serialized-object pass and a database scan. A warning (for example an email address on the live domain) is informational. A failure (live URL still present in the data, or search-replace failed) means the clone still points at the live site: do not hand it over as safe; show the user the message and run `wpd wp <name> search-replace <old> <new> --all-tables --precise`.

## Platform notes

- **Windows:** `.test` routing uses an NRPT rule (admin prompt once during setup). Use `curl.exe --ssl-no-revoke` for manual HTTPS checks.
- **macOS:** `/etc/resolver/test` (sudo once during setup). Untested; say so if something fails.
- **Windows port 53:** Internet Connection Sharing often holds it, and Hyper-V/WSL networking restarts it even after it is disabled. Do not keep fighting it (Docker Desktop's WSL2 backend relies on that networking). With the user's yes: set the user env var `WPD_DNS_PORT=5354`, and have them re-run `wpd setup` in a new terminal. The `.test` NRPT rule only works on port 53, so with another port `wpd new` and `wpd clone` add `127.0.0.1 <name>.test mail.<name>.test # wpd:<name>` to the hosts file (one UAC prompt the user approves) and `wpd rm` removes that marked line. If the prompt is declined, `wpd` prints the line to add by hand.
- **Ports 80/443 held by another Docker container** (for example a leftover Traefik): `doctor` names it. Stopping it is the user's call; `docker stop <name>` keeps its data and `docker start <name>` brings it back.
