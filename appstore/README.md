# App Store kit

Paste-ready App Store Connect content for Health Access MCP, checked against Apple's limits:

- `text/`: one file per field (name, subtitle and a fallback, promotional text, description, keywords, review notes, what's new).
- `screenshots/`: iPhone 6.9" (1320 x 2868), synthetic data only, six pictures per language: English here, `de-DE/`, `es-ES/`, `fr-FR/` and `it/` below. Rebuilt with `scripts/make-store-screenshots.py <folder of raw simulator captures>`.
- `text/de-DE/`, `text/es-ES/`, `text/fr-FR/`, `text/it/`: the page in those languages. Spanish (Mexico) uses the Spanish texts and pictures. The app itself is in English, and every page says so.
- `text/zh-Hans/` and `screenshots/zh-Hans/`: the page for China mainland. Keep the words AI, ChatGPT, OpenAI, Claude and MCP out of both. App Review rejected 1.1.0 for them. Rebuilt with `scripts/make-store-screenshots-zh.py`.
- `ExportOptions.plist` and `scripts/archive-upload.sh`: archive and upload with an App Store Connect API key (the key stays outside the repo).

## Fields that are not text files

| Field | Value |
|---|---|
| Category | Health & Fitness, secondary Utilities |
| Price | Free; two optional in-app purchases |
| Privacy policy | https://healthaccessmcp.com/privacy-policy |
| Support | https://healthaccessmcp.com/support |
| Marketing | https://healthaccessmcp.com |
| Copyright | 2026 PRINZ TECHNOLOGY CONSULTANCY d.o.o. |
| Sign-in required | No |
| Export compliance | `ITSAppUsesNonExemptEncryption = false` in Info.plist (HTTPS only) |

## App Privacy

Matches `app/HealthAccess/Resources/PrivacyInfo.xcprivacy` and both privacy pages. Data is collected only because usage statistics exist (opt-in, off by default) and because of one `drive_interest` event, sent when a user taps a planned drive and confirms (the drive's name, app version, random install id):

- Usage Data > Product Interaction: analytics, not linked to the user, not used for tracking.
- Diagnostics > Other Diagnostic Data (error domain and code of a failed export): app functionality, not linked, not used for tracking.
- Health & Fitness: not collected. Health data goes only into the folder the user picks and, with Cloud upload on, from the phone to the drive the user connected.

## In-app purchases

| | Card | Coffee |
|---|---|---|
| Product ID | `com.healthaccessmcp.app.support.card` | `com.healthaccessmcp.app.support.coffee` |
| Type | Non-Consumable | Consumable |
| Price | €9.99 (US $8.99, UK £8.99 by Apple) | €2.99 |
| Display name | Remove the support card | Coffee for the dev |
| Description | Hides the support card for good. Thank you. | A tip. The card stays, nothing else changes. |

## Age rating

Every content question "None". Medical or treatment information: None. Expected rating 4+.
