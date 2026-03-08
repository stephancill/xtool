# APIs Used

## Remote HTTP API

- OpenAI/Codex usage endpoint
  - `GET https://chatgpt.com/backend-api/codex/usage`
  - Headers used:
    - `authorization: Bearer <OpenAI access token>`
    - `originator: opencode`
    - `User-Agent: CodexUsageWidget/1.0`
  - Key fields consumed:
    - `plan_type`
    - `rate_limit.primary_window.used_percent`
    - `rate_limit.primary_window.reset_after_seconds`
    - `rate_limit.primary_window.limit_window_seconds`
    - `rate_limit.secondary_window.used_percent`
    - `rate_limit.secondary_window.reset_after_seconds`
    - `rate_limit.secondary_window.limit_window_seconds`

## Android Platform APIs

- Widget APIs
  - `AppWidgetProvider`
  - `AppWidgetManager`
  - `RemoteViews`

- Refresh and retry APIs
  - `PendingIntent.getBroadcast(...)`
  - `AlarmManager.setExactAndAllowWhileIdle(...)`

- Utility APIs
  - `DateFormat.getTimeFormat(...)`
  - `SharedPreferences`
  - `HttpURLConnection`

## Local Token Source

- `/data/data/com.termux/files/home/.local/share/opencode/auth.json`
