# AI Usage (aisk)

Displays every account's usage windows from an [aisk](https://github.com/nizarcan/aisk)
server: Claude, Codex, and OpenCode Go session, weekly, and monthly quotas.
Requires AIO Launcher **7.6.0 or newer**. Current widget version: **1.0.0**.

The aisk daemon must serve live usage:

```sh
aisk run --http --host 0.0.0.0 -p 9878 --live-usage
```

Or set `[http] enabled = true` and `live_usage = true` in aisk's config.

## Views

Tap the widget title to toggle:

- **Minimized:** one 20dp row per account. Each row shows a lowercase account
  label such as `claude · personal` (longer than 18 characters is cut with `…`), the
  session window bar beside the label, and the longer window with the least
  quota remaining (weekly or monthly) on the outside.
- **Expanded:** accounts are grouped under a heading such as `Claude · personal`.
  Each window has its own row with a bar, the percentage, and a reset countdown.

Both views follow AIO's handedness setting. They use the same rendering approach
as the OpenCode Go widget: AIO 7.6.1 and newer gets a PNG with explicit width and
height, while AIO 7.6.0 gets an intrinsically sized SVG. Unchanged panels are not
encoded again or rebuilt, and folding makes no network request.

Window names are shown as `5-hour`, `Weekly`, `Rolling`, and `Monthly`. Meters
turn amber at 25% remaining. They turn red at 10% remaining or when aisk reports
the window as limited. A window with no usage reading shows an empty track and `—`.

## Setup and controls

1. Run `python3 tools/install.py aisk` from the repository.
2. In AIO, choose **Widgets → Scripts → AI Usage → Add widget**.
3. Tap **Set server URL**, then enter the server's base URL, such as
   `http://192.168.1.10:9878`. The widget appends `/usage`. A URL that already
   ends in `/usage` is used as entered. Both `http://` and `https://` work.

Open the native settings gear, or long-press the widget, for:

- Refresh now.
- Server URL.
- Show or hide accounts.
- Toggle used/remaining percentages. Remaining is the default.
- Refresh interval, from 1 to 60 minutes. The default is 5 minutes.
- Add request header.
- Remove request headers.

The three bottom icons in AIO's context menu are Refresh, Server URL, and
Show or hide accounts. Tap the usage panel to refresh immediately.

### Request headers (Cloudflare Access)

**Add request header** takes `Name: value`, for example:

```text
CF-Access-Client-Id: <service token client id>
CF-Access-Client-Secret: <service token client secret>
```

Add each header separately. A header with an existing name, ignoring case,
replaces the old one. A custom `Accept` or `User-Agent` header replaces the
widget's default. **Remove request headers** lists header names only and never
shows their values. Headers are sent only in requests to the configured URL.
They also go to a new URL if you change the server. Remove the headers before
switching to a server you do not trust.

## Refresh and saved data

The widget refreshes every five minutes by default while AIO is visible. It does
not run a background Android service. Returning to the launcher refreshes an old
reading. Countdowns update every 30 seconds. If a window with recorded usage
reaches its reset time, the widget checks again within a minute instead of
assuming the quota has reset.

When aisk cannot read an account but has a previous report, it returns that report
as `last_known`. The widget shows those windows with `Read failed · last known`, or
`Token expired · last known` when the provider's access token has expired. Accounts
without data show `Unavailable`. Failed requests keep the last successful reading
and show the error below the expanded panel.

The server URL, request headers, and hidden-account list are stored in the
widget's phone preferences. AIO preferences are not an encrypted credential
vault. Do not share backups that contain credentials. Saved usage is stored in
`aisk-usage.json` in AIO's script-data directory. It contains the URL and usage
readings but no header values. Changing the server URL deletes this file.

## Endpoint

```text
GET <server>/usage
```

The widget reads `accounts[]`, which contains `id`, `provider`, `name`, `ok`,
`token_expired`, `windows`, and `last_known.windows`. Each window contains
`name`, `session`, `used_percent` (which may be null), the RFC 3339 `resets_at`
timestamp, and `limited`. HTTP 502 is still parsed, because aisk returns it when
every account read failed. A 404 means aisk is running without `--live-usage`.

Network security: AIO 7.6.3 allows cleartext HTTP, which a LAN server requires.
Prefer HTTPS when the server is reachable outside your network.
